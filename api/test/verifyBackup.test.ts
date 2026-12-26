import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type IncomingHttpHeaders, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  CHECKED_PREFIXES,
  compareBackup,
  type DiskFile,
  expectedFiles,
  formatReport,
  hasProblems,
  hashFromKey,
  type ServerPhoto,
} from "../../scripts/backup-compare.ts";

const SCRIPT = join(import.meta.dirname, "../../scripts/verify-backup.ts");
const BACKUP_SCRIPT = join(import.meta.dirname, "../../scripts/backup.sh");

const sha = (text: string) => createHash("sha256").update(text).digest("hex");

/** 내용으로 정한 키를 가진 가짜 사진. 실제 사진이 아니라 짧은 글자다. */
function photo(id: string, content: string, liveContent?: string): ServerPhoto {
  return {
    id,
    sha256: sha(content),
    bytes: Buffer.byteLength(content),
    r2_key: `originals/${sha(content)}.jpg`,
    live_video_key: liveContent === undefined ? null : `live/${sha(liveContent)}.mov`,
  };
}

const onDisk = (key: string, content: string): DiskFile => ({ key, bytes: Buffer.byteLength(content), sha256: sha(content) });

describe("견주기", () => {
  it("서버의 원본과 영상이 모두 같으면 문제가 없다", () => {
    const a = photo("p1", "a", "a-live");
    const report = compareBackup(expectedFiles([a]), [onDisk(a.r2_key, "a"), onDisk(a.live_video_key!, "a-live")]);
    expect(report).toMatchObject({ expected: 2, ok: 2, missing: [], different: [], extras: [] });
    expect(hasProblems(report)).toBe(false);
  });

  it("빠진 원본과 영상을 사진 id와 함께 알린다", () => {
    const a = photo("p1", "a", "a-live");
    const report = compareBackup(expectedFiles([a]), [onDisk(a.r2_key, "a")]);
    expect(report.missing).toEqual([{ key: a.live_video_key, sha256: sha("a-live"), bytes: null, photo_ids: ["p1"] }]);
    expect(hasProblems(report)).toBe(true);
    expect(formatReport(report)).toContain(`${a.live_video_key}  사진 p1`);
  });

  it("같은 이름인데 해시가 다르면 다른 것이다", () => {
    const a = photo("p1", "a");
    // 크기는 같고 내용만 다르다
    const report = compareBackup(expectedFiles([a]), [onDisk(a.r2_key, "b")]);
    expect(report.different).toEqual([{ expected: expect.objectContaining({ key: a.r2_key }), actual: onDisk(a.r2_key, "b") }]);
    expect(report.ok).toBe(0);
    expect(hasProblems(report)).toBe(true);
    expect(formatReport(report)).toContain(`SHA-256 서버 ${sha("a")} / 백업 ${sha("b")}`);
  });

  it("크기가 다르면 다른 것이다", () => {
    const a = photo("p1", "a");
    const report = compareBackup(expectedFiles([a]), [{ key: a.r2_key, bytes: 999, sha256: sha("a") }]);
    expect(report.different).toHaveLength(1);
    expect(formatReport(report)).toContain("크기 서버 1 / 백업 999");
  });

  it("라이브 영상은 크기를 모르니 키의 해시로만 본다", () => {
    const a = photo("p1", "a", "a-live");
    const report = compareBackup(expectedFiles([a]), [onDisk(a.r2_key, "a"), onDisk(a.live_video_key!, "고쳐진 영상")]);
    expect(report.different.map(({ expected }) => expected.key)).toEqual([a.live_video_key]);
  });

  it("서버에 없는 여분은 알리지만, 이름과 내용이 맞으면 문제가 아니다", () => {
    const purged = onDisk(`originals/${sha("지운 사진")}.heic`, "지운 사진");
    const report = compareBackup([], [purged]);
    expect(report.extras).toEqual([{ file: purged, name_matches: true }]);
    expect(hasProblems(report)).toBe(false);
    expect(formatReport(report)).toContain("[여분]");
  });

  it("여분의 이름과 내용이 다르면 망가진 파일이라 문제다", () => {
    const broken = { ...onDisk(`originals/${sha("원래")}.jpg`, "망가짐") };
    const report = compareBackup([], [broken]);
    expect(report.extras).toEqual([{ file: broken, name_matches: false }]);
    expect(hasProblems(report)).toBe(true);
    expect(formatReport(report)).toContain("이름의 해시와 내용이 달라요");
  });

  it("빈 백업 폴더면 서버의 파일이 전부 빠진 것이다", () => {
    const photos = [photo("p1", "a", "a-live"), photo("p2", "b")];
    const report = compareBackup(expectedFiles(photos), []);
    expect(report.missing.map((file) => file.key)).toEqual(expectedFiles(photos).map((file) => file.key).sort());
    expect(report.ok).toBe(0);
    expect(hasProblems(report)).toBe(true);
  });

  it("같은 영상을 두 장이 가리키면 파일 하나로 센다", () => {
    const files = expectedFiles([photo("p1", "a", "같은 영상"), photo("p2", "b", "같은 영상")]);
    expect(files).toHaveLength(3);
    expect(files.find((file) => file.key.startsWith("live/"))?.photo_ids).toEqual(["p1", "p2"]);
  });

  it("키에서 해시를 읽는다", () => {
    expect(hashFromKey(`originals/${sha("a")}.HEIC`)).toBe(sha("a"));
    expect(hashFromKey(`live/${sha("a")}.mov`)).toBe(sha("a"));
    expect(hashFromKey("thumbs/sm/abc.jpg")).toBeNull();
    expect(hashFromKey(`originals/${sha("a")}.jpg.partial`)).toBe(sha("a"));
  });

  it("보는 폴더가 backup.sh에서 --immutable로 받는 폴더와 같다", () => {
    const line = /^content_hash_prefixes=\(([^)]*)\)$/m.exec(readFileSync(BACKUP_SCRIPT, "utf8"))?.[1];
    expect(line?.split(/\s+/)).toEqual([...CHECKED_PREFIXES]);
  });
});

