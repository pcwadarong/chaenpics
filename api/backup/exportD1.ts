import { closeSync, fsyncSync, linkSync, mkdirSync, openSync, rmSync, writeSync } from "node:fs";
import { join } from "node:path";
import { parseArgs } from "node:util";

/**
 * 배포한 D1을 읽어 맥의 외장 디스크에 SQL 파일 하나로 남긴다. scripts/backup.sh가 사진을 복사하기 전에 부른다.
 *
 *   node api/backup/exportD1.ts --out-dir <폴더>   <폴더>/chaenpics-d1-<UTC 시각>.sql을 만든다
 *   node api/backup/exportD1.ts --dry-run          표마다 줄 수만 세고 한 줄씩 읽어 본다. 파일은 만들지 않는다
 *
 * 받는 환경 변수(값은 레포에 적지 않는다. api/README.md "백업"):
 *   CHAENPICS_D1_TOKEN        D1 Read 권한만 있는 Cloudflare API 토큰
 *   CHAENPICS_D1_ACCOUNT_ID   Cloudflare 계정 id
 *   CHAENPICS_D1_DATABASE_ID  내보낼 D1의 database_id
 *
 * `wrangler d1 export`를 쓰지 않는 건 그 API가 D1 Write 권한을 요구해서다. 맥에는 읽기 토큰만 둔다(소유자 결정 2026-12-26).
 * 그래서 /raw로 코드에 고정한 읽기 문장만 보낸다. 받은 인자나 환경 변수로 SQL을 받지 않는다.
 *
 * 표마다 따로 읽어서, 읽는 사이에 앱에서 고치면 표끼리 시점이 다를 수 있다. 백업 중에는 앱에서 고치지 않는다.
 * 다 읽은 뒤 줄 수를 다시 세어 다르면 실패로 끝낸다.
 */

export type D1Query = (sql: string) => Promise<{ columns: string[]; rows: unknown[][] }>;

const API_BASE = "https://api.cloudflare.com/client/v4";
/** 한 번에 읽는 줄 수. 얼굴 벡터(BLOB)를 16진수로 받아 한 줄이 수 KB라, 응답 한도(50MB)와 API 한도(5분에 1,200번) 사이에서 정했다. */
export const PAGE_SIZE = 500;

