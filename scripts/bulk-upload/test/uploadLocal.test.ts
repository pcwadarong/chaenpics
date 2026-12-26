/**
 * 진짜 API(`wrangler dev --local`, 로그인 켬)에 `runUpload`로 올려 본다. 서버 코드의 쿠키, Origin, 서명된 주소, R2의 해시 확인,
 * md5 확인, 묶음 확인을 그대로 거친다. 가짜 파일만 쓰고 staging과 prod에는 닿지 않는다.
 *
 * 끊김, 401, 5xx는 진짜 클라이언트를 감싸 그 요청에서만 오류를 낸다. 서버는 그대로라 다시 실행하면 서버가 아는 것으로 이어진다.
 * 시험들은 한 서버를 함께 쓰고 차례로 돈다. 사진은 시험마다 다른 내용이라 서로 섞이지 않는다.
 */
import { createHash } from "node:crypto";
import { rm, stat, utimes, writeFile } from "node:fs/promises";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { compare, readSnapshot, type ServerFolder, type ServerPhoto } from "../src/compare.ts";
import { type Client, openClient, parseServer, readAll, type Server, ServerError, SignedOut, type WriteRoute } from "../src/server.ts";
import { diskSource, readStream } from "../src/source.ts";
import { runUpload, type UploadOptions } from "../src/upload.ts";
import { account } from "../src/uploadReport.ts";
import type { Plan } from "../src/plan.ts";
import { CR3, fakeThumbnailer, JPEG, jpegBytes, MOV, plannedFile, planOf, thumbBytes } from "./fakePlan.ts";
import { canRunLocalApi, type LocalApi, startLocalApi } from "./localApi.ts";

const sha = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

