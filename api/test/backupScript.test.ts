import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

const SCRIPT = join(import.meta.dirname, "../../scripts/backup.sh");

/**
 * 가짜 rclone과 curl. 받은 인자를 한 줄씩 남기고 `FAKE_<이름>_EXIT`로 끝난다.
 * 실제 rclone은 설치하지 않고 R2에도 닿지 않는다. 스크립트가 무엇을 어떤 순서로 부르는지만 본다.
 */
function fakeCommand(bin: string, name: string, log: string) {
  const path = join(bin, name);
  const exitVar = `FAKE_${name.toUpperCase()}_EXIT`;
  writeFileSync(path, `#!/bin/sh\necho "${name} $*" >> "${log}"\nexit "\${${exitVar}:-0}"\n`);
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
      ...env,
    },
  });
  const calls = existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : [];
  return { status: result.status, stderr: result.stderr, calls };
}

const RECORD = 'curl --fail-with-body --silent --show-error --max-time 30 -X POST -H content-type: application/json --data {} http://localhost:8787/backups';

describe("백업 스크립트", () => {
  it("복사가 성공하면, 그다음에 서버에 기록해야 한다", () => {
    const { status, calls } = backup();

    expect(status).toBe(0);
    expect(calls).toEqual([`rclone copy --immutable r2:test-bucket ${dest}`, RECORD]);
  });

  it("복사가 실패하면, 서버에 기록하지 않고 실패로 끝나야 한다", () => {
    const { status, calls, stderr } = backup([], { FAKE_RCLONE_EXIT: "3" });

    expect(status).toBe(1);
    expect(calls).toEqual([`rclone copy --immutable r2:test-bucket ${dest}`]);
    expect(stderr).toContain("서버에 기록하지 않았어요");
  });

  it("기록이 실패하면, 실패로 끝나 다시 실행하라고 알려야 한다", () => {
    const { status, calls, stderr } = backup([], { FAKE_CURL_EXIT: "22" });

    expect(status).toBe(1);
    expect(calls).toHaveLength(2);
    expect(stderr).toContain("서버에 기록하지 못했어요");
  });

  it("--dry-run이면, rclone에도 dry-run으로 넘기고 기록하지 않아야 한다. 서버 주소는 없어도 된다", () => {
    const { status, calls } = backup(["--dry-run"], { CHAENPICS_API_URL: "" });

    expect(status).toBe(0);
    expect(calls).toEqual([`rclone copy --immutable --dry-run r2:test-bucket ${dest}`]);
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
    expect(backup(["--sync"])).toMatchObject({ status: 2, calls: [] });
  });

  it("rclone은 copy로만 불러야 한다. sync, move 같은 명령은 R2나 디스크의 파일을 없앤다", () => {
    const code = readFileSync(SCRIPT, "utf8")
      .split("\n")
      .filter((line) => !line.trimStart().startsWith("#"))
      .join("\n");
    const subcommands = [...code.matchAll(/\brclone\s+([a-z]+)/g)].map((match) => match[1]);

    expect(subcommands).toEqual(["copy", "copy"]);
  });
});
