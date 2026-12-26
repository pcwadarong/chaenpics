/**
 * 가짜 API와 가짜 R2(`fakeServer.ts`, 서로 다른 포트)로 진짜 서버에서 만들기 어려운 답을 준다.
 * 쿠키가 R2로 가지 않는지, 쓰기에 Origin이 붙는지, 덮어쓰기 금지가 없는 주소를 거절하는지, 412, 만료, 429, 해시가 다른 답을 본다.
 * 서버가 실제로 받는지는 `uploadLocal.test.ts`가 진짜 API로 본다.
 */
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { compare, type Snapshot } from "../src/compare.ts";
import { confirmUpload, typedCount } from "../src/confirm.ts";
import type { Prompt } from "../src/prompt.ts";
import { sendToR2, UPLOAD_METHOD } from "../src/r2.ts";
import { openClient, parseServer, type Server } from "../src/server.ts";
import { diskSource, readStream } from "../src/source.ts";
import type { PlannedFile } from "../src/plan.ts";
import { FAILURES_TO_HALT, LANES, REFUSALS_TO_HALT, runUpload } from "../src/upload.ts";
import { CR3, fakeThumbnailer, JPEG, jpegBytes, MOV, type PlanEntry, plannedFile, planOf } from "./fakePlan.ts";
import { type FakeServer, pathOf, type Recorded, type Reply, startFakeServer } from "./fakeServer.ts";

const COOKIE = "dXBsb2FkLWNhbmFyeQ.c2lnbmF0dXJlLXVwbG9hZA";
const SNAPSHOT: Snapshot = { inboxId: "folder-inbox", folders: [{ id: "folder-inbox", parent_id: null, name: "받은 편지함" }], photos: [], trash: [] };

