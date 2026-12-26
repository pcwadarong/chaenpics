import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { check, cloudflareQuery, type D1Query, dump, dumpFileName, isReadOnlySql, PAGE_SIZE, writeDump } from "../backup/exportD1.ts";

const MIGRATIONS = join(import.meta.dirname, "../migrations");

/** 마이그레이션을 모두 넣은 빈 DB. 배포한 D1과 같은 표를 갖는다. wrangler가 만드는 d1_migrations도 흉내 낸다. */
function migratedDb() {
  const db = new DatabaseSync(":memory:");
  db.exec("PRAGMA foreign_keys = ON");
  db.exec("CREATE TABLE d1_migrations (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE, applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL)");
  for (const file of readdirSync(MIGRATIONS).filter((name) => name.endsWith(".sql")).sort()) {
    db.exec(readFileSync(join(MIGRATIONS, file), "utf8"));
    db.prepare("INSERT INTO d1_migrations (name) VALUES (?)").run(file);
  }
  return db;
}

/** D1의 /raw처럼 열 이름과 줄(배열)을 돌려주는 가짜. 받은 문장을 모두 남긴다. */
function fakeD1(db: DatabaseSync) {
  const sent: string[] = [];
  const query: D1Query = async (sql) => {
    sent.push(sql);
    const statement = db.prepare(sql);
    statement.setReturnArrays(true);
    const columns = statement.columns().map((column) => column.name);
    return { columns, rows: statement.all() as unknown as unknown[][] };
  };
  return { query, sent };
}

/** 모든 표의 모든 값을 SQL 글자로. 두 DB가 같은지 견준다. */
function snapshot(db: DatabaseSync) {
  const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite%' ORDER BY name").all() as { name: string }[];
  return Object.fromEntries(
    tables.map(({ name }) => {
      const columns = (db.prepare(`PRAGMA table_info("${name}")`).all() as { name: string }[]).map((column) => `quote("${column.name}")`);
      return [name, db.prepare(`SELECT ${columns.join(", ")} FROM "${name}" ORDER BY rowid`).all()];
    }),
  );
}

const schemaOf = (db: DatabaseSync) =>
  db.prepare("SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite%' ORDER BY type, name").all();

let db: DatabaseSync;

beforeEach(() => {
  db = migratedDb();
  seedTrickyRows(db);
});

describe("D1 내보내기", () => {
  it("빈 DB에 넣으면 표, 색인, 트리거와 모든 값이 그대로 되살아나야 한다", async () => {
    const { query } = fakeD1(db);
    let text = "";
    const counts = await dump(query, (chunk) => (text += chunk), { now: new Date("2026-12-26T03:15:00Z") });

    const restored = new DatabaseSync(":memory:");
    restored.exec("PRAGMA foreign_keys = ON");
    restored.exec(text);

    expect(snapshot(restored)).toEqual(snapshot(db));
    expect(schemaOf(restored)).toEqual(schemaOf(db));
    expect(counts.faces).toBe(1);
    expect(restored.prepare("PRAGMA foreign_key_check").all()).toEqual([]);
  });

  it("여러 쪽에 걸친 표도 빠지거나 겹치는 줄 없이 읽어야 한다", async () => {
    const insert = db.prepare("INSERT INTO tags (id, kind, name, status) VALUES (?, 'topic', ?, 'fixed')");
    const total = PAGE_SIZE * 2 + 7;
    for (let i = 0; i < total; i += 1) insert.run(`tag-${i}`, `태그 ${i}`);
    const { query, sent } = fakeD1(db);
    let text = "";
    await dump(query, (chunk) => (text += chunk));

    const inserted = text.split("\n").filter((line) => line.startsWith('INSERT INTO "tags"') && line.includes("'태그 "));
    expect(inserted).toHaveLength(total);
    expect(new Set(inserted).size).toBe(total);
    expect(sent.filter((sql) => sql.includes('FROM "tags"') && sql.includes("LIMIT"))).toHaveLength(3);
  });

  it("보내는 문장은 읽기(SELECT, PRAGMA table_info)뿐이어야 한다", async () => {
    const { query, sent } = fakeD1(db);
    await dump(query, () => {});
    await check(query);

    expect(sent.length).toBeGreaterThan(0);
    for (const sql of sent) expect(sql).toMatch(/^(SELECT |PRAGMA table_info\()/);
    expect(sent.join("\n")).not.toMatch(/\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|REPLACE)\b/i);
  });

  it("D1 내부 표(_cf_KV)와 SQLite 표는 읽지 않아야 한다", async () => {
    db.exec("CREATE TABLE _cf_KV (key TEXT PRIMARY KEY, value BLOB)");
    const { query, sent } = fakeD1(db);
    let text = "";
    await dump(query, (chunk) => (text += chunk));

    expect(sent.join("\n")).not.toContain("_cf_KV");
    expect(text).not.toContain("_cf_KV");
    expect(text).not.toContain("sqlite_sequence");
  });

  it("읽는 사이에 줄 수가 바뀌면, 실패로 끝나야 한다", async () => {
    const { query } = fakeD1(db);
    const racing: D1Query = async (sql) => {
      if (sql.startsWith('SELECT count(*) FROM "tags"')) db.prepare("INSERT INTO tags (id, kind, name, status) VALUES ('late', 'topic', '늦게', 'fixed')").run();
      return query(sql);
    };

    await expect(dump(racing, () => {})).rejects.toThrow("tags을 읽는 사이에 줄 수가 바뀌었어요");
  });

  it("dry-run의 확인은 표마다 줄 수를 세고, 한 줄씩만 읽어야 한다", async () => {
    const { query, sent } = fakeD1(db);
    const counts = await check(query);

    expect(counts.faces).toBe(1);
    expect(counts.d1_migrations).toBe(readdirSync(MIGRATIONS).filter((name) => name.endsWith(".sql")).length);
    for (const sql of sent.filter((line) => line.includes("LIMIT"))) expect(sql).toMatch(/LIMIT 1$/);
  });
});

