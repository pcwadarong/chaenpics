import { Hono } from "hono";
import { ApiError } from "../src/errors.ts";
import { folders } from "../src/routes/folders.ts";
import type { Json } from "./server.ts";

/**
 * 라우트에 넘길 DB를 감싸 읽기와 쓰기 사이에 끼어들거나 D1이 읽고 쓴 행을 센다. 폴더 지우기 시험들이 함께 쓴다.
 * 감싼 문장은 D1의 `batch`가 받지 못해서, `batch`에 넘길 때 원래 문장으로 바꾼다.
 */

type Hooks = {
  /** 문장 하나를 실행한 뒤(`all`, `first`, `run`). `query`는 그 문장의 SQL이다. */
  afterStatement?: (query: string, results: D1Result[]) => Promise<void>;
  /** `batch` 한 번을 실행한 뒤. `queries`는 그 안의 SQL이다. */
  afterBatch?: (queries: string[], results: D1Result[]) => Promise<void>;
};

function spy(db: D1Database, hooks: Hooks): D1Database {
  const real = new WeakMap<object, { statement: D1PreparedStatement; query: string }>();
  const wrap = (statement: D1PreparedStatement, query: string): D1PreparedStatement => {
    const wrapped = new Proxy(statement, {
      get(target, name) {
        if (name === "bind") return (...values: unknown[]) => wrap(target.bind(...values), query);
        if (name === "all" || name === "run") {
          return async () => {
            const result = await target[name]();
            await hooks.afterStatement?.(query, [result]);
            return result;
          };
        }
        if (name === "first") {
          return async (column?: string) => {
            const result = await target.all();
            await hooks.afterStatement?.(query, [result]);
            const row = (result.results[0] ?? null) as Record<string, unknown> | null;
            return column === undefined || row === null ? row : row[column];
          };
        }
        return Reflect.get(target, name);
      },
    });
    real.set(wrapped, { statement, query });
    return wrapped;
  };
  return new Proxy(db, {
    get(target, key) {
      if (key === "prepare") return (query: string) => wrap(target.prepare(query), query);
      if (key === "batch") {
        return async (statements: D1PreparedStatement[]) => {
          const found = statements.map((statement) => real.get(statement) ?? { statement, query: "" });
          const results = await target.batch(found.map(({ statement }) => statement));
          await hooks.afterBatch?.(
            found.map(({ query }) => query),
            results,
          );
          return results;
        };
      }
      return Reflect.get(target, key);
    },
  });
}

/** `marker`가 든 문장을 처음 실행한 직후에 `then`을 한 번 실행하는 DB. 계획을 읽은 뒤 쓰기 전에 다른 기기가 끼어든 것과 같다. */
export function interrupting(db: D1Database, marker: string, then: () => Promise<unknown>): D1Database {
  let done = false;
  const once = async (queries: string[]) => {
    if (done || !queries.some((query) => query.includes(marker))) return;
    done = true;
    await then();
  };
  return spy(db, { afterStatement: (query) => once([query]), afterBatch: (queries) => once(queries) });
}

/** D1이 읽고 쓴 행과 가장 오래 걸린 문장의 시간(D1의 `meta.duration`). 라우트를 이 DB로 직접 불러 문장과 배치마다 `meta`를 더한다. */
export function counting(db: D1Database) {
  const total = { rows_read: 0, rows_written: 0, slowest_ms: 0 };
  const add = async (_: unknown, results: D1Result[]) => {
    for (const { meta } of results) {
      total.rows_read += meta.rows_read;
      total.rows_written += meta.rows_written;
      total.slowest_ms = Math.max(total.slowest_ms, meta.duration);
    }
  };
  return { db: spy(db, { afterStatement: add, afterBatch: add }), total };
}

/** 폴더 라우트를 감싼 DB로 직접 부른다. 앱(`src/index.ts`)처럼 `ApiError`를 JSON으로 바꾼다. 로그인은 거치지 않는다. */
export async function callFolders(database: D1Database, path: string, body: unknown) {
  const app = new Hono()
    .route("/", folders)
    .onError((error, c) =>
      error instanceof ApiError ? c.json({ error: error.code, ...error.detail }, error.status) : c.json({ error: "internal" }, 500),
    );
  const response = await app.request(
    path,
    { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) },
    { DB: database },
  );
  return { status: response.status, body: (await response.json()) as Json };
}
