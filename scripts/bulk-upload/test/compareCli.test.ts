/**
 * `node bulk.ts compare`를 실제로 띄워 가짜 API(`fakeServer.ts`)와 견준다.
 * 붙여 넣은 쿠키 값(과 서버가 준 새 값)을 심어 두고, 화면 출력과 만든 파일 어디에도 남지 않는지 본다.
 */
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { allFiles, fakeJpeg, runBulk } from "./bulkRun.ts";
import { type FakeServer, cursorOf, pathOf, startFakeServer } from "./fakeServer.ts";

const COOKIE = "Y2FuYXJ5LWNvb2tpZS1jbGk.c2lnbmF0dXJlLWNhbmFyeS1jbGk";
const RENEWED = "cmVuZXdlZC1jYW5hcnktY2xp.bmV3LXNpZ25hdHVyZS1jbGk";
const STALE = "c3RhbGUtY2FuYXJ5LWNsaQ.b2xkLXNpZ25hdHVyZS1jbGk";
const SECOND = "c2Vjb25kLWNhbmFyeS1jbGk.c2Vjb25kLXNpZ25hdHVyZQ";
const CANARIES = [COOKIE, RENEWED, STALE, SECOND];

const sha256 = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

const page = (items: unknown[]) => ({ items, next_cursor: null, revision: "r" });