/** 보낼 수 있는 문장. 이 모양이 아니면 보내기 전에 멈춘다. 토큰이 읽기 전용이어도 코드에서 한 번 더 막는다. */
const READ_ONLY = /^(SELECT |PRAGMA table_info\()/;

/** D1이 내부에 쓰는 표(`_cf_KV`)와 SQLite의 표는 읽지 않는다. `_cf_KV`는 D1이 읽기를 거절한다. */
const SCHEMA_SQL =
  "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE sql IS NOT NULL AND substr(name, 1, 4) <> '_cf_' AND substr(name, 1, 7) <> 'sqlite_' ORDER BY rowid";

export type SchemaEntry = { type: string; name: string; tableName: string; sql: string };

const ident = (name: string) => `"${name.replaceAll('"', '""')}"`;

function guarded(query: D1Query): D1Query {
  return (sql) => {
    if (!READ_ONLY.test(sql)) throw new Error(`읽기 문장이 아니라 보내지 않았어요: ${sql.slice(0, 40)}`);
    return query(sql);
  };
}

export async function readSchema(query: D1Query): Promise<SchemaEntry[]> {
  const { rows } = await guarded(query)(SCHEMA_SQL);
  return rows.map(([type, name, tableName, sql]) => ({ type: String(type), name: String(name), tableName: String(tableName), sql: String(sql) }));
}

async function columnsOf(query: D1Query, table: string): Promise<string[]> {
  const { columns, rows } = await guarded(query)(`PRAGMA table_info(${ident(table)})`);
  const nameAt = columns.indexOf("name");
  return rows.map((row) => String(row[nameAt]));
}

async function countRows(query: D1Query, table: string): Promise<number> {
  const { rows } = await guarded(query)(`SELECT count(*) FROM ${ident(table)}`);
  return Number(rows[0]?.[0]);
}

/**
 * 한 표의 줄을 rowid 순서로 쪽을 나눠 읽는다. 앞 쪽의 마지막 rowid보다 큰 것부터 읽어서, 읽는 사이에 줄이 늘거나 줄어도
 * OFFSET처럼 밀려 빠지거나 두 번 읽히지 않는다. WITHOUT ROWID 표는 rowid가 없어 오류로 멈춘다(지금은 없다).
 *
 * 값은 quote()로 받는다. 문자열은 따옴표를 이스케이프하고, BLOB(얼굴 벡터)은 X'..', 실수는 되읽어 같은 값이 나오는 자릿수,
 * 64비트 정수도 그대로인 SQL 글자로 온다. JSON 숫자로 받으면 큰 정수와 BLOB이 바뀐다.
 */
async function* readRows(query: D1Query, table: string, columns: string[], limit = PAGE_SIZE) {
  const values = columns.map((column) => `quote(${ident(column)})`).join(", ");
  let after: string | null = null;
  for (;;) {
    const where: string = after === null ? "" : ` WHERE rowid > ${after}`;
    const { rows } = await guarded(query)(`SELECT rowid, ${values} FROM ${ident(table)}${where} ORDER BY rowid LIMIT ${limit}`);
    for (const row of rows) {
      const rowid = String(row[0]);
      if (!/^-?\d+$/.test(rowid)) throw new Error(`${table}의 rowid가 정수가 아니에요`);
      after = rowid;
      yield row.slice(1).map(String);
    }
    if (rows.length < limit) return;
  }
}

/** 지금 시각으로 파일 이름을 정한다. 맥의 시간대와 상관없이 UTC로 적는다. */
export const dumpFileName = (now: Date) => `chaenpics-d1-${now.toISOString().slice(0, 19).replaceAll(":", "")}Z.sql`;

/**
 * 빈 DB에 그대로 넣으면 되살아나는 SQL을 쓴다. 표를 먼저 만들고, 줄을 넣은 뒤 색인, 뷰, 트리거를 만든다.
 * 트리거가 먼저 있으면 넣는 줄마다 돌아서 값이 바뀐다. 외래 키는 끝에서 한 번에 보도록 미룬다(표 순서와 상관없이 넣으려고).
 */
export async function dump(query: D1Query, write: (text: string) => void, now = new Date()) {
  const schema = await readSchema(query);
  const tables = schema.filter((entry) => entry.type === "table");
  const counts: Record<string, number> = {};

  write(`-- Chaenpics D1 백업. ${now.toISOString().slice(0, 19)}Z에 읽기 시작했다. 되살리는 법은 api/README.md "백업"\n`);
  write("PRAGMA defer_foreign_keys = true;\n");
  for (const table of tables) write(`${table.sql};\n`);

  for (const table of tables) {
    const columns = await columnsOf(query, table.name);
    const head = `INSERT INTO ${ident(table.name)} (${columns.map(ident).join(", ")}) VALUES (`;
    let written = 0;
    for await (const values of readRows(query, table.name, columns)) {
      write(`${head}${values.join(", ")});\n`);
      written += 1;
    }
    const current = await countRows(query, table.name);
    if (current !== written) {
      throw new Error(`${table.name}을 읽는 사이에 줄 수가 바뀌었어요(읽은 줄 ${written}, 지금 ${current}). 앱에서 고치지 않을 때 다시 실행해 주세요.`);
    }
    counts[table.name] = written;
  }

  for (const entry of schema) if (entry.type !== "table") write(`${entry.sql};\n`);
  write(`-- 끝. 표마다 줄 수: ${JSON.stringify(counts)}\n`);
  return counts;
}

/** 파일을 쓰지 않고 읽을 수 있는지만 본다. 표마다 줄 수를 세고, 실제 내보내기와 같은 문장으로 한 줄씩 읽는다. */
export async function check(query: D1Query) {
  const counts: Record<string, number> = {};
  for (const table of (await readSchema(query)).filter((entry) => entry.type === "table")) {
    const columns = await columnsOf(query, table.name);
    for await (const _ of readRows(query, table.name, columns, 1)) break;
    counts[table.name] = await countRows(query, table.name);
  }
  return counts;
}

/**
 * 다 쓴 파일만 최종 이름으로 보인다. `.partial`에 쓰고 끝나면 최종 이름으로 링크를 건다.
 * 링크는 같은 이름이 있으면 실패하므로 이미 있는 백업 파일을 덮어쓰지 않는다. 실패하면 이 실행이 만든 `.partial`만 치운다.
 */
export async function writeDump(query: D1Query, outDir: string, now = new Date()) {
  mkdirSync(outDir, { recursive: true });
  const target = join(outDir, dumpFileName(now));
  const partial = `${target}.partial`;
  const fd = openSync(partial, "wx");
  try {
    const counts = await dump(query, (text) => void writeSync(fd, text), now);
    fsyncSync(fd);
    closeSync(fd);
    linkSync(partial, target);
    rmSync(partial);
    return { path: target, counts };
  } catch (error) {
    try {
      closeSync(fd);
    } catch {
      // 이미 닫혔다
    }
    rmSync(partial, { force: true });
    throw error;
  }
}

type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<Response>;

/** Cloudflare의 D1 /raw로 한 문장씩 보낸다. 429와 5xx는 잠깐 쉬고 세 번까지 다시 보낸다. 토큰은 오류 문구에 싣지 않는다. */
export function cloudflareQuery(
  { token, accountId, databaseId }: { token: string; accountId: string; databaseId: string },
  fetchImpl: Fetch = fetch,
  sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms)),
): D1Query {
  const url = `${API_BASE}/accounts/${encodeURIComponent(accountId)}/d1/database/${encodeURIComponent(databaseId)}/raw`;
  return async (sql) => {
    for (let attempt = 1; ; attempt += 1) {
      const response = await fetchImpl(url, {
        method: "POST",
        headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
        body: JSON.stringify({ sql }),
      });
      if ((response.status === 429 || response.status >= 500) && attempt < 4) {
        const retryAfter = Number(response.headers.get("retry-after"));
        await sleep(Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter * 1000 : attempt * 2000);
        continue;
      }
      const body = (await response.json().catch(() => null)) as {
        success?: boolean;
        errors?: { code?: number; message?: string }[];
        result?: { success?: boolean; results?: { columns?: string[]; rows?: unknown[][] } }[];
      } | null;
      const result = body?.result?.[0];
      if (!response.ok || !body?.success || !result?.success) {
        const reason = body?.errors?.map((error) => `${error.code ?? ""} ${error.message ?? ""}`.trim()).join(", ") || "응답을 읽지 못함";
        throw new Error(`D1이 읽기를 거절했어요(HTTP ${response.status}: ${reason})`);
      }
      return { columns: result.results?.columns ?? [], rows: result.results?.rows ?? [] };
    }
  };
}