describe.skipIf(!canRunLocalApi)("로컬 wrangler dev에 올리기", () => {
  let api: LocalApi;
  let root: string;
  let server: Server;

  beforeAll(async () => {
    api = await startLocalApi({ login: true });
    root = path.join(api.base, "사진");
    server = parseServer(api.url) as Server;
  }, 180_000);

  afterAll(async () => {
    await api?.stop();
    if (api !== undefined) await rm(api.base, { recursive: true, force: true });
  }, 30_000);

  const realClient = () => openClient(server, api.cookie);

  /** 진짜 클라이언트를 감싸 `fail`이 오류를 주는 요청만 실패시킨다. */
  function wrapped(fail: (route: WriteRoute, body: Record<string, unknown>, call: number) => Error | null): Client {
    const inner = realClient();
    let calls = 0;
    return {
      server: inner.server,
      request: inner.request,
      async send(route, body) {
        const error = fail(route, body as Record<string, unknown>, ++calls);
        if (error !== null) throw error;
        return inner.send(route, body);
      },
    };
  }

  async function upload(plan: Plan, options: Partial<UploadOptions> & { snapshotFirst?: Awaited<ReturnType<typeof readSnapshot>> } = {}) {
    const comparison = compare(plan, options.snapshotFirst ?? (await readSnapshot(realClient())));
    const thumbs = fakeThumbnailer();
    let current = options.client?.() ?? realClient();
    const run = await runUpload({
      comparison,
      thumbs,
      source: diskSource,
      readStream,
      retryDelayMs: () => 5,
      renew: async () => (current = realClient()),
      ...options,
      client: () => current,
    });
    return { comparison, run, thumbs, final: account(comparison, run) };
  }

  /** 앱과 같은 순서로 한 장을 올린다(시험 준비). 스크립트 밖의 "폰에서 먼저 올린 사진"이다. */
  async function phoneUpload(bytes: Buffer, fileName: string, folderId: string): Promise<string> {
    const sha256 = sha(bytes);
    const issued = await api.api("POST", "/uploads", { sha256, file_name: fileName });
    const uploads = (issued.body as { uploads: Record<string, { method: string; url: string; headers: Record<string, string> } | null> }).uploads;
    for (const [name, target] of Object.entries(uploads)) {
      if (target === null) continue;
      const body = name === "original" ? bytes : Buffer.from(name);
      expect((await fetch(new URL(target.url, api.url), { method: target.method, headers: target.headers, body })).status).toBe(200);
    }
    const recorded = await api.api("POST", "/photos", {
      folder_id: folderId, sha256, file_name: fileName, mime: "image/jpeg", bytes: bytes.length, md5: createHash("md5").update(bytes).digest("hex"),
      width: 1, height: 1, duration_ms: null, kind: "photo", favorite: false, film_stock: null, roll_no: null,
      taken_at_original: "2026-10-02T05:30:00Z", taken_at_override: null, tz_offset: 540, lat: null, lng: null, location_override: null,
      place_name: null, source: "photo_library", source_asset_id: "phone-asset", exif_json: null,
    });
    expect(recorded.status).toBe(201);
    return recorded.body.id as string;
  }

  const serverPhotos = async () => (await readAll(realClient(), "GET /photos")).items as ServerPhoto[];
  const serverFolders = async () => (await readAll(realClient(), "GET /folders")).items as ServerFolder[];
  const photoOf = async (sha256: string) => (await serverPhotos()).find((p) => p.sha256 === sha256);

  /** 서버를 거쳐 R2의 파일 바이트를 받는다. 서버가 그 사진 id에 붙여 둔 키의 파일이다. */
  async function stored(photoId: string, file: "original" | "thumb_sm" | "thumb_lg" | "live_video"): Promise<Buffer> {
    const response = await fetch(`${api.url}/photos/${photoId}/${file}`, { headers: { cookie: `__Host-session=${api.cookie}` }, redirect: "manual" });
    expect(response.status).toBe(302);
    return Buffer.from(await (await fetch(new URL(response.headers.get("location")!, api.url))).arrayBuffer());
  }

  /** 앱 폴더 경로. */
  async function folderPath(id: string): Promise<string[]> {
    const folders = await serverFolders();
    const names: string[] = [];
    for (let current = folders.find((f) => f.id === id); current !== undefined; current = folders.find((f) => f.id === current!.parent_id)) {
      names.unshift(current.name);
    }
    return names;
  }

  it("처음부터: 폴더를 만들고, 라이브와 RAW 묶음까지 각 사진의 원본, 썸네일, 영상을 섞지 않고 올린다", async () => {
    const inbox = await plannedFile(root, "inbox.jpg", await jpegBytes("처음 받은 편지함"), JPEG, []);
    const jeju = await plannedFile(root, "여행/2026.10 제주/jeju.jpg", await jpegBytes("처음 제주"), JPEG, ["여행", "2026.10 제주"]);
    const family = await plannedFile(root, "가족/2026/fam.jpg", await jpegBytes("처음 가족"), JPEG, ["가족", "2026"]);
    const livePhoto = await plannedFile(root, "live.jpg", await jpegBytes("처음 라이브"), JPEG, []);
    const liveVideo = await plannedFile(root, "live.mov", Buffer.from("가짜 라이브 영상 처음"), MOV, []);
    const picture = await plannedFile(root, "카메라/IMG_1.JPG", await jpegBytes("처음 RAW 짝 사진"), JPEG, ["카메라"]);
    const raw = await plannedFile(root, "카메라/IMG_1.CR3", Buffer.from("가짜 RAW 처음"), CR3, ["카메라"]);
    // 폰에서 먼저 올린 같은 사진(받은 편지함에 있음)과 휴지통에 있는 사진. 둘 다 건드리지 않는다.
    const phoneBytes = await jpegBytes("처음 폰에서 먼저");
    const phoneFirst = await plannedFile(root, "가족/phone.jpg", phoneBytes, JPEG, ["가족"]);
    const phoneId = await phoneUpload(phoneBytes, "phone.jpg", "folder-inbox");
    const trashBytes = await jpegBytes("처음 휴지통");
    const trashed = await plannedFile(root, "trash.jpg", trashBytes, JPEG, []);
    const trashedId = await phoneUpload(trashBytes, "trash.jpg", "folder-inbox");
    expect((await api.api("POST", "/photos/trash", { photo_ids: [trashedId] })).status).toBe(200);

    const plan = planOf(root, [
      { kind: "photo", file: inbox },
      { kind: "photo", file: jeju },
      { kind: "photo", file: family },
      { kind: "live", photo: livePhoto, video: liveVideo },
      { kind: "raw", picture, raw },
      { kind: "photo", file: phoneFirst },
      { kind: "photo", file: trashed },
    ]);
    const { run, final, thumbs } = await upload(plan, { lanes: 3 });

    expect(run.halt).toBeNull();
    expect(Object.fromEntries([...run.results].map(([file, r]) => [path.relative(root, file), r.bucket]))).toEqual({
      "inbox.jpg": "uploaded",
      "여행/2026.10 제주/jeju.jpg": "uploaded",
      "가족/2026/fam.jpg": "uploaded",
      "live.jpg": "uploaded",
      "live.mov": "uploaded",
      "카메라/IMG_1.JPG": "uploaded",
      "카메라/IMG_1.CR3": "uploaded",
    });
    // 훑은 항목 9개 = 올림 7 + 건너뜀 1(폰에서 먼저) + 못 올림 1(휴지통).
    expect(final.counts).toEqual({ uploaded: 7, skipped: 1, left: 1 });
    expect(final.liveUploaded).toBe(1);
    expect(final.rows.find((r) => r.path === trashed.path)!.result.reason).toContain("휴지통에 있어요");

    // 서버가 기록한 것: 폴더, 라이브 영상, 묶음, 그리고 R2의 파일이 그 사진의 것인지.
    const photos = await serverPhotos();
    const by = (file: { sha256: string }) => photos.find((p) => p.sha256 === file.sha256)!;
    expect(await folderPath(by(inbox).folder_id)).toEqual(["받은 편지함"]);
    expect(by(jeju).folder_id).toBe("folder-jeju");
    expect(await folderPath(by(family).folder_id)).toEqual(["가족", "2026"]);
    expect(await folderPath(by(picture).folder_id)).toEqual(["카메라"]);
    expect(by(livePhoto).live_video_key).toBe(`live/${liveVideo.sha256}.mov`);
    expect(by(picture).bundle_id).not.toBeNull();
    expect(by(raw).bundle_id).toBe(by(picture).bundle_id);
    for (const file of [inbox, jeju, family, livePhoto, picture, raw]) {
      const id = by(file).id;
      const from = file === raw ? picture : file;
      expect((await stored(id, "original")).equals(await diskBytes(file.path))).toBe(true);
      expect((await stored(id, "thumb_sm")).toString()).toBe(thumbBytes("sm", { sha256: file.sha256, source: { sha256: from.sha256 } as never }).toString());
      expect((await stored(id, "thumb_lg")).toString()).toBe(thumbBytes("lg", { sha256: file.sha256, source: { sha256: from.sha256 } as never }).toString());
    }
    expect((await stored(by(livePhoto).id, "live_video")).equals(await diskBytes(liveVideo.path))).toBe(true);
    // 폰에서 먼저 올린 사진은 옮기지 않았다. 휴지통 사진은 휴지통 그대로다.
    expect(photos.find((p) => p.id === phoneId)!.folder_id).toBe("folder-inbox");
    expect(photos.some((p) => p.id === trashedId)).toBe(false);
    expect(thumbs.made.sort()).toEqual([inbox, jeju, family, livePhoto, picture, raw].map((f) => f.sha256).sort());

    // 같은 계획을 다시 실행하면 새로 올리는 것이 없다.
    const again = await upload(plan);
    expect(again.comparison.matched.filter((m) => m.verdict === "new")).toEqual([]);
    expect(again.run.results.size).toBe(0);
    expect(again.thumbs.made).toEqual([]);
    expect(again.final.counts).toEqual({ uploaded: 0, skipped: 8, left: 1 });
  }, 120_000);

  it("R2에 다 보낸 뒤 기록 전에 끊기면, 다음 실행은 보내지 않고 기록만 해 올림으로 센다", async () => {
    const file = await plannedFile(root, "끊김/cut.jpg", await jpegBytes("기록 전에 끊김"), JPEG, ["끊김"]);
    const plan = planOf(root, [{ kind: "photo", file }]);
    const cut = wrapped((route) => (route === "POST /photos" ? new ServerError("서버에 닿지 못했어요(시험)") : null));
    const first = await upload(plan, { client: () => cut });
    expect(first.run.results.get(file.path)).toMatchObject({ bucket: "left", retry: true });
    expect(first.run.halt).toBeNull();
    expect(await photoOf(file.sha256)).toBeUndefined();

    const second = await upload(plan);
    expect(second.run.results.get(file.path)?.bucket).toBe("uploaded");
    // 썸네일은 R2에 이미 있어 다시 만들지 않았다(서버가 주소를 주지 않음).
    expect(second.thumbs.made).toEqual([]);
    expect((await stored((await photoOf(file.sha256))!.id, "original")).equals(await diskBytes(file.path))).toBe(true);
  }, 60_000);

  it("견준 뒤 휴지통으로 간 사진, 먼저 생긴 사진, 먼저 생긴 폴더", async () => {
    const before = await readSnapshot(realClient());
    const trashBytes = await jpegBytes("사이에 휴지통");
    const lateTrash = await plannedFile(root, "사이/t.jpg", trashBytes, JPEG, ["사이"]);
    const existsBytes = await jpegBytes("사이에 생김");
    const lateExists = await plannedFile(root, "사이/e.jpg", existsBytes, JPEG, ["사이"]);
    const fresh = await plannedFile(root, "사이/n.jpg", await jpegBytes("사이 새 사진"), JPEG, ["사이"]);
    const trashId = await phoneUpload(trashBytes, "t.jpg", "folder-inbox");
    expect((await api.api("POST", "/photos/trash", { photo_ids: [trashId] })).status).toBe(200);
    const existsId = await phoneUpload(existsBytes, "e.jpg", "folder-inbox");
    const made = await api.api("POST", "/folders", { name: "사이", parent_id: null });
    expect(made.status).toBe(201);

    const { run } = await upload(planOf(root, [lateTrash, lateExists, fresh].map((file) => ({ kind: "photo" as const, file }))), { snapshotFirst: before, lanes: 1 });
    expect(run.results.get(lateTrash.path)).toMatchObject({ bucket: "left", photoId: trashId });
    expect(run.results.get(lateTrash.path)!.reason).toContain("휴지통");
    expect(run.results.get(lateExists.path)).toMatchObject({ bucket: "skipped", photoId: existsId });
    expect(run.results.get(fresh.path)?.bucket).toBe("uploaded");
    // 폴더는 하나만 있고, 새 사진은 먼저 생긴 그 폴더에 들어갔다. 이미 있던 사진은 받은 편지함 그대로다.
    const named = (await serverFolders()).filter((f) => f.name === "사이" && f.parent_id === null);
    expect(named.map((f) => f.id)).toEqual([made.body.id]);
    expect((await photoOf(fresh.sha256))!.folder_id).toBe(made.body.id);
    expect((await photoOf(lateExists.sha256))!.folder_id).toBe("folder-inbox");
  }, 60_000);

  it("계획 뒤 바뀐 파일은 올리지 않는다(크기와 시각이 같아도 내용으로 잡는다)", async () => {
    const sameSize = await plannedFile(root, "바뀜/same.jpg", await jpegBytes("바뀌기 전 A"), JPEG, ["바뀜"]);
    const grown = await plannedFile(root, "바뀜/grown.jpg", await jpegBytes("바뀌기 전 B"), JPEG, ["바뀜"]);
    const plan = planOf(root, [{ kind: "photo", file: sameSize }, { kind: "photo", file: grown }]);
    const comparison = compare(plan, await readSnapshot(realClient()));
    await writeFile(sameSize.path, await jpegBytes("바뀌기 전 Z"));
    await utimes(sameSize.path, sameSize.mtimeMs / 1000, sameSize.mtimeMs / 1000);
    expect(await stat(sameSize.path)).toMatchObject({ size: sameSize.size, mtimeMs: sameSize.mtimeMs });
    await writeFile(grown.path, await jpegBytes("바뀐 뒤, 더 길어짐"));

    const thumbs = fakeThumbnailer();
    const run = await runUpload({ comparison, client: realClient, renew: async () => null, thumbs, source: diskSource, readStream, retryDelayMs: () => 5 });
    expect(run.results.get(sameSize.path)).toMatchObject({ bucket: "left", retry: true });
    expect(run.results.get(sameSize.path)!.reason).toContain("내용이 바뀌었어요");
    expect(run.results.get(grown.path)!.reason).toContain("크기나 고친 시각");
    expect(thumbs.made).toEqual([]);
    expect(await photoOf(sameSize.sha256)).toBeUndefined();
    expect(await photoOf(grown.sha256)).toBeUndefined();
  }, 60_000);

  it("RAW 짝: 사진이 안 되면 RAW도 보내지 않고, 사진만 기록되면 반쪽으로 센 뒤 다음 실행에서 같은 묶음으로 잇는다", async () => {
    const pictureA = await plannedFile(root, "짝/A.JPG", await jpegBytes("짝 A 사진"), JPEG, ["짝"]);
    const rawA = await plannedFile(root, "짝/A.CR3", Buffer.from("짝 A RAW"), CR3, ["짝"]);
    const pictureB = await plannedFile(root, "짝/B.JPG", await jpegBytes("짝 B 사진"), JPEG, ["짝"]);
    const rawB = await plannedFile(root, "짝/B.CR3", Buffer.from("짝 B RAW"), CR3, ["짝"]);
    const plan = planOf(root, [{ kind: "raw", picture: pictureA, raw: rawA }, { kind: "raw", picture: pictureB, raw: rawB }]);
    const comparison = compare(plan, await readSnapshot(realClient()));
    // A의 사진 파일을 계획 뒤에 바꾼다. B는 RAW를 기록하는 요청만 끊긴다.
    await writeFile(pictureA.path, await jpegBytes("짝 A 사진 바뀜!"));
    const cutRaw = wrapped((route, body) => (route === "POST /photos" && body.sha256 === rawB.sha256 ? new ServerError("서버에 닿지 못했어요(시험)") : null));
    const run = await runUpload({ comparison, client: () => cutRaw, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 5, lanes: 1 });

    expect(run.results.get(pictureA.path)?.bucket).toBe("left");
    expect(run.results.get(rawA.path)).toMatchObject({ bucket: "left", retry: true });
    expect(run.results.get(rawA.path)!.reason).toContain("먼저 올라가지 못해 미뤘어요");
    expect(await photoOf(rawA.sha256)).toBeUndefined();
    expect(run.results.get(pictureB.path)?.bucket).toBe("uploaded");
    expect(run.results.get(rawB.path)).toMatchObject({ bucket: "left", retry: true });
    expect(run.halfPairs).toBe(1);

    const again = await upload(planOf(root, [{ kind: "raw", picture: pictureB, raw: rawB }]));
    expect(again.run.results.get(rawB.path)?.bucket).toBe("uploaded");
    expect(again.run.results.has(pictureB.path)).toBe(false);
    expect(again.run.halfPairs).toBe(0);
    // 나중에 기록한 RAW도 사진과 같은 묶음이다. RAW 썸네일은 짝 사진으로 만든 것이다.
    const b = (await photoOf(pictureB.sha256))!;
    const r = (await photoOf(rawB.sha256))!;
    expect(r.bundle_id).toBe(b.bundle_id);
    expect((await stored(r.id, "thumb_sm")).toString()).toBe(thumbBytes("sm", { sha256: rawB.sha256, source: { sha256: pictureB.sha256 } as never }).toString());
  }, 60_000);

  it("401이면 로그인 값을 한 번만 다시 받고 이어 간다", async () => {
    const files = await Promise.all(["x", "y", "z"].map(async (n) => plannedFile(root, `다시 로그인/${n}.jpg`, await jpegBytes(`다시 로그인 ${n}`), JPEG, ["다시 로그인"])));
    let expired = true;
    const stale = wrapped((route) => (expired ? new SignedOut(route) : null));
    let renewals = 0;
    let current: Client = stale;
    const thumbs = fakeThumbnailer();
    const comparison = compare(planOf(root, files.map((file) => ({ kind: "photo" as const, file }))), await readSnapshot(realClient()));
    const run = await runUpload({
      comparison,
      client: () => current,
      renew: async () => {
        renewals++;
        expired = false;
        current = realClient();
        return current;
      },
      thumbs,
      source: diskSource,
      readStream,
      retryDelayMs: () => 5,
      lanes: 3,
    });
    expect(renewals).toBe(1);
    expect([...run.results.values()].map((r) => r.bucket)).toEqual(["uploaded", "uploaded", "uploaded"]);
  }, 60_000);

  it("다시 로그인하지 못하면 멈추고, 남은 사진은 다시 실행할 것으로 센다", async () => {
    const files = await Promise.all(["p", "q"].map(async (n) => plannedFile(root, `로그인 실패/${n}.jpg`, await jpegBytes(`로그인 실패 ${n}`), JPEG, ["로그인 실패"])));
    const comparison = compare(planOf(root, files.map((file) => ({ kind: "photo" as const, file }))), await readSnapshot(realClient()));
    const stale = wrapped((route) => new SignedOut(route));
    const run = await runUpload({ comparison, client: () => stale, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, lanes: 1 });
    expect(run.halt?.reason).toBe("login");
    expect([...run.results.values()].every((r) => r.bucket === "left" && r.retry === true)).toBe(true);
    expect(account(comparison, run).retryable).toBe(2);
  }, 60_000);

  it("5xx가 연달아 이어지면 새 사진을 시작하지 않고 멈춘다(무료 한도 안내)", async () => {
    const files = await Promise.all(["1", "2", "3", "4", "5"].map(async (n) => plannedFile(root, `한도/${n}.jpg`, await jpegBytes(`한도 ${n}`), JPEG, ["한도"])));
    const comparison = compare(planOf(root, files.map((file) => ({ kind: "photo" as const, file }))), await readSnapshot(realClient()));
    let uploadsCalls = 0;
    const limited = wrapped((route) => (route === "POST /uploads" && ++uploadsCalls > 0 ? new ServerError("서버가 거절했어요(POST /uploads, 500 internal)", 500, "internal") : null));
    const run = await runUpload({ comparison, client: () => limited, renew: async () => null, thumbs: fakeThumbnailer(), source: diskSource, readStream, retryDelayMs: () => 5, lanes: 1 });
    expect(run.halt?.reason).toBe("server");
    expect(run.halt?.message).toContain("오전 9시");
    // 사진마다 세 번 보내고, 세 장이 그렇게 실패하면 멈춘다. 남은 두 장은 시작하지 않았다.
    expect(uploadsCalls).toBe(9);
    const reasons = files.map((f) => run.results.get(f.path)!);
    expect(reasons.every((r) => r.bucket === "left" && r.retry === true)).toBe(true);
    expect(reasons.slice(3).every((r) => r.reason.startsWith("멈춰서 아직 올리지 않았어요"))).toBe(true);
    for (const file of files) expect(await photoOf(file.sha256)).toBeUndefined();
  }, 60_000);
});

const diskBytes = async (file: string) => {
  const chunks: Uint8Array[] = [];
  await diskSource.read(file, (chunk) => chunks.push(Buffer.from(chunk)));
  return Buffer.concat(chunks);
};
