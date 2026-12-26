/**
 * 진짜 API를 이 컴퓨터에 띄워(`wrangler dev --local`, 따로 만든 저장 폴더와 포트) `node bulk.ts compare`가 끝까지 도는지 본다.
 * 서버의 목록 모양, 받은 편지함, 폴더 경로, 휴지통을 가짜가 아니라 서버 코드 그대로 거친다. staging과 prod에는 닿지 않는다.
 *
 * 로컬 설정(`LOCAL_DEV`)은 localhost 요청을 로그인 없이 받아서 쿠키 검사는 여기서 보지 않는다. 그건 `compareCli.test.ts`가 본다.
 * api의 의존성(wrangler)이 깔린 맥에서만 돈다. 시드(api/seed/images.swift)가 목 사진을 macOS의 swift로 만들어서
 * 리눅스와 윈도우 CI에서는 건너뛴다. compare를 고치면 맥에서 이 파일을 직접 돌린다.
 * 띄운 서버는 그 프로세스 묶음(PID)만 끈다.
 */
import { type ChildProcess, execFile, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { allFiles, fakeJpeg, runBulk } from "./bulkRun.ts";

const API = fileURLToPath(new URL("../../../api/", import.meta.url));
const WRANGLER = path.join(API, "node_modules", ".bin", "wrangler");
const COOKIE = "bG9jYWwtY2FuYXJ5LWNvb2tpZQ.bG9jYWwtc2lnbmF0dXJl";
const run = promisify(execFile);

/** 시드가 넣는 목데이터(앱과 같은 파일). 시험이 올린 둘 가운데 하나는 휴지통으로 보낸다. */
const library = JSON.parse(readFileSync(new URL("../../../ios/Chaenpics/Resources/MockData/library.json", import.meta.url), "utf8")) as {
  folders: unknown[];
  photos: { deleted_at: string | null }[];
};
const SEEDED = {
  photos: library.photos.filter((photo) => photo.deleted_at === null).length + 1,
  trash: library.photos.filter((photo) => photo.deleted_at !== null).length + 1,
  folders: library.folders.length,
};
const serverCounts = `지금 서버 사진 ${SEEDED.photos}장 · 휴지통 ${SEEDED.trash}장 · 폴더 ${SEEDED.folders}개`;

async function freePort(): Promise<number> {
  const server = createServer();
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as { port: number };
  await new Promise((resolve) => server.close(resolve));
  return port;
}

describe.skipIf(!existsSync(WRANGLER) || process.platform !== "darwin")("로컬 wrangler dev와 견주기", () => {
  let base: string;
  let root: string;
  let url: string;
  let dev: ChildProcess | undefined;
  let devLog = "";

  const api = async (method: string, route: string, body?: unknown) => {
    const response = await fetch(`${url}${route}`, {
      method,
      headers: { "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: response.status, body: (await response.json()) as Record<string, any> };
  };

  /** 앱과 같은 순서로 한 장을 올린다. 시험 준비로만 쓰고, 스크립트에는 이런 코드가 없다. */
  async function uploadPhoto(bytes: Buffer, fileName: string, folderId: string): Promise<string> {
    const sha256 = createHash("sha256").update(bytes).digest("hex");
    const md5 = createHash("md5").update(bytes).digest("hex");
    const issued = await api("POST", "/uploads", { sha256, file_name: fileName });
    expect(issued.status).toBe(200);
    const { original, thumb_sm, thumb_lg } = issued.body.uploads;
    for (const [target, body] of [[original, bytes], [thumb_sm, Buffer.from("sm")], [thumb_lg, Buffer.from("lg")]] as const) {
      expect((await fetch(target.url, { method: target.method, headers: target.headers, body })).status).toBe(200);
    }
    const recorded = await api("POST", "/photos", {
      folder_id: folderId,
      sha256,
      file_name: fileName,
      mime: "image/jpeg",
      bytes: bytes.length,
      md5,
      width: 1,
      height: 1,
      duration_ms: null,
      kind: "photo",
      favorite: false,
      film_stock: null,
      roll_no: null,
      taken_at_original: "2026-10-02T05:30:00Z",
      taken_at_override: null,
      tz_offset: 540,
      lat: null,
      lng: null,
      location_override: null,
      place_name: null,
      source: "photo_library",
      source_asset_id: null,
      exif_json: null,
    });
    expect(recorded.status).toBe(201);
    return recorded.body.id;
  }

  beforeAll(async () => {
    base = await mkdtemp(path.join(tmpdir(), "bulk-local-server-"));
    const persist = path.join(base, "state");
    await run(WRANGLER, ["d1", "migrations", "apply", "DB", "--local", "--persist-to", persist], { cwd: API, env: { ...process.env, CI: "1" } });
    await run(process.execPath, ["seed/run.ts", "--persist-to", persist], { cwd: API });
    const port = await freePort();
    url = `http://127.0.0.1:${port}`;
    // 프로세스 묶음으로 띄워 끝날 때 그 묶음만 끈다(wrangler가 workerd를 자식으로 띄운다).
    dev = spawn(WRANGLER, ["dev", "--local", "--ip", "127.0.0.1", "--port", String(port), "--persist-to", persist], {
      cwd: API,
      detached: true,
      env: { ...process.env, CI: "1", WRANGLER_SEND_METRICS: "false" },
      stdio: ["ignore", "pipe", "pipe"],
    });
    dev.stdout!.on("data", (chunk) => (devLog += chunk));
    dev.stderr!.on("data", (chunk) => (devLog += chunk));
    const deadline = Date.now() + 90_000;
    for (;;) {
      const ready = await fetch(`${url}/folders/inbox`).then((r) => r.ok, () => false);
      if (ready) break;
      if (Date.now() > deadline || dev.exitCode !== null) throw new Error(`wrangler dev가 뜨지 않았다\n${devLog}`);
      await new Promise((resolve) => setTimeout(resolve, 300));
    }

    root = path.join(base, "사진");
    await mkdir(path.join(root, "여행", "2026.10 제주", "3일차"), { recursive: true });
    await mkdir(path.join(root, "가족"), { recursive: true });
    const existing = await fakeJpeg("서버에 이미 있음");
    const trashed = await fakeJpeg("휴지통에 있음");
    await writeFile(path.join(root, "여행", "2026.10 제주", "a.jpg"), existing);
    await writeFile(path.join(root, "b.jpg"), trashed);
    await writeFile(path.join(root, "여행", "2026.10 제주", "3일차", "c.jpg"), await fakeJpeg("새로 1"));
    await writeFile(path.join(root, "가족", "d.jpg"), await fakeJpeg("새로 2"));
    await writeFile(path.join(root, "e.jpg"), await fakeJpeg("새로 3"));
    await uploadPhoto(existing, "a.jpg", "folder-jeju");
    const trashedId = await uploadPhoto(trashed, "b.jpg", "folder-inbox");
    expect((await api("POST", "/photos/trash", { photo_ids: [trashedId] })).status).toBe(200);
  }, 180_000);

  afterAll(async () => {
    if (dev?.pid !== undefined && dev.exitCode === null) {
      const closed = new Promise((resolve) => dev!.once("close", resolve));
      process.kill(-dev.pid, "SIGTERM");
      await Promise.race([closed, new Promise((resolve) => setTimeout(resolve, 10_000))]);
    }
    if (base !== undefined) await rm(base, { recursive: true, force: true });
  }, 30_000);

  it("서버의 폴더, 사진, 휴지통을 끝까지 받아 계획과 나눈다", async () => {
    const reports = path.join(base, "보고서");
    const result = await runBulk(["compare", root, "--server", url, "--report-dir", reports], `${COOKIE}\n`, { LOCALAPPDATA: base });

    expect(result.code, `${result.stderr}\n${devLog}`).toBe(0);
    expect(result.stdout).toContain(`서버: 로컬  ${url}\n${serverCounts}`);
    expect(result.stdout).toContain("올릴 것          3장");
    expect(result.stdout).toContain("  받은 편지함에   1장");
    // 여행, 2026.10 제주는 시드에 있고 3일차와 가족은 없다(목데이터의 폴더 이름이 바뀌면 이 시험도 고친다).
    expect(result.stdout).toContain("새로 만들 폴더    2개   이미 있는 폴더 2개에도 넣음");
    expect(result.stdout).toContain("+ 가족 (1장)");
    expect(result.stdout).toContain("+ 여행 / 2026.10 제주 / 3일차 (1장)");
    expect(result.stdout).toContain("이미 서버에 있음  1장");
    expect(result.stdout).not.toContain("계획과 다른 폴더에 있음");
    expect(result.stdout).toContain("휴지통에 있음     1장");
    expect(result.stdout).toContain("합계: 훑은 항목 5개 = 새로 올림 3 + 라이브 영상 0 + 이미 있음 1 + 휴지통 1");
    expect(result.stdout).toContain("아직 아무것도 올리지 않았어요.");

    // 견준 뒤에도 서버는 그대로다. 사진, 휴지통, 폴더 수가 같다.
    const after = await runBulk(["compare", root, "--server", url, "--report-dir", reports], `${COOKIE}\n`, { LOCALAPPDATA: base });
    expect(after.stdout).toContain(serverCounts);

    const written = await allFiles(base);
    for (const [file, content] of written) expect(content.includes(COOKIE), file).toBe(false);
    expect(result.stdout + result.stderr + devLog).not.toContain(COOKIE);
  }, 120_000);
});