describe("R2로 보내기와 서버 답 처리", () => {
  let base: string;
  let r2: FakeServer;
  let apiServer: FakeServer;
  /** 시험마다 바꾸는 답. */
  let r2Reply: (request: Recorded, nth: number) => Reply;
  let headersFor: (name: string) => Record<string, string>;
  let apiReply: ((request: Recorded, route: string, nth: number) => Reply | null) | null;

  beforeAll(async () => {
    base = await mkdtemp(path.join(tmpdir(), "bulk-upload-fake-"));
    // 몇 번째 요청인지는 시험마다 센다(시험이 끝나면 기록을 비운다).
    r2 = await startFakeServer((request) => r2Reply(request, r2.requests.length));
    apiServer = await startFakeServer((request) => {
      const route = `${request.method} ${pathOf(request.url)}`;
      const custom = apiReply?.(request, route, apiServer.requests.length) ?? null;
      if (custom !== null) return custom;
      if (route === "POST /api/uploads") {
        const target = (name: string) => ({ method: UPLOAD_METHOD, url: `${r2.url}/r2/${name}`, headers: headersFor(name) });
        return { body: { status: "upload", uploads: { original: target("original"), thumb_sm: target("thumb_sm"), thumb_lg: target("thumb_lg") } } };
      }
      if (route === "POST /api/photos") return { status: 201, body: { id: "photo-new", deleted_at: null, bundle_id: null } };
      return { status: 404, body: { error: "not_found" } };
    });
  });

  afterEach(() => {
    r2.requests.length = 0;
    apiServer.requests.length = 0;
  });

  afterAll(async () => {
    await r2.close();
    await apiServer.close();
    await rm(base, { recursive: true, force: true });
  });

  beforeAll(() => {
    r2Reply = () => ({ text: "" });
    headersFor = () => ({ "if-none-match": "*" });
    apiReply = null;
  });

  async function uploadOne(tag: string, extra: { retryDelayMs?: (attempt: number, retryAfterMs: number | null) => number } = {}) {
    const file = await plannedFile(path.join(base, tag), "a.jpg", await jpegBytes(tag), JPEG, []);
    const server = parseServer(`${apiServer.url}/api`) as Server;
    const client = openClient(server, COOKIE);
    const comparison = compare(planOf(base, [{ kind: "photo", file }]), SNAPSHOT);
    const run = await runUpload({ comparison, client: () => client, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 1, ...extra });
    return { file, result: run.results.get(file.path)!, run };
  }

  it("쿠키는 API로만 가고, R2에는 서버가 준 헤더와 길이만 간다. 쓰기에는 웹 뷰어의 Origin이 붙는다", async () => {
    r2Reply = () => ({ text: "" });
    const { file, result } = await uploadOne("쿠키");
    expect(result.bucket).toBe("uploaded");

    expect(r2.requests.map((r) => pathOf(r.url))).toEqual(["/r2/thumb_sm", "/r2/thumb_lg", "/r2/original"]);
    for (const request of r2.requests) {
      expect(request.cookie).toBeUndefined();
      expect(request.origin).toBeUndefined();
      expect(request.headers.authorization).toBeUndefined();
      expect(request.headers["if-none-match"]).toBe("*");
      expect(Number(request.headers["content-length"])).toBe(request.body.length);
      // 나눠 보내기(chunked)가 아니라 길이를 밝혀 보낸다. R2의 서명된 주소는 길이가 있어야 받는다.
      expect(request.headers["transfer-encoding"]).toBeUndefined();
    }
    expect(r2.requests[2]!.body.length).toBe(file.size);
    const writes = apiServer.requests.filter((r) => r.method === "POST");
    expect(writes.map((r) => pathOf(r.url))).toEqual(["/api/uploads", "/api/photos"]);
    for (const request of writes) {
      expect(request.cookie).toBe(`__Host-session=${COOKIE}`);
      expect(request.origin).toBe(apiServer.url);
    }
    // 기록에는 폴더와 앱이 비워 두는 칸이 함께 간다.
    expect(JSON.parse(writes[1]!.body.toString())).toMatchObject({ folder_id: "folder-inbox", sha256: file.sha256, md5: file.md5, favorite: false, place_name: null });
  });

  it("덮어쓰기 금지(if-none-match: *)가 없는 주소로는 보내지 않는다", async () => {
    headersFor = (name): Record<string, string> => (name === "original" ? {} : { "if-none-match": "*" });
    const { result } = await uploadOne("덮어쓰기");
    headersFor = () => ({ "if-none-match": "*" });
    expect(result).toMatchObject({ bucket: "left" });
    expect(result.reason).toContain("덮어쓰기를 막지 않는");
    expect(r2.requests.map((r) => pathOf(r.url))).toEqual(["/r2/thumb_sm", "/r2/thumb_lg"]);
    expect(apiServer.requests.some((r) => pathOf(r.url) === "/api/photos")).toBe(false);
  });

  it("서명에 없는 헤더(쿠키 등)를 붙이라는 주소도 보내지 않는다", async () => {
    headersFor = () => ({ "if-none-match": "*", cookie: "x=1" });
    const { result } = await uploadOne("모르는 헤더");
    headersFor = () => ({ "if-none-match": "*" });
    expect(result.bucket).toBe("left");
    expect(r2.requests).toEqual([]);
  });

  it("412는 앞서 보낸 같은 파일이라 성공으로 보고 기록한다", async () => {
    r2Reply = () => ({ status: 412, text: "<Error><Code>PreconditionFailed</Code></Error>" });
    const { result } = await uploadOne("412");
    r2Reply = () => ({ text: "" });
    expect(result.bucket).toBe("uploaded");
  });

  it("주소가 만료되면(403 expired) 새 주소를 받아 다시 보낸다", async () => {
    r2Reply = (_request, nth) => (nth === 1 ? { status: 403, text: "<Error><Code>AccessDenied</Code><Message>Request has expired</Message></Error>" } : { text: "" });
    const { result } = await uploadOne("만료");
    r2Reply = () => ({ text: "" });
    expect(result.bucket).toBe("uploaded");
    expect(apiServer.requests.filter((r) => pathOf(r.url) === "/api/uploads")).toHaveLength(2);
  });

  it("R2가 받은 바이트의 해시가 다르다고 하면(BadDigest) 바뀐 파일로 남기고 기록하지 않는다", async () => {
    r2Reply = (request) => (pathOf(request.url) === "/r2/original" ? { status: 400, text: "<Error><Code>BadDigest</Code></Error>" } : { text: "" });
    const { result } = await uploadOne("해시");
    r2Reply = () => ({ text: "" });
    expect(result).toMatchObject({ bucket: "left", retry: true });
    expect(result.reason).toContain("파일이 바뀌었어요");
    expect(apiServer.requests.some((r) => pathOf(r.url) === "/api/photos")).toBe(false);
  });

  it("429면 서버가 말한 만큼 기다린 뒤 다시 보낸다", async () => {
    apiReply = (_request, route) => (route === "POST /api/uploads" && apiServer.requests.filter((r) => pathOf(r.url) === "/api/uploads").length === 1 ? { status: 429, headers: { "retry-after": "7" }, body: { error: "too_many" } } : null);
    const waits: [number, number | null][] = [];
    const { result } = await uploadOne("429", { retryDelayMs: (attempt, after) => (waits.push([attempt, after]), 1) });
    apiReply = null;
    expect(result.bucket).toBe("uploaded");
    expect(waits).toEqual([[1, 7000]]);
  });

  it("R2가 계속 5xx면 그 사진만 남기고, 다시 실행할 것으로 센다", async () => {
    r2Reply = () => ({ status: 503, text: "" });
    const { result, run } = await uploadOne("R2 5xx");
    r2Reply = () => ({ text: "" });
    expect(result).toMatchObject({ bucket: "left", retry: true });
    expect(run.halt).toBeNull();
    expect(r2.requests).toHaveLength(3);
  });

  /** 견주기 때는 새 사진이었는데 올리는 사이에 서버에 생긴 경우. `/uploads`가 그 사진을 exists로 준다. */
  async function raceExists(entries: (dir: string) => Promise<PlanEntry[]>, photo: Record<string, unknown>) {
    const dir = path.join(base, `race-${Math.random().toString(36).slice(2)}`);
    const plan = planOf(dir, await entries(dir));
    apiReply = (_request, route) => (route === "POST /api/uploads" ? { body: { status: "exists", photo: { id: "photo-race", deleted_at: null, bundle_id: null, live_video_key: null, ...photo } } } : null);
    const client = openClient(parseServer(`${apiServer.url}/api`) as Server, COOKIE);
    const run = await runUpload({ comparison: compare(plan, SNAPSHOT), client: () => client, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 1 });
    apiReply = null;
    return run;
  }

  it("라이브 사진이 올리는 사이에 영상 없이(또는 다른 영상과) 서버에 생기면 사진은 건너뛰고 영상은 못 올림으로 센다", async () => {
    for (const live_video_key of [null, "live/other.mov"]) {
      let photo!: PlannedFile;
      let video!: PlannedFile;
      const run = await raceExists(async (dir) => {
        photo = await plannedFile(dir, "a.jpg", await jpegBytes(`live-${live_video_key}`), JPEG, []);
        video = await plannedFile(dir, "a.mov", Buffer.from(`video-${live_video_key}`), MOV, []);
        return [{ kind: "live", photo, video }];
      }, { live_video_key });
      expect(run.results.get(photo.path)).toMatchObject({ bucket: "skipped", photoId: "photo-race" });
      expect(run.results.get(video.path)?.bucket).toBe("left");
      expect(run.results.get(video.path)?.reason).toContain("라이브 영상은 올리지 않았어요");
      expect(apiServer.requests.some((r) => pathOf(r.url) === "/api/photos")).toBe(false);
      apiServer.requests.length = 0;
    }
  });

  it("라이브 사진이 같은 영상과 함께 서버에 생겼으면 둘 다 건너뜀이다", async () => {
    let photo!: PlannedFile;
    let video!: PlannedFile;
    const bytes = Buffer.from("video-same");
    const run = await raceExists(async (dir) => {
      photo = await plannedFile(dir, "a.jpg", await jpegBytes("live-same"), JPEG, []);
      video = await plannedFile(dir, "a.mov", bytes, MOV, []);
      return [{ kind: "live", photo, video }];
    }, { live_video_key: `live/${createHash("sha256").update(bytes).digest("hex")}.mov` });
    expect(run.results.get(photo.path)?.bucket).toBe("skipped");
    expect(run.results.get(video.path)?.bucket).toBe("skipped");
  });

  it("RAW 짝의 사진이 올리는 사이에 묶음 없이 서버에 생기면 알리고 RAW는 혼자 묶음으로 기록하지 않는다", async () => {
    let picture!: PlannedFile;
    let raw!: PlannedFile;
    const run = await raceExists(async (dir) => {
      picture = await plannedFile(dir, "b.jpg", await jpegBytes("raw-race"), JPEG, []);
      raw = await plannedFile(dir, "b.cr3", Buffer.from("raw-race"), CR3, []);
      return [{ kind: "raw", picture, raw }];
    }, { bundle_id: null });
    expect(run.results.get(picture.path)?.bucket).toBe("left");
    expect(run.results.get(picture.path)?.reason).toContain("RAW 묶음으로 기록되지 않았어요");
    expect(run.results.get(raw.path)?.bucket).toBe("left");
    expect(apiServer.requests.some((r) => pathOf(r.url) === "/api/photos")).toBe(false);
  });

  it("서버가 모든 사진을 같은 이유로 거절하면 연달아 몇 번 뒤 멈춘다", async () => {
    apiReply = (_request, route) => (route === "POST /api/uploads" ? { status: 400, body: { error: "invalid_body" } } : null);
    const dir = path.join(base, "같은 거절");
    const entries: PlanEntry[] = [];
    for (let i = 0; i < REFUSALS_TO_HALT + 5; i++) entries.push({ kind: "photo", file: await plannedFile(dir, `r${i}.jpg`, await jpegBytes(`refuse-${i}`), JPEG, []) });
    const client = openClient(parseServer(`${apiServer.url}/api`) as Server, COOKIE);
    const run = await runUpload({ comparison: compare(planOf(dir, entries), SNAPSHOT), client: () => client, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 1, lanes: 1 });
    apiReply = null;
    expect(run.halt?.reason).toBe("fatal");
    expect(run.halt?.message).toContain("invalid_body");
    expect(apiServer.requests.filter((r) => pathOf(r.url) === "/api/uploads")).toHaveLength(REFUSALS_TO_HALT);
    expect(run.results.size).toBe(entries.length);
  });

  it("폴더가 이미 있다는 답 뒤에 목록을 다시 받다 로그인이 끊기면 다시 로그인한다", async () => {
    let renewed = 0;
    let folderReads = 0;
    apiReply = (request, route) => {
      if (route === "POST /api/folders") return { status: 409, body: { error: "folder_name_taken" } };
      if (route === "GET /api/folders") {
        folderReads++;
        if (request.cookie === `__Host-session=${COOKIE}`) return { status: 401, body: { error: "unauthorized" } };
        return { body: { items: [{ id: "folder-new", parent_id: null, name: "새 폴더" }], next_cursor: null, revision: "r1" } };
      }
      return null;
    };
    const dir = path.join(base, "폴더 401");
    const file = await plannedFile(dir, "f.jpg", await jpegBytes("folder-401"), JPEG, ["새 폴더"]);
    const server = parseServer(`${apiServer.url}/api`) as Server;
    let client = openClient(server, COOKIE);
    const run = await runUpload({
      comparison: compare(planOf(dir, [{ kind: "photo", file }]), SNAPSHOT),
      client: () => client,
      renew: async () => (renewed++, (client = openClient(server, `${COOKIE}x`))),
      thumbs: fakeThumbnailer(),
      source: diskSource,
      readStream,
      retryDelayMs: () => 1,
    });
    apiReply = null;
    expect(renewed).toBe(1);
    expect(folderReads).toBe(2);
    expect(run.results.get(file.path)).toMatchObject({ bucket: "uploaded" });
    const recorded = apiServer.requests.find((r) => pathOf(r.url) === "/api/photos")!;
    expect(JSON.parse(recorded.body.toString()).folder_id).toBe("folder-new");
  });

  /** 사진 n장을 기본 lane 수로 올린다. 짝수 번째는 `/uploads`가 이미 있음으로 답하게 할 수 있다. */
  async function uploadMany(tag: string, n: number, photos: Reply, existsEven = false) {
    const dir = path.join(base, tag);
    const entries: PlanEntry[] = [];
    for (let i = 0; i < n; i++) entries.push({ kind: "photo", file: await plannedFile(dir, `m${String(i).padStart(2, "0")}.jpg`, await jpegBytes(`${tag}-${i}`), JPEG, []) });
    const existing = new Set(entries.filter((_, i) => existsEven && i % 2 === 0).map((e) => (e as { file: PlannedFile }).file.sha256));
    apiReply = (request, route) => {
      if (route === "POST /api/photos") return photos;
      if (route === "POST /api/uploads" && existing.has(JSON.parse(request.body.toString()).sha256)) return { body: { status: "exists", photo: { id: "photo-old", deleted_at: null, bundle_id: null, live_video_key: null } } };
      return null;
    };
    const client = openClient(parseServer(`${apiServer.url}/api`) as Server, COOKIE);
    const run = await runUpload({ comparison: compare(planOf(dir, entries), SNAPSHOT), client: () => client, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 1 });
    apiReply = null;
    return { run, originals: r2.requests.filter((r) => pathOf(r.url) === "/r2/original").length };
  }

  it("주소 받기와 R2는 되는데 기록만 계속 5xx면(D1 한도) 몇 장 안에 멈춘다", async () => {
    for (const existsEven of [false, true]) {
      const { run, originals } = await uploadMany(`기록만 500 ${existsEven}`, 30, { status: 500, body: { error: "internal" } }, existsEven);
      expect(run.halt?.reason).toBe("server");
      // 기록하지 못한 원본은 R2에 30일 잠긴다. 멈추기 전에 보낸 장 수는 실패 셈과 동시에 하던 lane 수를 넘지 않는다.
      expect(originals).toBeLessThanOrEqual(FAILURES_TO_HALT + LANES - 1);
      expect([...run.results.values()].filter((r) => r.bucket === "uploaded")).toEqual([]);
      r2.requests.length = 0;
      apiServer.requests.length = 0;
    }
  });

  it("기록만 같은 까닭으로 계속 거절되면 사이에 이미 있음이 끼어도 멈춘다", async () => {
    const { run, originals } = await uploadMany("기록만 거절", 60, { status: 400, body: { error: "invalid_body" } }, true);
    expect(run.halt?.reason).toBe("fatal");
    expect(run.halt?.message).toContain("invalid_body");
    expect(originals).toBeLessThanOrEqual(REFUSALS_TO_HALT + LANES - 1);
  });

  it("썸네일러가 멈추면 그 사진은 다시 할 것으로 두고 새 사진을 시작하지 않는다", async () => {
    const dir = path.join(base, "썸네일 멈춤");
    const entries: PlanEntry[] = [];
    for (let i = 0; i < 3; i++) entries.push({ kind: "photo", file: await plannedFile(dir, `t${i}.jpg`, await jpegBytes(`thumb-halt-${i}`), JPEG, []) });
    const thumbs = fakeThumbnailer();
    thumbs.halt = "ffmpeg가 없어졌어요";
    const client = openClient(parseServer(`${apiServer.url}/api`) as Server, COOKIE);
    const run = await runUpload({ comparison: compare(planOf(dir, entries), SNAPSHOT), client: () => client, renew: async () => null, thumbs, source: diskSource, readStream, retryDelayMs: () => 1, lanes: 1 });
    expect(run.halt).toMatchObject({ reason: "fatal" });
    expect(run.halt?.message).toContain("ffmpeg가 없어졌어요");
    expect(thumbs.made).toHaveLength(1);
    expect([...run.results.values()].every((r) => r.bucket === "left" && r.retry === true)).toBe(true);
    expect(r2.requests).toEqual([]);
  });

  it("서버가 Origin을 받지 않으면(웹 뷰어 주소가 아님) 바로 멈춘다", async () => {
    apiReply = (_request, route) => (route === "POST /api/uploads" ? { status: 403, body: { error: "origin_mismatch" } } : null);
    const { run } = await uploadOne("origin");
    apiReply = null;
    expect(run.halt?.reason).toBe("fatal");
    expect(run.halt?.message).toContain("/api");
  });
});