describe("스크립트", () => {
  let root: string;
  let dest: string;
  let server: Server;
  let url: string;
  let requests: { method: string; url: string; headers: IncomingHttpHeaders }[];
  /** 목록마다 돌려줄 장들. 한 장에 하나씩 나눠 주고, `revision`은 장마다 이 배열에서 꺼낸다. */
  let lists: Record<string, ServerPhoto[]>;
  let revisions: string[];

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), "verify-backup-"));
    dest = join(root, "disk");
    mkdirSync(dest);
    requests = [];
    lists = { "/photos": [], "/photos/trash": [] };
    revisions = [];
    server = createServer((req, res) => {
      requests.push({ method: req.method!, url: req.url!, headers: req.headers });
      const target = new URL(req.url!, "http://x");
      const items = lists[target.pathname];
      if (target.pathname.startsWith("/changed/")) return res.writeHead(409).end(JSON.stringify({ error: "list_changed" }));
      if (target.pathname === "/html/photos") return res.writeHead(200, { "content-type": "text/html" }).end("<!doctype html>");
      if (!items) return res.writeHead(404).end();
      const index = Number(target.searchParams.get("cursor") ?? 0);
      const page = {
        items: items.slice(index, index + 1),
        next_cursor: index + 1 < items.length ? String(index + 1) : null,
        revision: revisions.shift() ?? "1.0.0.0.0",
      };
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify(page));
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });

  afterEach(async () => {
    await new Promise((resolve) => server.close(resolve));
    rmSync(root, { recursive: true, force: true });
  });

  const put = (key: string, content: string) => {
    const path = join(dest, key);
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, content);
  };

  /** 서버가 같은 프로세스에 있어서 spawnSync로는 답하지 못한다. */
  const run = (env: Record<string, string>, args: string[] = []) =>
    new Promise<{ status: number | null; stdout: string; stderr: string }>((resolve) => {
      const child = spawn(process.execPath, [SCRIPT, ...args], {
        env: { PATH: process.env.PATH, CHAENPICS_BACKUP_DEST: dest, CHAENPICS_API_URL: url, ...env },
      });
      let stdout = "";
      let stderr = "";
      child.stdout.on("data", (chunk) => (stdout += chunk));
      child.stderr.on("data", (chunk) => (stderr += chunk));
      child.on("close", (status) => resolve({ status, stdout, stderr }));
    });

  /** 스크립트가 끝난 뒤 백업 폴더의 파일과 내용. 읽기만 했는지 본다. */
  const snapshot = () =>
    Object.fromEntries(
      readdirSync(dest, { recursive: true, withFileTypes: true })
        .filter((entry) => entry.isFile())
        .map((entry) => join(entry.parentPath, entry.name))
        .map((path) => [path, readFileSync(path, "utf8")]),
    );

  it("두 목록을 끝까지 읽고, 휴지통 사진도 백업에 있어야 한다", async () => {
    const kept = photo("p1", "a", "a-live");
    const other = photo("p2", "b");
    const trashed = photo("p3", "c");
    lists = { "/photos": [kept, other], "/photos/trash": [trashed] };
    put(kept.r2_key, "a");
    put(kept.live_video_key!, "a-live");
    put(other.r2_key, "b");
    put(trashed.r2_key, "c");
    put("thumbs/sm/whatever.jpg", "썸네일은 보지 않는다");
    put("originals/.DS_Store", "맥이 만든 파일");

    const result = await run({});
    expect(result.stdout).toContain("서버 목록의 파일 4개 중 4개가 백업과 같아요.");
    expect(result.stdout).toContain("숨김 파일과 링크 1개");
    // 판정은 맨 끝 줄이다(docs/BACKUP.md "결과 읽는 법")
    expect(result.stdout.trim().split("\n").at(-1)).toBe("백업이 서버 목록과 맞아요.");
    expect(result.status).toBe(0);
    expect(requests.map(({ method, url }) => `${method} ${url}`)).toEqual([
      "GET /photos",
      "GET /photos?cursor=1",
      "GET /photos/trash",
    ]);
  });

  it("빠진 것과 다른 것이 있으면 1로 끝나고, 디스크의 파일은 그대로다", async () => {
    const a = photo("p1", "a");
    const b = photo("p2", "b");
    lists["/photos"] = [a, b];
    put(b.r2_key, "x");
    const before = snapshot();

    const result = await run({});
    expect(result.status).toBe(1);
    expect(result.stdout).toContain(`${a.r2_key}  사진 p1`);
    expect(result.stdout).toContain("[다른 것]");
    expect(snapshot()).toEqual(before);
  });

  it("빈 백업 폴더면 폴더가 없다고 알리고 1로 끝난다", async () => {
    lists["/photos"] = [photo("p1", "a")];
    const result = await run({});
    expect(result.status).toBe(1);
    expect(result.stdout).toContain("빠진 것 1개");
    expect(result.stdout).toContain("originals/ 폴더가 없어요");
  });

  it("읽는 사이에 서버가 바뀌면 결과를 내지 않는다", async () => {
    lists["/photos"] = [photo("p1", "a")];
    put(photo("p1", "a").r2_key, "a");
    revisions = ["1.0.0.0.0", "2.0.0.0.0"];
    const result = await run({});
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("목록을 읽는 사이에 서버의 사진이 바뀌었어요");
    expect(result.stdout).toBe("");
  });

  it("서버 목록이 0장이면 디스크에 파일이 있어도 결과를 내지 않고 1로 끝난다", async () => {
    // 빈 로컬 서버나 다른 환경을 가리키면 디스크의 파일이 모두 이름이 맞는 여분이 되어 "맞아요"로 끝나던 자리
    const a = photo("p1", "a");
    put(a.r2_key, "a");
    const result = await run({});
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("서버의 사진 목록이 비어 있어서 견주지 않았어요");
    expect(result.stdout).toBe("");
  });

  it("서버가 읽는 중에 목록이 바뀌었다(409)고 하면 다시 하라고 알린다", async () => {
    const result = await run({ CHAENPICS_API_URL: `${url}/changed` });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("409");
    expect(result.stderr).toContain("앱과 웹을 잠시 쓰지 않고 다시 실행해 주세요");
  });

  it("목록 대신 HTML이 오면 스택 없이 /api를 붙이라고 알린다", async () => {
    const result = await run({ CHAENPICS_API_URL: `${url}/html`, CHAENPICS_WEB_SESSION: "test-session" });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("/api를 붙여 주세요");
    expect(result.stderr).not.toMatch(/\bat \S+:\d+/);
    expect(result.stderr).not.toContain("test-session");
  });

  it("백업 폴더를 읽을 권한이 없으면 스택 없이 알리고 1로 끝난다", async () => {
    lists["/photos"] = [photo("p1", "a")];
    put(photo("p1", "a").r2_key, "a");
    chmodSync(join(dest, "originals"), 0o000);
    try {
      const result = await run({});
      expect(result.status).toBe(1);
      expect(result.stderr).toContain("백업 폴더를 읽지 못했어요(EACCES");
      expect(result.stderr).not.toMatch(/\bat \S+:\d+/);
    } finally {
      chmodSync(join(dest, "originals"), 0o755);
    }
  });

  it("웹 세션 쿠키를 GET에만 붙인다", async () => {
    await run({ CHAENPICS_WEB_SESSION: "test-session" });
    expect(requests.length).toBeGreaterThan(0);
    for (const request of requests) {
      expect(request.method).toBe("GET");
      expect(request.headers.cookie).toBe("__Host-session=test-session");
      expect(request.headers.authorization).toBeUndefined();
    }
  });

  it("세션 쿠키를 평문 http의 다른 곳으로 보내지 않는다", async () => {
    const result = await run({ CHAENPICS_API_URL: "http://example.invalid", CHAENPICS_WEB_SESSION: "test-session" });
    expect(result.status).toBe(2);
    expect(result.stderr).toContain("https 주소로만");
  });

  it("백업 폴더가 없으면(디스크가 빠짐) 서버에 묻지 않고 1로 끝난다", async () => {
    const result = await run({ CHAENPICS_BACKUP_DEST: join(root, "unplugged") });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("백업 폴더가 없어요");
    expect(requests).toEqual([]);
  });

  it("서버가 목록을 주지 않으면 상태 코드를 보여주고 1로 끝난다", async () => {
    const result = await run({ CHAENPICS_API_URL: `${url}/nowhere` });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("404");
  });

  it("환경 변수가 비었거나 인자가 있으면 2로 끝난다", async () => {
    expect((await run({ CHAENPICS_API_URL: "" })).status).toBe(2);
    expect((await run({}, ["--fix"])).status).toBe(2);
  });

  it("쓰는 코드가 없다: 파일을 쓰거나 지우는 함수와 GET 밖의 요청을 부르지 않는다", () => {
    for (const file of [SCRIPT, join(import.meta.dirname, "../../scripts/backup-compare.ts")]) {
      const source = readFileSync(file, "utf8");
      expect(source).not.toMatch(/\b(writeFile|appendFile|createWriteStream|unlink|rmdir|rm|mkdir|rename|copyFile|truncate|chmod|utimes|symlink)\b/);
      expect(source).not.toMatch(/method:\s*"(?!GET")/);
    }
  });
});
