import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { experimental_readRawConfig } from "wrangler";
import * as purge from "../src/jobs/purgeTrash.ts";

const ROOT = join(import.meta.dirname, "../..");
const PURGE = "api/src/jobs/purgeTrash.ts";

/**
 * 문서와 테스트를 뺀 레포 전체. 새 폴더가 생겨도 저절로 들어온다.
 * iOS와 web은 뺀다. 둘 다 서버가 서명한 주소로만 R2에 닿아서, 지우는 주소를 만들 수 있는 서버를 막으면 된다.
 * web/src는 브라우저에서 도는 코드라 R2 바인딩도, 서명할 비밀 키도 갖지 않는다. 거기 있는 delete는 Map·Set의 항목을 빼는 호출이다.
 * web/ 전체를 빼지 않는 건 나중에 web/functions나 web/ 안의 wrangler 설정이 생겨도 조용히 감시에서 빠지지 않게 하려는 것이다.
 */
const files = execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard"], { cwd: ROOT, encoding: "utf8" })
  .trim()
  .split("\n")
  .filter((file) => !/^(ios|web\/src|docs|api\/test)\/|\.md$|package-lock\.json$|^\.agents\/|^\.claude\/skills/.test(file));

const filesMatching = (pattern: RegExp) =>
  files.filter((file) => pattern.test(readFileSync(`${ROOT}/${file}`, "utf8"))).sort();

/**
 * 호출 모양이 아니라 delete라는 낱말을 찾는다. `bucket["delete"]`, `{ delete: remove }`, `bucket.delete.bind(...)`,
 * 서명된 주소의 `method: "DELETE"`, SQL의 DELETE까지 걸린다. `deleted_at`은 걸리지 않는다.
 */
const DELETE_WORD = /\bdelete\b|delete_?objects?|r2 objects?\b/i;

/** 메모, 링크, 사진에 붙은 태그를 없애는 SQL. 변경 기록에 남아 되돌릴 수 있는 이 파일에서만, 이 글자 그대로만 쓴다. */
const CHANGES = "api/src/changes.ts";
const ATTACHED_DELETE = /"DELETE FROM (memos|links|photo_tags)"/g;

/** 사람과 인물 탭에서 숨긴 기록을 없애는 SQL. 인물 탭의 변경 기록(person_changes)에 남아 되돌릴 수 있다. */
const PEOPLE = "api/src/people.ts";
const PEOPLE_DELETE = /"DELETE FROM (tags|dismissed_suggestions)"/g;

/** 비슷한 사진 묶음과 구성원을 없애는 SQL. 사진은 그대로이고, 사용자가 바꾼 것은 변경 기록(person_changes)에 남아 되돌릴 수 있다. */
const SIMILAR = "api/src/similar.ts";
const SIMILAR_DELETE = /"DELETE FROM (similar_members|similar_groups)"/g;

/** 푸시를 보낼 기기를 없애는 SQL. 사진이 아니라 보낼 곳이라 로그아웃하면 지운다. */
const DEVICES = "api/src/routes/devices.ts";
const DEVICES_DELETE = /"DELETE FROM devices"/g;

/**
 * 컴퓨터의 사진 폴더를 올리는 스크립트에서 R2로 보내는 파일. 서버가 서명한 주소로 새 사진만 보낸다(소유자 허락 2026-12-26).
 * 아래 세 줄을 글자 그대로 붙잡는다. 덮어쓰기 금지(`if-none-match: *`)가 없는 주소는 보내지 않는 확인이 빠지면 실패한다.
 */
const BULK_R2 = "scripts/bulk-upload/src/r2.ts";
const BULK_R2_LINES = {
  method: 'export const UPLOAD_METHOD = "PUT";',
  guard:
    '  if (target.method !== UPLOAD_METHOD || target.headers["if-none-match"] !== "*") throw new R2Error("refused", "덮어쓰기를 막지 않는 올릴 주소라 보내지 않았어요");',
  send:
    '      response = await fetch(target.url, { method: UPLOAD_METHOD, headers: { ...target.headers, "content-length": String(payload.bytes) }, body, duplex: "half", redirect: "error", signal: watch.signal } as RequestInit);',
};

/** staging 버킷의 CORS 규칙과 그 검사. 규칙은 소유자가 직접 걸고, 이 파일들은 R2에 닿지 않는다. */
const CORS_CHECK = "api/staging/cors.ts";
const CORS_RULES = "api/staging/r2-cors.json";