describe("R2로 보내는 동안 진행이 멈추면", () => {
  it("정한 시간 동안 아무것도 나가지 않거나 답이 없으면 끊고 잠깐의 오류로 본다", async () => {
    // 받기는 하되 답하지 않는 서버. 잠든 뒤 깨어나 죽은 연결과 비슷하게 멈춘다.
    const hanging = createServer((request) => request.resume());
    await new Promise<void>((resolve) => hanging.listen(0, "127.0.0.1", resolve));
    const { port } = hanging.address() as AddressInfo;
    const server = parseServer(`http://127.0.0.1:${port}/api`) as Server;
    const bytes = Buffer.from("idle");
    const started = Date.now();
    const sent = sendToR2({ method: UPLOAD_METHOD, url: `http://127.0.0.1:${port}/r2/x`, headers: { "if-none-match": "*" } }, { bytes: bytes.length, stream: async () => ({ body: bytes, close: async () => {} }) }, server, 200);
    await expect(sent).rejects.toMatchObject({ failure: "temporary" });
    expect(Date.now() - started).toBeLessThan(5_000);
    hanging.closeAllConnections();
    await new Promise((resolve) => hanging.close(resolve));
  });

  it("느려도 조금씩 나가면 전체 시간이 길어도 끊지 않는다", async () => {
    const slow = await startFakeServer(() => ({ text: "" }));
    const server = parseServer(`${slow.url}/api`) as Server;
    const chunks = 8;
    const body = () =>
      new ReadableStream<Uint8Array>({
        async pull(controller) {
          if (sentChunks === chunks) return controller.close();
          await new Promise((resolve) => setTimeout(resolve, 80));
          sentChunks++;
          controller.enqueue(new Uint8Array([sentChunks]));
        },
      });
    let sentChunks = 0;
    const started = Date.now();
    // 덩어리 사이 80ms, 전체 약 640ms. 진행 없음 기준(250ms)보다 전체가 길어도 끝까지 간다.
    const result = await sendToR2({ method: UPLOAD_METHOD, url: `${slow.url}/r2/slow`, headers: { "if-none-match": "*" } }, { bytes: chunks, stream: async () => ({ body: body(), close: async () => {} }) }, server, 250);
    expect(result).toBe("stored");
    expect(Date.now() - started).toBeGreaterThan(250);
    expect(slow.requests[0]!.body.length).toBe(chunks);
    await slow.close();
  });
});

