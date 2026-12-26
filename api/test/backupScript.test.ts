import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

const SCRIPT = join(import.meta.dirname, "../../scripts/backup.sh");
const STORAGE = join(import.meta.dirname, "../src/storage.ts");
const EXPORTER = join(import.meta.dirname, "../backup/exportD1.ts");
const D1_TOKEN = "fake-d1-token-for-test";

/** 사진보다 먼저 D1을 남긴다. 날짜가 붙은 파일 이름은 exportD1.ts가 정한다. */
const exportD1 = (dest: string) => `node ${EXPORTER} --out-dir ${dest}/d1`;

/** 받는 순서대로의 rclone 호출. 키가 내용 해시인 원본과 영상만 --immutable이고, 썸네일은 덮어쓴다. */
const copies = (dest: string, extra: string[] = []) => [
  ["rclone copy --immutable", ...extra, `r2:test-bucket/originals ${dest}/originals`].join(" "),
  ["rclone copy --immutable", ...extra, `r2:test-bucket/live ${dest}/live`].join(" "),
  ["rclone copy", ...extra, `r2:test-bucket/thumbs ${dest}/thumbs`].join(" "),
];

/**
 * 가짜 rclone과 curl. 받은 인자를 한 줄씩 남기고 `FAKE_<이름>_EXIT`로 끝난다.
 * 실제 rclone은 설치하지 않고 R2에도 닿지 않는다. 스크립트가 무엇을 어떤 순서로 부르는지만 본다.
 */
function fakeCommand(bin: string, name: string, log: string) {
  const path = join(bin, name);
  const exitVar = `FAKE_${name.toUpperCase()}_EXIT`;
  // 표준 입력도 남긴다. 백업 토큰은 인자가 아니라 표준 입력으로 가야 한다.
  writeFileSync(path, `#!/bin/sh\necho "${name} $*" >> "${log}"\ncat >> "${log}.stdin" 2>/dev/null\nexit "\${${exitVar}:-0}"\n`);
  chmodSync(path, 0o755);
}

let root: string;
let dest: string;
let log: string;

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "backup-script-"));
  dest = join(root, "disk");
  log = join(root, "calls.log");
  const bin = join(root, "bin");
  spawnSync("mkdir", ["-p", dest, bin]);
  fakeCommand(bin, "rclone", log);
  fakeCommand(bin, "curl", log);
  fakeCommand(bin, "node", log);
});
afterEach(() => rmSync(root, { recursive: true, force: true }));

function backup(args: string[] = [], env: Record<string, string> = {}) {
  const result = spawnSync("bash", [SCRIPT, ...args], {
    encoding: "utf8",
    env: {
      PATH: `${join(root, "bin")}:/usr/bin:/bin`,
      CHAENPICS_BACKUP_SOURCE: "r2:test-bucket",
      CHAENPICS_BACKUP_DEST: dest,
      CHAENPICS_API_URL: "http://localhost:8787/",
      CHAENPICS_D1_TOKEN: D1_TOKEN,
      CHAENPICS_D1_ACCOUNT_ID: "fake-account",
      CHAENPICS_D1_DATABASE_ID: "fake-database",
      ...env,
    },
  });
  const calls = existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : [];
  const stdin = existsSync(`${log}.stdin`) ? readFileSync(`${log}.stdin`, "utf8") : "";
  return { status: result.status, stderr: result.stderr, calls, stdin };
}

const RECORD = 'curl --fail-with-body --silent --show-error --max-time 30 -X POST -H content-type: application/json -H @- --data {} http://localhost:8787/backups';