async function main() {
  const { values } = parseArgs({ options: { "out-dir": { type: "string" }, "dry-run": { type: "boolean", default: false } } });
  const env = {
    token: process.env.CHAENPICS_D1_TOKEN ?? "",
    accountId: process.env.CHAENPICS_D1_ACCOUNT_ID ?? "",
    databaseId: process.env.CHAENPICS_D1_DATABASE_ID ?? "",
  };
  const missing = Object.entries({ CHAENPICS_D1_TOKEN: env.token, CHAENPICS_D1_ACCOUNT_ID: env.accountId, CHAENPICS_D1_DATABASE_ID: env.databaseId })
    .filter(([, value]) => !value)
    .map(([name]) => name);
  if (missing.length > 0 || (!values["dry-run"] && !values["out-dir"])) {
    console.error(missing.length > 0 ? `환경 변수를 채워 주세요: ${missing.join(" ")}` : "사용법: node api/backup/exportD1.ts (--out-dir <폴더> | --dry-run)");
    process.exit(2);
  }

  const query = cloudflareQuery(env);
  if (values["dry-run"]) {
    const counts = await check(query);
    console.log(`D1을 읽을 수 있어요. 표마다 줄 수: ${JSON.stringify(counts)}`);
    return;
  }
  const { path, counts } = await writeDump(query, values["out-dir"]!);
  console.log(`D1을 ${path}에 남겼어요. 표마다 줄 수: ${JSON.stringify(counts)}`);
}

if (import.meta.main) {
  main().catch((error: unknown) => {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
  });
}