describe("D1 내보내기가 빈 백업을 성공으로 남기지 않게", () => {
  it("표가 하나도 없는 DB면, 실패로 끝나야 한다", async () => {
    const { query } = fakeD1(new DatabaseSync(":memory:"));

    await expect(dump(query, () => {})).rejects.toThrow("Chaenpics의 D1이 아니거나 비어 있어요(없는 표: folders, photos, tags)");
    await expect(check(query)).rejects.toThrow("Chaenpics의 D1이 아니거나 비어 있어요");
  });

  it("다른 앱의 DB처럼 핵심 표(photos)가 없으면, 실패로 끝나야 한다", async () => {
    const other = new DatabaseSync(":memory:");
    other.exec("CREATE TABLE folders (id TEXT); CREATE TABLE tags (id TEXT)");

    await expect(dump(fakeD1(other).query, () => {})).rejects.toThrow("없는 표: photos");
  });

  it("마이그레이션만 있고 사진이 한 장도 없으면, 실패로 끝나야 한다", async () => {
    const { query } = fakeD1(migratedDb());

    await expect(dump(query, () => {})).rejects.toThrow("이 D1에는 사진이 한 장도 없어요");
    await expect(check(query)).rejects.toThrow("이 D1에는 사진이 한 장도 없어요");
  });

  it("머리말에 읽은 DB의 id와 사진 장 수를 남겨야 한다. 토큰이 계정의 모든 D1을 읽을 수 있어서다", async () => {
    let text = "";
    await dump(fakeD1(db).query, (chunk) => (text += chunk), { databaseId: "fake-database-id" });

    expect(text.split("\n")[1]).toBe("-- database_id: fake-database-id, 사진 1장");
  });

  it("rowid가 2^53을 넘어도 쪽을 나눠 빠지거나 겹치는 줄 없이 읽어야 한다", async () => {
    const insert = db.prepare("INSERT INTO tags (rowid, id, kind, name, status) VALUES (?, ?, 'topic', ?, 'fixed')");
    insert.setReadBigInts(true); // 돌려받는 마지막 rowid가 2^53을 넘는다
    const start = 2n ** 53n + 1n;
    for (let i = 0n; i < BigInt(PAGE_SIZE) + 3n; i += 1n) insert.run(start + i * 2n, `big-${i}`, `큰 ${i}`);
    let text = "";
    await dump(fakeD1(db).query, (chunk) => (text += chunk));

    const big = text.split("\n").filter((line) => line.includes("'big-"));
    expect(big).toHaveLength(PAGE_SIZE + 3);
    expect(new Set(big).size).toBe(PAGE_SIZE + 3);
  });

  it("읽기 문장이라도 ';'로 다른 문장을 이으면 보내지 않아야 한다", () => {
    expect(isReadOnlySql("SELECT count(*) FROM \"photos\"")).toBe(true);
    expect(isReadOnlySql("PRAGMA table_info(\"photos\")")).toBe(true);
    expect(isReadOnlySql("SELECT 1; DROP TABLE photos")).toBe(false);
    expect(isReadOnlySql("SELECT 1;")).toBe(false);
    expect(isReadOnlySql("PRAGMA foreign_keys = OFF")).toBe(false);
  });
});