describe("백업 스크립트", () => {
  it("D1을 남기고 복사가 성공하면, 그다음에 서버에 기록해야 한다", () => {
    const { status, calls } = backup();

    expect(status).toBe(0);
    expect(calls).toEqual([exportD1(dest), ...copies(dest), RECORD]);
  });

  it("복사가 실패하면, 서버에 기록하지 않고 실패로 끝나야 한다", () => {
    const { status, calls, stderr } = backup([], { FAKE_RCLONE_EXIT: "3" });

    expect(status).toBe(1);
    expect(calls).toEqual([exportD1(dest), copies(dest)[0]]);
    expect(stderr).toContain("복사가 끝나지 않아서 서버에 기록하지 않았어요");
  });

  it("D1을 남기지 못하면, 사진은 복사하되 서버에 기록하지 않고 실패로 끝나야 한다", () => {
    const { status, calls, stderr } = backup([], { FAKE_NODE_EXIT: "1" });

    expect(status).toBe(1);
    expect(calls).toEqual([exportD1(dest), ...copies(dest)]);
    expect(stderr).toContain("D1(사진 정보)을 남기지 못해서 서버에 기록하지 않았어요");
    expect(stderr).toContain("사진 복사는 끝났어요");
  });

  it("D1 토큰은 인자로 넘기지 않아야 한다. 인자는 ps로 다른 프로세스가 볼 수 있다", () => {
    const { calls } = backup();

    expect(calls.join("\n")).not.toContain(D1_TOKEN);
  });

  it("백업 토큰이 있으면 인자가 아니라 표준 입력의 헤더로 넘겨야 한다", () => {
    const token = "fake-backup-token-for-test";
    const { status, calls, stdin } = backup([], { CHAENPICS_BACKUP_TOKEN: token });

    expect(status).toBe(0);
    expect(calls.at(-1)).toBe(RECORD);
    expect(calls.join("\n")).not.toContain(token);
    expect(stdin).toBe(`Authorization: Bearer ${token}\n`);
  });

  it("백업 토큰이 없으면(로컬 서버) 헤더를 넘기지 않아야 한다", () => {
    expect(backup().stdin).toBe("");
  });

  it("기록이 실패하면, 실패로 끝나 다시 실행하라고 알려야 한다", () => {
    const { status, calls, stderr } = backup([], { FAKE_CURL_EXIT: "22" });

    expect(status).toBe(1);
    expect(calls).toHaveLength(5);
    expect(stderr).toContain("서버에 기록하지 못했어요");
  });

  it("--dry-run이면, D1과 rclone에도 dry-run으로 넘기고 기록하지 않아야 한다. 서버 주소는 없어도 된다", () => {
    const { status, calls } = backup(["--dry-run"], { CHAENPICS_API_URL: "" });

    expect(status).toBe(0);
    expect(calls).toEqual([`node ${EXPORTER} --dry-run`, ...copies(dest, ["--dry-run"])]);
  });

  it("--dry-run에서 D1을 읽지 못하면, 실패로 끝나야 한다", () => {
    expect(backup(["--dry-run"], { FAKE_NODE_EXIT: "1" }).status).toBe(1);
  });

  it("복사해 둘 폴더가 없으면(디스크가 빠짐), 복사도 기록도 하지 않아야 한다", () => {
    const { status, calls, stderr } = backup([], { CHAENPICS_BACKUP_DEST: join(root, "unplugged") });

    expect(status).toBe(1);
    expect(calls).toEqual([]);
    expect(stderr).toContain("복사해 둘 폴더가 없어요");
  });

  it("환경 변수가 비었거나 모르는 인자를 받으면, 아무것도 부르지 않아야 한다", () => {
    expect(backup([], { CHAENPICS_BACKUP_SOURCE: "" })).toMatchObject({ status: 2, calls: [] });
    expect(backup([], { CHAENPICS_API_URL: "" })).toMatchObject({ status: 2, calls: [] });
    expect(backup(["--dry-run"], { CHAENPICS_D1_TOKEN: "" })).toMatchObject({ status: 2, calls: [] });
    expect(backup([], { CHAENPICS_D1_DATABASE_ID: "" })).toMatchObject({ status: 2, calls: [] });
    expect(backup(["--sync"])).toMatchObject({ status: 2, calls: [] });
  });

  it("rclone은 copy로만 불러야 한다. sync, move 같은 명령은 R2나 디스크의 파일을 없앤다", () => {
    const code = readFileSync(SCRIPT, "utf8")
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("#"))
      .join("\n");
    const subcommands = [...code.matchAll(/\brclone\s+([a-z]+)/g)].map((match) => match[1]);

    expect(subcommands).toEqual(["copy"]);
  });

  it("썸네일은 --immutable 없이 받아야 한다. 키가 원본의 해시라 같은 원본을 다시 올리면 내용이 바뀐다", () => {
    const thumbs = backup().calls.filter((call) => call.includes("/thumbs"));

    expect(thumbs).toEqual([`rclone copy r2:test-bucket/thumbs ${dest}/thumbs`]);
    expect(thumbs[0]).not.toContain("--immutable");
  });

  it("스크립트가 받는 폴더는 storage.ts가 키를 만드는 맨 위 폴더와 같아야 한다", () => {
    // 키는 `originals/${sha256}.jpg`처럼 내용 해시로 만든다. 그 템플릿의 맨 위 폴더만 모은다.
    const script = readFileSync(SCRIPT, "utf8");
    const list = (name: string) => /\(([^)]*)\)/.exec(script.match(new RegExp(`^${name}=\\(.*\\)$`, "m"))![0])![1]!.split(" ");
    const storagePrefixes = new Set([...readFileSync(STORAGE, "utf8").matchAll(/`([a-z_]+)\/[^`]*\$\{sha256\}/g)].map((match) => match[1]));

    expect([...list("content_hash_prefixes"), ...list("replaceable_prefixes")].sort()).toEqual([...storagePrefixes].sort());
    expect(list("replaceable_prefixes")).toEqual(["thumbs"]);
  });

  it("셸 스크립트는 윈도우에서 받아도 줄 끝이 LF여야 한다. CRLF면 bash가 \\r을 명령으로 읽어 멈춘다", () => {
    const repo = join(import.meta.dirname, "../..");
    const scripts = spawnSync("git", ["ls-files", "*.sh"], { cwd: repo, encoding: "utf8" }).stdout.trim().split("\n");
    // core.autocrlf=true(윈도우의 Git 기본값)여도 eol=lf가 이긴다. 맥의 설정과 상관없이 .gitattributes만 본다.
    const attrs = spawnSync("git", ["check-attr", "eol", "--", ...scripts], { cwd: repo, encoding: "utf8" }).stdout.trim().split("\n");

    expect(scripts).toContain("scripts/backup.sh");
    expect(attrs).toEqual(scripts.map((path) => `${path}: eol: lf`));
  });
});