describe("R2의 파일을 지우는 코드", () => {
  it("레포를 훑었을 때, purgeTrash.ts 하나에만 있고 DB의 행을 지우는 SQL은 정해진 네 파일에만 있어야 한다", () => {
    expect(files).toEqual(expect.arrayContaining(["api/src/storage.ts", "api/seed/run.ts", "api/wrangler.jsonc"]));
    expect(filesMatching(DELETE_WORD)).toEqual([DEVICES, CHANGES, PURGE, PEOPLE, SIMILAR].sort());
  });

  it("devices.ts가 지우는 것은 기기의 행뿐이어야 한다", () => {
    const devices = readFileSync(join(ROOT, DEVICES), "utf8");
    expect(devices.match(DEVICES_DELETE)).toHaveLength(1);
    expect(devices.replaceAll(DEVICES_DELETE, "")).not.toMatch(DELETE_WORD);
    expect(devices).not.toMatch(/bucket|storage/i);
  });

  it("changes.ts가 지우는 것은 메모, 링크, 사진에 붙은 태그의 행뿐이어야 한다", () => {
    const changes = readFileSync(join(ROOT, CHANGES), "utf8");
    expect(changes.match(ATTACHED_DELETE)).toHaveLength(3);
    expect(changes.replaceAll(ATTACHED_DELETE, "")).not.toMatch(DELETE_WORD);
    expect(changes).not.toMatch(/bucket|storage/i);
  });

  it("people.ts가 지우는 것은 사람과 숨긴 기록의 행뿐이어야 한다", () => {
    const people = readFileSync(join(ROOT, PEOPLE), "utf8");
    expect(people.match(PEOPLE_DELETE)).toHaveLength(2);
    expect(people.replaceAll(PEOPLE_DELETE, "")).not.toMatch(DELETE_WORD);
    expect(people).not.toMatch(/bucket|storage/i);
  });

  it("similar.ts가 지우는 것은 비슷한 사진 묶음과 구성원의 행뿐이어야 한다", () => {
    const similar = readFileSync(join(ROOT, SIMILAR), "utf8");
    expect(similar.match(SIMILAR_DELETE)).toHaveLength(2);
    expect(similar.replaceAll(SIMILAR_DELETE, "")).not.toMatch(DELETE_WORD);
    expect(similar).not.toMatch(/bucket|storage/i);
  });

  it.each([
    "await bucket.delete(key)",
    'bucket["delete"](key)',
    "const { delete: remove } = env.BUCKET",
    "const remove = bucket.delete.bind(bucket)",
    'client.sign(url, { method: "DELETE" })',
    "new DeleteObjectsCommand({})",
    "wrangler r2 object delete chaenpics/key",
  ])("%s처럼 써도 찾아내야 한다", (code) => {
    expect(code).toMatch(DELETE_WORD);
  });

  it("지울 수 있는 버킷 타입은 purgeTrash.ts와 그 타입을 좁히는 env.ts에만 나와야 한다", () => {
    expect(filesMatching(/\bR2Bucket\b|\bas any\b|@ts-/)).toEqual(["api/src/env.ts", PURGE]);
  });

  it("purgeTrash.ts는 정해진 두 작업만 내보내고, 그 안의 지우기 함수를 다른 파일에 주지 않아야 한다", () => {
    // 늘리기 전에 사람에게 확인받는다(AGENTS.md 0-2).
    expect(Object.keys(purge).sort()).toEqual(["emptyTrash", "purgeTrash"]);
  });

  it("R2에 쓰는 코드는 주소를 만드는 storage.ts, 로컬 시드, 사진 폴더 올리기의 r2.ts뿐이고 모두 덮어쓰기를 막아야 하며, CORS 규칙에는 허용 메서드 한 줄만 있어야 한다", () => {
    expect(filesMatching(/\bput\b|multipart_?upload|(put|copy)_?object/i)).toEqual([
      "api/seed/images.ts",
      "api/src/env.ts",
      "api/src/storage.ts",
      CORS_CHECK,
      CORS_RULES,
      BULK_R2,
    ]);
    // CORS 파일은 R2에 쓰지 않고 브라우저에 허용할 메서드만 적는다. 다른 줄이 걸리면 쓰는 코드가 들어온 것이다.
    const writeLines = /.*(\bput\b|multipart_?upload|(put|copy)_?object).*/gi;
    expect(readFileSync(join(ROOT, CORS_CHECK), "utf8").match(writeLines)).toEqual(['export const ALLOWED_METHODS = ["GET", "PUT"];']);
    expect(readFileSync(join(ROOT, CORS_RULES), "utf8").match(writeLines)).toEqual(['        "methods": ["GET", "PUT"],']);
    const seed = readFileSync(join(ROOT, "api/seed/images.ts"), "utf8");
    expect(seed.match(/\bput\b.*/g)).toEqual([expect.stringContaining('{ onlyIf: { etagDoesNotMatch: "*" } }')]);
    const env = readFileSync(join(ROOT, "api/src/env.ts"), "utf8");
    expect(env.match(/.*(\bput\b|multipart_?upload|(put|copy)_?object).*/gi)).toEqual([
      'export type SeedableBucket = Pick<R2Bucket, "list" | "put">;',
    ]);
    // 쓰기가 되는 타입은 시드에만 준다.
    expect(filesMatching(/SeedableBucket/)).toEqual(["api/seed/images.ts", "api/seed/run.ts", "api/src/env.ts"]);
    const storage = readFileSync(join(ROOT, "api/src/storage.ts"), "utf8");
    expect(storage).not.toMatch(/\bput\b|multipart_?upload|(Put|Copy)Object/);
    expect(storage).toContain('"if-none-match": "*"');
    // 사진 폴더 올리기: 메서드 한 줄만 걸리고, 보내기 전 확인과 보내는 줄은 글자 그대로다. 보내는 곳은 하나다.
    const bulk = readFileSync(join(ROOT, BULK_R2), "utf8");
    expect(bulk.match(/.*(\bput\b|multipart_?upload|(put|copy)_?object).*/gi)).toEqual([BULK_R2_LINES.method]);
    const lines = bulk.split("\n");
    expect(lines.filter((line) => line === BULK_R2_LINES.guard)).toHaveLength(1);
    expect(lines.filter((line) => line === BULK_R2_LINES.send)).toHaveLength(1);
    expect(bulk.match(/\bfetch\(/g)).toHaveLength(1);
    expect(bulk.match(/UPLOAD_METHOD/g)).toHaveLength(3);
    // 확인이 보내는 줄보다 먼저 온다.
    expect(lines.indexOf(BULK_R2_LINES.guard)).toBeLessThan(lines.indexOf(BULK_R2_LINES.send));
  });

  it("버킷 잠금이나 수명 주기를 바꾸는 코드는 어디에도 없어야 한다", () => {
    expect(filesMatching(/r2 buckets?\b|\blocks?\b|lifecycle|retention/i)).toEqual([]);
  });

  it("예약 실행은 staging에만 하루 한 번 있고, prod와 로컬에는 없어야 한다", () => {
    // 예약 실행은 30일 지난 휴지통을 지운다. 설정은 wrangler.jsonc 한 곳에만 둔다. wrangler.toml의 `[triggers]`, `crons = [...]`도 찾는다.
    expect(filesMatching(/"crons"|"triggers"|\[triggers\]|crons\s*=/)).toEqual(["api/wrangler.jsonc"]);
    const config = experimental_readRawConfig({ config: join(ROOT, "api/wrangler.jsonc") }).rawConfig;
    // 맨 위의 triggers는 로컬이 쓰고, env에 적지 않은 환경(나중의 prod)도 물려받는다.
    expect(config.triggers).toBeUndefined();
    const { staging, ...others } = config.env ?? {};
    for (const env of Object.values(others)) expect(env.triggers).toBeUndefined();
    expect(Object.keys(staging?.triggers ?? {})).toEqual(["crons"]);
    // 분과 시만 정한 하루 한 번. 한국 시각(UTC+9)으로 새벽 0시~6시 사이다.
    const crons = staging?.triggers?.crons ?? [];
    expect(crons).toEqual([expect.stringMatching(/^\d{1,2} \d{1,2} \* \* \*$/)]);
    const [minute = NaN, hour = NaN] = (crons[0] ?? "").split(" ").map(Number);
    expect(minute).toBeLessThan(60);
    expect(hour).toBeLessThan(24);
    expect((hour + 9) % 24).toBeLessThan(6);
  });
});