describe("D1 백업 파일", () => {
  let dir: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "export-d1-"));
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("이름은 맥의 시간대와 상관없이 UTC 시각이어야 한다", () => {
    expect(dumpFileName(new Date("2026-12-26T00:30:05+09:00"))).toBe("chaenpics-d1-2026-12-25T153005Z.sql");
  });

  it("다 쓴 파일만 최종 이름으로 남기고, 쓰던 파일(.partial)은 남기지 않아야 한다", async () => {
    const now = new Date("2026-12-26T03:15:00Z");
    const { path } = await writeDump(fakeD1(db).query, join(dir, "d1"), { now });

    expect(path).toBe(join(dir, "d1", "chaenpics-d1-2026-12-26T031500Z.sql"));
    expect(readdirSync(join(dir, "d1"))).toEqual(["chaenpics-d1-2026-12-26T031500Z.sql"]);
    expect(readFileSync(path, "utf8")).toContain('INSERT INTO "d1_migrations"');
  });

  it("같은 이름의 백업 파일이 있으면 덮어쓰지 않고 실패해야 한다", async () => {
    const now = new Date("2026-12-26T03:15:00Z");
    writeFileSync(join(dir, dumpFileName(now)), "이전 백업");

    await expect(writeDump(fakeD1(db).query, dir, { now })).rejects.toThrow("같은 이름의 백업 파일이 이미 있어서 덮어쓰지 않았어요");
    expect(readFileSync(join(dir, dumpFileName(now)), "utf8")).toBe("이전 백업");
    expect(readdirSync(dir)).toEqual([dumpFileName(now)]);
  });

  it("읽다가 실패하면 쓰던 파일을 치우고 최종 이름도 만들지 않아야 한다", async () => {
    const failing: D1Query = async (sql) => {
      if (sql.includes('FROM "photos"')) throw new Error("D1이 읽기를 거절했어요(HTTP 403: 10000 Authentication error)");
      return fakeD1(db).query(sql);
    };

    await expect(writeDump(failing, dir)).rejects.toThrow("HTTP 403");
    expect(readdirSync(dir)).toEqual([]);
    expect(existsSync(join(dir, "d1"))).toBe(false);
  });

  it("링크를 만들 수 없는 디스크(exFAT)면 이유를 알리고 쓰던 파일을 치워야 한다", async () => {
    const link = () => {
      throw Object.assign(new Error("operation not supported"), { code: "ENOTSUP" });
    };

    await expect(writeDump(fakeD1(db).query, dir, { link })).rejects.toThrow(/exFAT이나 FAT으로 포맷한 디스크는 링크를 만들 수 없어요.*윈도우는 NTFS/);
    expect(readdirSync(dir)).toEqual([]);
  });
});