describe("compare 명령", () => {
  let base: string;
  let root: string;
  let shas: Record<string, string>;
  let server: FakeServer;
  /** 지금 통하는 쿠키. 처음 통한 요청에 새 값을 주고, 그 뒤로는 새 값만 받는다(서버의 갱신과 같다). */
  let valid: string;
  let failPhotos = false;
  /** 사진 목록을 몇 번째 요청부터 실패시킬지. 훑은 뒤 두 번째 목록에서 실패하게 할 때 쓴다. */
  let failPhotosFrom = Number.POSITIVE_INFINITY;
  let photoCalls = 0;
  /** 휴지통 목록을 준 뒤 통하는 값을 이것으로 바꾼다(첫 목록 뒤 값이 끊긴 경우). */
  let switchAfterTrash: string | null = null;

  beforeAll(async () => {
    base = await mkdtemp(path.join(tmpdir(), "bulk-compare-cli-"));
    root = path.join(base, "사진");
    await mkdir(path.join(root, "여행", "2026.10 제주"), { recursive: true });
    await mkdir(path.join(root, "새 폴더"), { recursive: true });
    const files: Record<string, Buffer> = {
      "a.jpg": await fakeJpeg("이미 있음"),
      "b.jpg": await fakeJpeg("휴지통"),
      [path.join("여행", "2026.10 제주", "c.jpg")]: await fakeJpeg("새로, 있는 폴더"),
      [path.join("새 폴더", "d.jpg")]: await fakeJpeg("새로, 새 폴더"),
      "e.webm": Buffer.from([0x1a, 0x45, 0xdf, 0xa3, 1, 2, 3, 4]),
    };
    shas = {};
    for (const [name, bytes] of Object.entries(files)) {
      await writeFile(path.join(root, name), bytes);
      shas[name] = sha256(bytes);
    }
    const photo = (name: string, extra: Record<string, unknown> = {}) => ({
      id: `photo-${name}`,
      sha256: shas[name],
      folder_id: "folder-inbox",
      bytes: 1000,
      live_video_key: null,
      bundle_id: null,
      deleted_at: null,
      ...extra,
    });
    valid = COOKIE;
    server = await startFakeServer((request) => {
      if (request.cookie !== `__Host-session=${valid}`) return { status: 401, body: { error: "unauthorized" } };
      const renew = valid === COOKIE ? { "set-cookie": `__Host-session=${RENEWED}; Max-Age=2592000; Path=/; HttpOnly; Secure; SameSite=Strict` } : undefined;
      if (renew !== undefined) valid = RENEWED;
      const route = `${request.method} ${pathOf(request.url)}`;
      if (cursorOf(request.url) !== null) return { status: 400, body: { error: "invalid_cursor" } };
      const reply = (body: unknown) => ({ body, ...(renew === undefined ? {} : { headers: renew }) });
      if (route === "GET /api/folders/inbox") return reply({ id: "folder-inbox" });
      if (route === "GET /api/folders") {
        return reply(
          page([
            { id: "folder-inbox", parent_id: null, name: "받은 편지함" },
            { id: "folder-travel", parent_id: null, name: "여행" },
            { id: "folder-jeju", parent_id: "folder-travel", name: "2026.10 제주" },
          ]),
        );
      }
      if (route === "GET /api/photos") {
        photoCalls++;
        return failPhotos || photoCalls >= failPhotosFrom ? { status: 500, body: { error: "internal" } } : reply(page([photo("a.jpg")]));
      }
      if (route === "GET /api/photos/trash") {
        if (switchAfterTrash !== null) {
          valid = switchAfterTrash;
          switchAfterTrash = null;
        }
        return reply(page([photo("b.jpg", { deleted_at: "2026-12-20T00:00:00Z", purging: false })]));
      }
      return { status: 404, body: { error: "not_found" } };
    });
  }, 30_000);

  afterAll(async () => {
    await server?.close();
    await rm(base, { recursive: true, force: true });
  });

  it("401이면 다시 묻고, 맞는 값으로 견준 뒤 보고서를 남긴다. 붙여 넣은 값은 출력과 파일 어디에도 없다", async () => {
    const reports = path.join(base, "보고서");
    const input = ["모양이 틀린 값", STALE, `__Host-session=${COOKIE}`, ""].join("\r\n");
    const run = await runBulk(["compare", root, "--server", `${server.url}/api/`, "--report-dir", reports], input, { LOCALAPPDATA: base });

    expect(run.stderr).toContain("모양이");
    expect(run.stderr).toContain("401");
    expect(run.code, run.stderr).toBe(0);
    expect(run.stdout).toContain(`서버: 로컬  ${server.url}/api`);
    expect(run.stdout).toContain("지금 서버 사진 1장 · 휴지통 1장 · 폴더 3개");
    expect(run.stdout).toContain("올릴 것          2장");
    expect(run.stdout).toContain("새로 만들 폴더    1개   이미 있는 폴더 2개에도 넣음");
    expect(run.stdout).toContain("+ 새 폴더 (1장)");
    expect(run.stdout).toContain("이미 서버에 있음  1장");
    expect(run.stdout).toContain("휴지통에 있음     1장");
    expect(run.stdout).toContain("못 올림           1개");
    expect(run.stdout).toContain("합계: 훑은 항목 5개 = 새로 올림 2 + 라이브 영상 0 + 이미 있음 1 + 휴지통 1 + 같은 사진 0 + 못 올림 1");
    expect(run.stdout).toContain("아직 아무것도 올리지 않았어요.");
    expect(run.stdout).toContain("웹에서 로그아웃해도 브라우저의 쿠키만 지워지고");
    expect(run.stdout).toContain("SESSION_SECRET을 새 값으로 바꿔요");
    expect(run.stdout).toContain(`이 서버(로컬  ${server.url}/api)의 SESSION_SECRET을 새 값으로 바꿔요`);
    expect(run.stdout).toContain("docs/BULK_UPLOAD.md \"로그인 값 끊기\"");

    // 갱신된 값으로 이어 받았고, 길은 읽기 넷뿐이었다.
    const routes = new Set(server.requests.map((r) => `${r.method} ${pathOf(r.url)}`));
    expect([...routes].sort()).toEqual(["GET /api/folders", "GET /api/folders/inbox", "GET /api/photos", "GET /api/photos/trash"]);
    expect(server.requests.at(-1)!.cookie).toBe(`__Host-session=${RENEWED}`);

    const written = await allFiles(base);
    const reportFiles = [...written.keys()].filter((file) => file.startsWith(reports)).map((file) => path.basename(file));
    expect(reportFiles.map((name) => name.replace(/\d{8}-\d{6}-\d{3}/, "*")).sort()).toEqual(
      ["견주기-*.txt", "견주기-파일-*.csv", "견주기-폴더-*.csv", "요약-*.txt", "파일-*.csv"].sort(),
    );
    for (const canary of CANARIES) {
      expect(run.stdout).not.toContain(canary);
      expect(run.stderr).not.toContain(canary);
      for (const [file, content] of written) expect(content.includes(canary), file).toBe(false);
    }
    // 원본 폴더에는 새 파일이 없다.
    expect([...written.keys()].filter((file) => file.startsWith(root)).map((file) => path.relative(root, file)).sort()).toEqual(Object.keys(shas).sort());
  }, 60_000);

  it("목록을 다 받지 못하면 견주지 않고 보고서도 남기지 않는다", async () => {
    valid = COOKIE;
    failPhotos = true;
    const reports = path.join(base, "보고서-실패");
    try {
      const run = await runBulk(["compare", root, "--server", `${server.url}/api`, "--report-dir", reports], `${COOKIE}\n`, { LOCALAPPDATA: base });
      expect(run.code).toBe(1);
      expect(run.stderr).toContain("GET /photos, 500 internal");
      expect(run.stdout).not.toContain("아직 아무것도 올리지 않았어요");
      await expect(readdir(reports)).rejects.toThrow();
      for (const canary of CANARIES) expect(run.stdout + run.stderr).not.toContain(canary);
    } finally {
      failPhotos = false;
    }
  }, 60_000);

  it("https가 아닌 주소와 쿠키를 붙여 넣지 않은 경우는 서버에 닿기 전에 멈춘다", async () => {
    const before = server.requests.length;
    const http = await runBulk(["compare", root, "--server", "http://example.invalid/api"], `${COOKIE}\n`, { LOCALAPPDATA: base });
    expect(http.code).toBe(2);
    expect(http.stderr).toContain("https://");
    const empty = await runBulk(["compare", root, "--server", `${server.url}/api`], "", { LOCALAPPDATA: base });
    expect(empty.code).toBe(1);
    expect(empty.stderr).toContain("로그인하지 못해");
    const noServer = await runBulk(["compare", root], "", { LOCALAPPDATA: base });
    expect(noServer.code).toBe(2);
    expect(server.requests.length).toBe(before);
  }, 60_000);
  it("훑은 뒤 값이 끊기면(401) 다시 붙여 넣게 하고 이어서 견준다", async () => {
    valid = COOKIE;
    photoCalls = 0;
    switchAfterTrash = SECOND;
    const reports = path.join(base, "보고서-다시-로그인");
    const run = await runBulk(["compare", root, "--server", `${server.url}/api`, "--report-dir", reports], `${COOKIE}\n${SECOND}\n`, { LOCALAPPDATA: base });
    expect(run.code, run.stderr).toBe(0);
    expect(run.stderr).toContain("401");
    expect(run.stdout).toContain("아직 아무것도 올리지 않았어요.");
    expect(server.requests.at(-1)!.cookie).toBe(`__Host-session=${SECOND}`);
    for (const canary of CANARIES) expect(run.stdout + run.stderr).not.toContain(canary);
  }, 60_000);

  it("훑은 뒤 목록을 못 받아도 계획 보고서는 남기고, 로그인 값 안내를 보여 준다", async () => {
    valid = RENEWED;
    photoCalls = 0;
    failPhotosFrom = 2;
    const reports = path.join(base, "보고서-두번째-실패");
    try {
      const run = await runBulk(["compare", root, "--server", `${server.url}/api`, "--report-dir", reports], `${RENEWED}\n`, { LOCALAPPDATA: base });
      expect(run.code).toBe(1);
      expect(run.stderr).toContain("GET /photos, 500 internal");
      expect((await readdir(reports)).map((name) => name.replace(/\d{8}-\d{6}-\d{3}/, "*")).sort()).toEqual(["요약-*.txt", "파일-*.csv"]);
      expect(run.stdout).toContain("SESSION_SECRET을 새 값으로 바꿔요");
      expect(run.stdout).not.toContain("아직 아무것도 올리지 않았어요");
    } finally {
      failPhotosFrom = Number.POSITIVE_INFINITY;
    }
  }, 60_000);

  it("터미널이 아니면 로그인 값을 받지 않는다(시험용 환경 변수가 없을 때)", async () => {
    const before = server.requests.length;
    const run = await runBulk(["compare", root, "--server", `${server.url}/api`], `${COOKIE}\n`, {
      LOCALAPPDATA: base,
      CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS: "",
    });
    expect(run.code).toBe(2);
    expect(run.stderr).toContain("터미널(PowerShell 창)에서 직접 붙여 넣어");
    expect(run.stderr).not.toContain("Git Bash");
    // Git Bash(mintty)는 Node에 터미널로 보이지 않아 PowerShell로 실행하라고 알린다.
    const gitBash = await runBulk(["compare", root, "--server", `${server.url}/api`], `${COOKIE}\n`, {
      LOCALAPPDATA: base,
      CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS: "",
      MSYSTEM: "MINGW64",
    });
    expect(gitBash.code).toBe(2);
    expect(gitBash.stderr).toContain("PowerShell 창을 열어");
    expect(server.requests.length).toBe(before);
  }, 60_000);
  it.skipIf(process.platform === "win32")("로그인한 뒤 Ctrl+C로 멈춰도 로그인 값 안내를 보여 준다", async () => {
    valid = RENEWED;
    let sent = false;
    const run = await runBulk(["compare", root, "--server", `${server.url}/api`], `${RENEWED}\n`, { LOCALAPPDATA: base }, (stdout, child) => {
      if (!sent && stdout.includes("로그인됐어요")) {
        sent = true;
        child.kill("SIGINT");
      }
    });
    expect(sent).toBe(true);
    expect(run.code).toBe(130);
    expect(run.stdout).toContain("멈췄어요. 아무것도 올리지 않았어요.");
    expect(run.stdout).toContain("SESSION_SECRET을 새 값으로 바꿔요");
    expect(run.stdout + run.stderr).not.toContain(RENEWED);
  }, 60_000);
});