describe("올리기 전 확인", () => {
  const promptOf = (answers: string[]): Prompt & { asked: string[] } => {
    const asked: string[] = [];
    return {
      asked,
      hidden: async () => null,
      visible: async (question) => (asked.push(question), answers.shift() ?? null),
      close() {},
    };
  };
  const plan = { photos: 19873, bytes: 96.4 * 1024 ** 3, newFolders: 214 };

  it.each([["19873", 19873], ["19,873", 19873], [" 19 873 ", 19873], ["", null], ["약 2만", null], [null, null]])("%j를 친 수로 읽으면 %j", (text, value) => {
    expect(typedCount(text)).toBe(value);
  });

  it("로컬과 staging은 장 수만 친다", async () => {
    const lines: string[] = [];
    const prompt = promptOf(["19,873"]);
    expect(await confirmUpload(prompt, parseServer("https://chaenpics-staging.example.dev/api") as Server, plan, (l) => lines.push(l), () => {})).toBe(true);
    expect(lines.join("\n")).toContain("올릴 곳: STAGING  https://chaenpics-staging.example.dev/api");
    expect(lines.join("\n")).toContain("올릴 사진 19,873장 · 96.4GB · 새로 만들 폴더 214개");
    expect(prompt.asked).toHaveLength(1);
  });

  it("prod는 prod를 친 뒤 장 수를 쳐야 한다", async () => {
    const prod = parseServer("https://chaenpics-web.example.dev/api") as Server;
    expect(await confirmUpload(promptOf(["prod", "19873"]), prod, plan, () => {}, () => {})).toBe(true);
    const warnings: string[] = [];
    expect(await confirmUpload(promptOf(["19873", "19873"]), prod, plan, () => {}, (w) => warnings.push(w))).toBe(false);
    expect(await confirmUpload(promptOf(["prod", "19872"]), prod, plan, () => {}, (w) => warnings.push(w))).toBe(false);
    expect(warnings).toEqual(["prod를 치지 않아 올리지 않았어요", "친 수가 올릴 장 수(19,873)와 달라 올리지 않았어요"]);
  });
});