describe("Cloudflare D1 /raw 호출", () => {
  const ids = { token: "fake-d1-token", accountId: "acc", databaseId: "db" };
  const ok = (rows: unknown[][]) =>
    new Response(JSON.stringify({ success: true, errors: [], result: [{ success: true, results: { columns: ["a"], rows } }] }), { status: 200 });

  it("토큰은 Authorization 헤더로, 문장은 본문의 sql로 보내야 한다", async () => {
    const calls: { url: string; init: { method: string; headers: Record<string, string>; body: string } }[] = [];
    const query = cloudflareQuery(ids, async (url, init) => {
      calls.push({ url, init });
      return ok([["1"]]);
    });

    expect(await query("SELECT 1")).toEqual({ columns: ["a"], rows: [["1"]] });
    expect(calls).toEqual([
      {
        url: "https://api.cloudflare.com/client/v4/accounts/acc/d1/database/db/raw",
        init: { method: "POST", headers: { authorization: "Bearer fake-d1-token", "content-type": "application/json" }, body: '{"sql":"SELECT 1"}' },
      },
    ]);
  });

  it("429와 5xx는 쉬었다가 다시 보내고, 네 번째도 실패하면 오류로 끝나야 한다", async () => {
    const waits: number[] = [];
    let attempts = 0;
    const flaky = cloudflareQuery(
      ids,
      async () => (++attempts < 3 ? new Response("", { status: attempts === 1 ? 429 : 503, headers: { "retry-after": "5" } }) : ok([])),
      async (ms) => void waits.push(ms),
    );
    expect(await flaky("SELECT 1")).toEqual({ columns: ["a"], rows: [] });
    expect(waits).toEqual([5000, 5000]);

    const down = cloudflareQuery(ids, async () => new Response("", { status: 503 }), async () => {});
    await expect(down("SELECT 1")).rejects.toThrow("HTTP 503");
  });

  it("권한 오류는 이유를 싣되 토큰은 싣지 않아야 한다", async () => {
    const query = cloudflareQuery(ids, async () =>
      new Response(JSON.stringify({ success: false, errors: [{ code: 10000, message: "Authentication error" }], result: null }), { status: 403 }),
    );

    const error = await query("SELECT 1").catch((caught: Error) => caught);
    expect(String(error)).toContain("HTTP 403: 10000 Authentication error");
    expect(String(error)).not.toContain(ids.token);
  });

  it("성공이라면서 results가 비었거나 배열이 아니면, 빈 결과로 넘기지 않고 오류로 끝나야 한다", async () => {
    const answer = (results: unknown) => async () =>
      new Response(JSON.stringify({ success: true, errors: [], result: [{ success: true, results }] }), { status: 200 });

    await expect(cloudflareQuery(ids, answer({}))("SELECT 1")).rejects.toThrow("D1의 응답 모양이 달라요");
    await expect(cloudflareQuery(ids, answer({ columns: ["a"], rows: "x" }))("SELECT 1")).rejects.toThrow("D1의 응답 모양이 달라요");
    await expect(cloudflareQuery(ids, answer({ columns: ["a"], rows: [{ a: 1 }] }))("SELECT 1")).rejects.toThrow("D1의 응답 모양이 달라요");
    await expect(cloudflareQuery(ids, answer({ columns: [], rows: [] }))("SELECT 1")).resolves.toEqual({ columns: [], rows: [] });
  });
});

/** 값이 바뀌기 쉬운 것을 골라 넣는다. 따옴표와 줄바꿈이 든 글, NULL, 실수, BLOB(얼굴 벡터), 2^53을 넘는 정수. */
function seedTrickyRows(db: DatabaseSync) {
  const inbox = (db.prepare("SELECT id FROM folders LIMIT 1").get() as { id: string }).id;
  db.prepare("INSERT INTO folders (id, name, parent_id, sort_order, offline_pinned, updated_at) VALUES (?, ?, ?, 1, 0, ?)").run(
    "folder-trip",
    "여행 / 2026.10 '제주'\n둘째 줄 \"따옴표\"",
    inbox,
    "2026-10-02T14:30:00Z",
  );
  db.prepare(
    `INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind, favorite,
       taken_at_original, tz_offset, source, file_name, imported_at, lat, lng, blur_score, place_name)
     VALUES ('photo-1', 'folder-trip', 'aa', 'originals/aa.jpg', 'thumbs/aa_sm.jpg', 'thumbs/aa_lg.jpg', 'image/jpeg',
       9007199254740993, 4032, 3024, 'photo', 1, '2026-10-02T14:30:00Z', -540, 'camera', 'IMG_0001.JPG', '2026-10-03T00:00:00Z',
       33.45678901234567, 126.0000000000001, 0.30000000000000004, NULL)`,
  ).run();
  db.prepare("INSERT INTO tags (id, kind, name, status) VALUES ('tag-dog', 'pet', '강아지', 'fixed')").run();
  const embedding = new Uint8Array(new Float32Array([0, -1.5, 3.4028234663852886e38, Number.MIN_VALUE]).buffer);
  db.prepare("INSERT INTO faces (id, photo_id, tag_id, bbox, embedding) VALUES ('face-1', 'photo-1', 'tag-dog', '[0.1,0.2,0.3,0.4]', ?)").run(embedding);
  // 한 번만 넣을 수 있는 표. 되살릴 때 줄을 넣은 뒤에 트리거를 만들어야 들어간다.
  db.prepare("INSERT INTO environment (id, name) VALUES (1, 'staging')").run();
}
