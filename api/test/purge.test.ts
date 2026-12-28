import { createHash } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Env } from "../src/env.ts";
import worker from "../src/index.ts";
import type { Notification, PushDevice, PushSender } from "../src/jobs/notify.ts";
import { emptyTrash, purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

// 실패를 흉내 내면 purgeTrash가 에러를 로그로 남긴다.
beforeEach(() => void vi.spyOn(console, "error").mockImplementation(() => {}));
afterEach(() => void vi.restoreAllMocks());

const NOW = Date.parse("2026-12-20T00:00:00Z");
const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const LONG_AGO = "2026-01-01T00:00:00Z";
const at = (time: number) => ({ clock: () => time });
/** 정기 실행의 끈 영상 지우기 결과. 이 파일의 사진은 영상을 끄지 않는다(test/liveOff.test.ts). */
const NO_VIDEOS = { erased_photo_ids: [], failed: [] };
const run = async (time = NOW) => purgeTrash(await server.env(), at(time));

const row = async (id: string) =>
  (await server.env()).DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>();
const count = async (table: string, where = "TRUE") =>
  (await server.env()).DB.prepare(`SELECT count(*) AS n FROM ${table} WHERE ${where}`).first<number>("n");
const sql = async (text: string) => (await server.env()).DB.prepare(text).run();

/** 목데이터에는 파일이 없다. 원본과 썸네일을 로컬 R2에 넣고 휴지통에 넣은 상태로 만든다. */
async function trash(ids: string[], deletedAt: string | null = LONG_AGO) {
  const { DB, BUCKET } = await server.env();
  for (const id of ids) {
    for (const key of await keysOf(id)) await BUCKET.put(key, id);
    await DB.prepare("UPDATE photos SET deleted_at = ? WHERE id = ?").bind(deletedAt, id).run();
  }
}
const keysOf = async (id: string) => {
  const photo = (await row(id))!;
  return [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key] as [string, string, string];
};
/** 원본, 작은 썸네일, 큰 썸네일이 R2에 남아 있는지. */
const stored = async (keys: string[]) => {
  const { BUCKET } = await server.env();
  return Promise.all(keys.map(async (key) => (await BUCKET.head(key)) !== null));
};

/** 실제 로컬 R2에 요청하되 일부 응답만 바꾼다. */
async function envWith(override: (real: R2Bucket) => Json, db: (real: D1Database) => Json = () => ({})): Promise<Env> {
  const env = await server.env();
  return {
    ...env,
    DB: {
      prepare: (text: string) => env.DB.prepare(text),
      batch: (statements: D1PreparedStatement[]) => env.DB.batch(statements),
      ...db(env.DB),
    } as D1Database,
    BUCKET: {
      // 환경 이름 파일(src/env.ts의 ENVIRONMENT_KEY)을 읽는다.
      get: (key: string) => env.BUCKET.get(key),
      head: (key: string) => env.BUCKET.head(key),
      delete: (keys: string | string[]) => env.BUCKET.delete(keys),
      ...override(env.BUCKET),
    } as unknown as R2Bucket,
  };
}

/** R2 바인딩이 버킷 잠금에 걸린 파일의 지우기를 거절할 때 던지는 오류. staging에서 본 그대로다(docs/STAGING.md 11번). */
const refusedByPolicy = () => new Error("delete: The object is locked by the bucket policy. (10069)");

/** 잠긴 키의 지우기를 거절한다. 로컬 R2에는 버킷 잠금이 없다. */
const lockedBucket = (locked: string[]) => (real: R2Bucket) => ({
  delete: async (keys: string | string[]) => {
    if ([keys].flat().some((key) => locked.includes(key))) throw refusedByPolicy();
    await real.delete(keys);
  },
});

const restore = (photo_ids: string[]) =>
  server.request("POST", "/photos/restore", { photo_ids, confirmed_count: photo_ids.length });
/** 휴지통 화면처럼 사진마다 지금의 `deleted_at`을 함께 보낸다. */
const seenNow = (ids: string[]) =>
  Promise.all(ids.map(async (id) => ({ id, deleted_at: ((await row(id))?.deleted_at as string) ?? LONG_AGO })));
const empty = async (ids: string[], confirmed_count?: number) =>
  server.request("POST", "/photos/purge", { photos: await seenNow(ids), confirmed_count });
/** "비우기"를 요청한 지 24시간이 지난 것으로 만든다. 라우트는 서버의 지금 시각을 써서 요청 시각을 옮긴다. */
const WAITED = "2026-12-01T00:00:00Z";
const waited = (ids: string[]) =>
  sql(`UPDATE photos SET purge_requested_at = '${WAITED}' WHERE id IN (${ids.map((id) => `'${id}'`).join(", ")})`);
/** 처음 요청한 응답. 아무것도 지우지 않고 기다린다. 로컬에는 푸시 키가 없어 알린 기기가 0이다. */
const requested = (n: number) => ({
  purged_photo_ids: [],
  failed: [],
  requested_count: n,
  waiting_count: n,
  notified_device_count: 0,
  not_attempted_count: 0,
});
/** 24시간이 지난 뒤 다시 보낸 요청의 응답에서 장 수 칸. */
const DUE = { requested_count: 0, waiting_count: 0, notified_device_count: 0 };

/** 휴지통에 든 사진을 파일 없이 여러 장 만든다. 원본은 `o/1`부터다. */
async function insertTrashed(prefix: string, length: number, deletedAt: string) {
  await sql(
    `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ${length})
     INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
       favorite, taken_at_original, tz_offset, source, file_name, imported_at, deleted_at)
     SELECT '${prefix}-' || i, 'folder-archive', '${prefix}-' || i, 'o/' || i, 's/' || i, 'l/' || i, mime, bytes, width,
       height, kind, favorite, taken_at_original, tz_offset, source, file_name, imported_at, '${deletedAt}'
     FROM n, photos p WHERE p.id = 'photo-01'`,
  );
  return Array.from({ length }, (_, i) => `${prefix}-${i + 1}`);
}

/** D1이 세는 방식대로 쿼리를 센다. `batch` 한 번이 쿼리 하나다. */
async function envCountingQueries() {
  const counts = { queries: 0, requests: 0 };
  const env = await envWith(
    (real) => ({
      head: (key: string) => (counts.requests++, real.head(key)),
      delete: (keys: string | string[]) => (counts.requests++, real.delete(keys)),
    }),
    (real) => ({
      prepare: (text: string) => (counts.queries++, real.prepare(text)),
      batch: (statements: D1PreparedStatement[]) => {
        counts.queries += 1 - statements.length;
        return real.batch(statements);
      },
    }),
  );
  return { env, counts };
}

describe("정기 실행", () => {
  it.each([
    ["29일", "2026-11-21T00:00:00Z", false],
    ["정확히 30일", "2026-11-20T00:00:00Z", false],
    ["정확히 30일(밀리초 있음)", "2026-11-20T00:00:00.000Z", false],
    ["정확히 30일(다른 시간대로 적힘)", "2026-11-20T09:00:00+09:00", false],
    ["30일에서 1초 모자람", "2026-11-20T00:00:01Z", false],
    ["30일에서 0.1초 모자람", "2026-11-20T00:00:00.100Z", false],
    ["30일에서 1초 지남", "2026-11-19T23:59:59Z", true],
    ["30일에서 1초 지남(밀리초 있음)", "2026-11-19T23:59:59.000Z", true],
    ["31일", "2026-11-19T00:00:00Z", true],
    ["읽을 수 없는 시각", "작년", false],
    ["연도만 남은 시각", "2026", false],
    ["시분만 남은 시각", "12:00", false],
    ["날짜만 남은 시각", "2026-01-01", false],
    ["초가 잘린 시각", "2026-01-01T00:00", false],
    ["휴지통에 없음", null, false],
  ])("버린 지 %s인 사진(%s)일 때, 지우는지는 %s여야 한다", async (_, deletedAt, purged) => {
    await trash(["photo-01"], deletedAt);
    const keys = await keysOf("photo-01");

    expect(await run()).toEqual({ purged_photo_ids: purged ? ["photo-01"] : [], failed: [], live_videos: NO_VIDEOS });
    expect((await row("photo-01")) === null).toBe(purged);
    expect(await stored(keys)).toEqual([!purged, !purged, !purged]);
  });

  it("지우는 시각에 초 아래 자리가 있어도, 정확히 30일인 사진은 아직 지우지 않아야 한다", async () => {
    await trash(["photo-01"], "2026-11-20T00:00:00Z");

    expect((await run(NOW + 999)).purged_photo_ids).toEqual([]);
    expect((await run(NOW + 1000)).purged_photo_ids).toEqual(["photo-01"]);
  });

  it("다 지웠을 때, 사진 행이 없어진 뒤에도 기록이 남아야 한다", async () => {
    await trash(["photo-01"]);
    const { r2_key, bytes } = (await row("photo-01"))!;
    await run();

    expect(await (await server.env()).DB.prepare("SELECT * FROM purge_log").all().then(({ results }) => results)).toEqual([
      {
        photo_id: "photo-01",
        run_id: expect.any(String),
        r2_key,
        bytes,
        deleted_at: LONG_AGO,
        requested_at: null,
        purged_at: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/),
      },
    ]);
  });

  it("예약 실행 이벤트를 받았을 때, 30일이 지난 사진만 지워야 한다", async () => {
    vi.spyOn(console, "log").mockImplementation(() => {});
    await trash(["photo-01"]);
    await trash(["photo-02"], new Date(Date.now() - 29 * DAY).toISOString());
    // 알림 판정이 예약 시각을 쓴다(src/jobs/notify.ts). Cloudflare는 늘 채워서 보낸다.
    await worker.scheduled({ scheduledTime: Date.now() } as ScheduledController, await server.env());

    expect([await row("photo-01"), (await row("photo-02"))?.id]).toEqual([null, "photo-02"]);
  });

  it("지우기 직전에 복구된 사진이 있을 때, 그 사진은 파일과 정보가 모두 남아야 한다", async () => {
    await trash(["photo-01", "photo-02"]);
    const keys = await keysOf("photo-01");
    // 표시는 남은 채 휴지통에서만 나온 경우다. 라우트는 막혀 있어서 DB를 직접 고친다.
    const env = await envWith(() => ({}), (real) => ({
      prepare: (text: string) => {
        const statement = real.prepare(text);
        if (!text.startsWith("UPDATE photos SET purge_erasing_at")) return statement;
        return {
          bind: (...values: unknown[]) => ({
            all: async () => {
              await sql("UPDATE photos SET deleted_at = NULL WHERE id = 'photo-01'");
              return statement.bind(...values).all();
            },
          }),
        };
      },
    }));

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toEqual(["photo-02"]);
    expect(await stored(keys)).toEqual([true, true, true]);
    expect(await row("photo-01")).toMatchObject({ deleted_at: null, purge_run_id: null });
  });

  it("표시하기 직전에 복구된 사진이 있을 때, 그 사진은 맡지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"]);
    const env = await envWith(() => ({}), (real) => ({
      prepare: (text: string) => {
        const statement = real.prepare(text);
        if (!text.startsWith("UPDATE photos SET purge_run_id")) return statement;
        return {
          bind: (...values: unknown[]) => ({
            all: async () => {
              expect((await restore(["photo-01"])).status).toBe(200);
              return statement.bind(...values).all();
            },
          }),
        };
      },
    }));

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toEqual(["photo-02"]);
    expect(await row("photo-01")).toMatchObject({ deleted_at: null, purge_attempted_at: null });
  });

  it("두 실행이 겹쳤을 때, 같은 사진을 한쪽만 맡고 원본 지우기도 한 번만 요청해야 한다", async () => {
    const ids = ["photo-01", "photo-02", "photo-03"];
    await trash(ids);
    const originals = await Promise.all(ids.map(async (id) => (await keysOf(id))[0]));
    const erased: (string | string[])[] = [];
    const env = await envWith((real) => ({
      delete: async (keys: string | string[]) => {
        erased.push(keys);
        await real.delete(keys);
      },
    }));
    const results = await Promise.all([purgeTrash(env, at(NOW)), purgeTrash(env, at(NOW))]);

    expect(results.flatMap(({ purged_photo_ids }) => purged_photo_ids).sort()).toEqual(ids);
    expect(erased.filter((key) => typeof key === "string").sort()).toEqual(originals.sort());
    expect(await count("purge_log")).toBe(3);
    expect(await run()).toEqual({ purged_photo_ids: [], failed: [], live_videos: NO_VIDEOS });
  });

  it("한 번에 처리하는 장 수를 넘었을 때, 나머지는 다음 실행이 지워야 한다", async () => {
    const ids = await insertTrashed("bulk", 30, LONG_AGO);
    await trash(ids);
    const { env, counts } = await envCountingQueries();

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toHaveLength(25);
    // 환경 이름 확인 1, 맡기 1, 묶음마다 2. 끈 영상이 없으면 영상을 맡는 쿼리 하나만 더한다.
    // 요청 수는 R2의 head와 delete만 센다. 환경 이름 파일의 get은 세지 않는다.
    expect(counts).toEqual({ queries: 1 + 1 + 5 * 2 + 1, requests: 25 * 6 });
    expect((await run()).purged_photo_ids).toHaveLength(5);
    expect(await count("photos")).toBe(60);
  });

  it("모든 묶음에 정리할 수 없는 사진이 있어 한 장씩 다시 해도, D1 쿼리 수는 README에 센 수와 같아야 한다", async () => {
    const ids = await insertTrashed("bulk", 25, LONG_AGO);
    await trash(ids);
    // 손으로 누른 비우기는 30일이 지난 사진도 요청한 지 24시간이 지나야 지운다.
    await waited(ids);
    await sql("CREATE TABLE later (photo_id TEXT REFERENCES photos (id))");
    await sql("INSERT INTO later SELECT id FROM photos WHERE deleted_at IS NOT NULL");
    const { env, counts } = await envCountingQueries();

    const { failed } = await emptyTrash(env, await seenNow(ids), 25);
    expect(failed.map(({ reason }) => reason)).toEqual(Array(25).fill("record_failed"));
    // 환경 이름 확인 1, "비우기" 확인과 표시 2, 묶음마다 8(src/jobs/purgeTrash.ts의 PHOTOS_PER_RUN).
    expect(counts.queries).toBe(1 + 2 + 5 * 8);
  });
});

describe("원본이 처음부터 없을 때", () => {
  it("지우기를 요청하지 않고, 사진 정보와 메모를 남긴 채 복구할 수 있어야 한다", async () => {
    await trash(["photo-40"]);
    const keys = await keysOf("photo-40");
    await (await server.env()).BUCKET.delete(keys[0]);
    const erase = vi.fn();
    const env = await envWith(() => ({ delete: erase }));
    const missing = { purged_photo_ids: [], failed: [{ photo_id: "photo-40", reason: "original_missing" }], live_videos: NO_VIDEOS };

    // 여러 번 실행해도 앞 실행이 지운 것으로 오해하지 않는다.
    expect(await purgeTrash(env, at(NOW))).toEqual(missing);
    expect(await purgeTrash(env, at(NOW + 2 * HOUR))).toEqual(missing);
    expect(erase).not.toHaveBeenCalled();
    expect(await stored(keys)).toEqual([false, true, true]);
    expect(await count("memos", "target_id = 'photo-40'")).toBe(1);
    expect(await count("purge_log")).toBe(0);
    expect(await row("photo-40")).toMatchObject({ purge_run_id: null, purge_erasing_at: null, purge_error: "original_missing" });
    expect((await restore(["photo-40"])).status).toBe(200);
  });

  it("엉뚱한(빈) 버킷에 연결됐을 때, 맡은 채 멈춘 뒤 다시 실행해도 사진 정보가 하나도 없어지지 않아야 한다", async () => {
    const ids = ["photo-01", "photo-28", "photo-40"];
    await trash(ids);
    const tables = ["photos", "memos", "links", "photo_tags", "similar_members", "folders"];
    const before = await Promise.all(tables.map((table) => count(table)));
    // 표시만 남기고 멈춘 실행이 있었다.
    await sql(`UPDATE photos SET purge_run_id = 'dead', purge_attempted_at = '2026-12-19T00:00:00Z' WHERE id = 'photo-01'`);
    const wrong = await envWith(() => ({ head: async () => null, delete: async () => {} }));

    for (const hours of [0, 2, 4]) {
      const { purged_photo_ids, failed } = await purgeTrash(wrong, at(NOW + hours * HOUR));
      expect(purged_photo_ids).toEqual([]);
      expect(failed.map(({ reason }) => reason)).toEqual(Array(3).fill("original_missing"));
    }
    expect(await Promise.all(tables.map((table) => count(table)))).toEqual(before);

    // 맞는 버킷에 다시 연결하면 이어서 지운다.
    expect((await run(NOW + 6 * HOUR)).purged_photo_ids.sort()).toEqual(ids);
  });

  it("원본을 확인하지 못했을 때, 지우기를 요청하지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const erase = vi.fn();
    const env = await envWith(() => ({
      delete: erase,
      head: async () => {
        throw new Error("R2에 닿지 않음");
      },
    }));
    await purgeTrash(env, at(NOW));

    expect(erase).not.toHaveBeenCalled();
    expect(await row("photo-01")).toMatchObject({ purge_erasing_at: null, purge_error: "unconfirmed" });
  });

  it("지우기 시작한 것을 기록하지 못했을 때, 지우기를 요청하지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const erase = vi.fn();
    const env = await envWith(() => ({ delete: erase }), (real) => ({
      prepare: (text: string) => {
        if (text.startsWith("UPDATE photos SET purge_erasing_at")) throw new Error("D1에 닿지 않음");
        return real.prepare(text);
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "original_remains" }]);
    expect(erase).not.toHaveBeenCalled();
  });

  it("잠겨서 지우지 못한 사진의 원본이 그 뒤에 없어졌을 때, 앞 실행이 지운 것으로 보지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const [original] = await keysOf("photo-01");
    await purgeTrash(await envWith(lockedBucket([original])), at(NOW));
    expect((await row("photo-01"))!.purge_erasing_at).toBeNull();
    await (await server.env()).BUCKET.delete(original);

    expect((await run()).failed).toEqual([{ photo_id: "photo-01", reason: "original_missing" }]);
  });
});

describe("원본을 지우지 못했을 때", () => {
  it("잠긴 사진이 섞여 있으면, 그 사진만 표시가 풀린 채 휴지통에 남고 나머지는 지워져야 한다", async () => {
    await trash(["photo-01", "photo-02", "photo-03"]);
    const keys = await keysOf("photo-02");
    const result = await purgeTrash(await envWith(lockedBucket([keys[0]])), at(NOW));

    expect(result.purged_photo_ids.sort()).toEqual(["photo-01", "photo-03"]);
    expect(result.failed).toEqual([{ photo_id: "photo-02", reason: "original_remains" }]);
    expect(await stored(keys)).toEqual([true, true, true]);
    expect(await row("photo-02")).toMatchObject({
      deleted_at: LONG_AGO,
      purge_run_id: null,
      purge_error: "original_remains",
    });

    // 잠금이 풀린 뒤의 실행은 바로 이어서 지운다.
    expect((await run()).purged_photo_ids).toEqual(["photo-02"]);
    expect(await stored(keys)).toEqual([false, false, false]);
  });

  it("거절이 에러 없이 조용히 지나가도, 원본이 남아 있으면 사진 정보와 썸네일을 지우지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const result = await purgeTrash(await envWith(() => ({ delete: async () => {} })), at(NOW));

    expect(result).toEqual({
      purged_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "original_remains" }],
      live_videos: NO_VIDEOS,
    });
    expect(await stored(keys)).toEqual([true, true, true]);
    expect((await restore(["photo-01"])).status).toBe(200);
  });

  it("에러가 났지만 실제로는 지워졌을 때, 남은 것까지 다 지워야 한다", async () => {
    await trash(["photo-01"]);
    const env = await envWith((real) => ({
      delete: async (keys: string | string[]) => {
        await real.delete(keys);
        throw new Error("응답을 받지 못함");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toEqual(["photo-01"]);
  });

  it("원본이 남았는지 확인할 수 없을 때, 표시를 풀지 않아 복구할 수 없어야 한다", async () => {
    await trash(["photo-01"]);
    const env = await envWith(() => ({
      head: async () => {
        throw new Error("R2에 닿지 않음");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "unconfirmed" }]);
    expect(await restore(["photo-01"])).toEqual({
      status: 409,
      body: { error: "photo_purging", photo_ids: ["photo-01"] },
    });
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
  });

  /** 지우기마다 `thrown`을 던진다. 지우지 않는다. */
  const throwing = (thrown: unknown) => envWith(() => ({ delete: async () => Promise.reject(thrown) }));

  it.each<[string, unknown]>([
    ["시간 초과", new Error("The operation was aborted due to timeout")],
    ["연결 끊김", new Error("Network connection lost.")],
    ["코드가 없는 R2 오류", new Error("delete: Unspecified error (0)")],
    ["다른 코드의 R2 오류", new Error("delete: We encountered an internal error. Please try again. (10001)")],
    ["거절 코드가 끝에 있지 않음", new Error("delete: (10069) then something else")],
    ["Error가 아닌 값", "delete: The object is locked by the bucket policy. (10069)"],
  ])("지우기가 결과를 모르는 오류(%s)로 끝나면, 원본이 보여도 표시를 남겨 복구할 수 없고 1시간 뒤 이어서 지워야 한다", async (_, thrown) => {
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");

    expect((await purgeTrash(await throwing(thrown), at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "unconfirmed" }]);
    expect(await stored(keys)).toEqual([true, true, true]);
    expect(await row("photo-01")).toMatchObject({
      purge_run_id: expect.any(String),
      purge_erasing_at: expect.any(String),
      purge_error: "unconfirmed",
    });
    expect(await restore(["photo-01"])).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: ["photo-01"] } });

    expect((await run(NOW + HOUR)).purged_photo_ids).toEqual([]);
    expect(await run(NOW + HOUR + 1000)).toEqual({ purged_photo_ids: ["photo-01"], failed: [], live_videos: NO_VIDEOS });
    expect(await stored(keys)).toEqual([false, false, false]);
  });

  it.each<[string, Error]>([
    ["staging에서 본 메시지", refusedByPolicy()],
    ["code 속성", Object.assign(new Error("delete: refused"), { code: 10069 })],
  ])("버킷 정책의 거절이 분명하면(%s), 원본이 남은 것을 확인하고 표시를 풀어 복구할 수 있어야 한다", async (_, thrown) => {
    await trash(["photo-01"]);

    expect((await purgeTrash(await throwing(thrown), at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "original_remains" }]);
    expect(await row("photo-01")).toMatchObject({ purge_run_id: null, purge_erasing_at: null, purge_error: "original_remains" });
    expect((await restore(["photo-01"])).status).toBe(200);
  });

  it("결과를 모르던 지우기가 확인한 뒤에 늦게 적용됐을 때, 그동안 복구할 수 없고 다음 실행이 남은 것을 다 지워야 한다", async () => {
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    let applyLate = async () => {};
    const env = await envWith((real) => ({
      delete: async (key: string | string[]) => {
        applyLate = () => real.delete(key);
        throw new Error("Network connection lost.");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "unconfirmed" }]);
    await applyLate();
    expect(await stored(keys)).toEqual([false, true, true]);
    expect((await restore(["photo-01"])).body).toEqual({ error: "photo_purging", photo_ids: ["photo-01"] });

    expect(await run(NOW + 2 * HOUR)).toEqual({ purged_photo_ids: ["photo-01"], failed: [], live_videos: NO_VIDEOS });
    expect(await stored(keys)).toEqual([false, false, false]);
    expect(await row("photo-01")).toBeNull();
  });

  it("결과를 모르던 사진을 다음 실행이 다시 지우다 버킷 정책의 거절을 받으면, 그때 표시를 풀어 복구할 수 있어야 한다", async () => {
    // 1시간이 지나면 앞 요청은 끝났다. 원본이 보이고 이번 요청이 거절됐으니 지워지지 않는다.
    await trash(["photo-01"]);
    const [original] = await keysOf("photo-01");
    await purgeTrash(await throwing(new Error("Network connection lost.")), at(NOW));

    const next = await purgeTrash(await envWith(lockedBucket([original])), at(NOW + 2 * HOUR));
    expect(next.failed).toEqual([{ photo_id: "photo-01", reason: "original_remains" }]);
    expect(await row("photo-01")).toMatchObject({ purge_run_id: null, purge_erasing_at: null });
    expect((await restore(["photo-01"])).status).toBe(200);
  });

  it("썸네일만 잠겨 있을 때, 원본이 이미 없으므로 표시를 남기고 다음 실행이 이어서 지워야 한다", async () => {
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const result = await purgeTrash(await envWith(lockedBucket([keys[2]])), at(NOW));

    expect(result.failed).toEqual([{ photo_id: "photo-01", reason: "thumbs_remain" }]);
    expect((await stored(keys))[0]).toBe(false);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored(keys)).toEqual([false, false, false]);
  });

  it("잠긴 사진이 한 번에 처리하는 장 수만큼 쌓여도, 다른 사진이 다음 실행에서 밀리지 않아야 한다", async () => {
    await insertTrashed("lock", 25, "2025-01-01T00:00:00Z");
    await trash(["photo-01"]);
    const env = await envWith((real) => ({
      head: async (key: string) => (key.startsWith("o/") ? ({} as R2Object) : real.head(key)),
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toHaveLength(25);
    expect((await purgeTrash(env, at(NOW + HOUR))).purged_photo_ids).toEqual(["photo-01"]);
  });

  it("실행 시간이 다 됐을 때, 파일을 더 지우지 않고 원본이 남은 사진의 표시를 풀어야 한다", async () => {
    await trash(["photo-01"]);
    let time = NOW;
    const env = await envWith(() => ({}), (real) => ({
      prepare: (text: string) => {
        if (text.startsWith("UPDATE photos SET purge_erasing_at")) time += 6 * 60 * 1000;
        return real.prepare(text);
      },
    }));

    expect((await purgeTrash(env, { clock: () => time })).failed).toHaveLength(1);
    expect(await stored(await keysOf("photo-01"))).toEqual([true, true, true]);
    expect((await restore(["photo-01"])).status).toBe(200);
  });
});

describe("중간에 멈췄을 때", () => {
  /** Worker가 죽은 것처럼, 그 요청부터 아무 응답도 하지 않는다. */
  async function crash(makeEnv: (stop: () => Promise<never>) => Promise<Env>) {
    const stopped = Promise.withResolvers<void>();
    const env = await makeEnv(() => {
      stopped.resolve();
      return new Promise<never>(() => {});
    });
    void purgeTrash(env, at(NOW));
    await stopped.promise;
  }

  it.each<[string, boolean[], (stop: () => Promise<never>) => Promise<Env>]>([
    ["표시한 직후", [true, true, true], (stop) => envWith(() => ({ head: stop }))],
    ["지우기 시작했다고 기록한 직후", [true, true, true], (stop) => envWith(() => ({ delete: stop }))],
    [
      "원본을 지운 직후",
      [false, true, true],
      (stop) =>
        envWith((real) => ({
          delete: async (keys: string | string[]) => {
            await real.delete(keys);
            return stop();
          },
        })),
    ],
    [
      "썸네일 하나만 지운 뒤",
      [false, false, true],
      (stop) =>
        envWith((real) => ({
          delete: async (keys: string | string[]) => {
            await real.delete([keys].flat()[0]!);
            if (Array.isArray(keys)) return stop();
          },
        })),
    ],
    ["DB를 정리하기 직전", [false, false, false], (stop) => envWith(() => ({}), () => ({ batch: stop }))],
  ])("%s였다면, 그동안 복구할 수 없고 다음 실행이 이어서 다 지워야 한다", async (_, remaining, makeEnv) => {
    await trash(["photo-40"]);
    const keys = await keysOf("photo-40");
    await crash(makeEnv);

    expect(await stored(keys)).toEqual(remaining);
    expect((await restore(["photo-40"])).body).toEqual({ error: "photo_purging", photo_ids: ["photo-40"] });

    // 먼저 온 실행이 아직 살아 있을 수 있는 동안은 넘겨받지 않는다.
    expect((await run(NOW + HOUR)).purged_photo_ids).toEqual([]);
    expect(await run(NOW + HOUR + 1000)).toEqual({ purged_photo_ids: ["photo-40"], failed: [], live_videos: NO_VIDEOS });
    expect(await stored(keys)).toEqual([false, false, false]);
    expect(await row("photo-40")).toBeNull();
    expect(await count("purge_log")).toBe(1);
  });

  it("두 번째 묶음에서 멈췄을 때, 첫 묶음은 사진 정보까지 정리가 끝나 있어야 한다", async () => {
    await trash(await insertTrashed("bulk", 10, LONG_AGO));
    let calls = 0;
    await crash((stop) =>
      envWith((real) => ({
        // 한 묶음은 원본 5번, 썸네일 5번이다.
        delete: async (keys: string | string[]) => (++calls > 10 ? stop() : real.delete(keys)),
      })),
    );

    expect([await count("photos", "purge_run_id IS NOT NULL"), await count("purge_log")]).toEqual([5, 5]);
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toHaveLength(5);
  });

  it("DB 정리가 실패했을 때, 사진 정보가 하나도 지워지지 않고 다음 실행이 이어서 지워야 한다", async () => {
    await trash(["photo-40"]);
    const env = await envWith(() => ({}), () => ({
      batch: async () => {
        throw new Error("D1에 닿지 않음");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-40", reason: "record_failed" }]);
    expect(await count("memos", "target_id = 'photo-40'")).toBe(1);
    expect((await restore(["photo-40"])).body.error).toBe("photo_purging");
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-40"]);
  });

  it("한 장의 정보만 지울 수 없을 때, 나머지는 지워져야 한다", async () => {
    await trash(["photo-01", "photo-02", "photo-03"]);
    // 나중에 사진을 가리키는 테이블이 생겼는데 정리하는 문장을 빠뜨린 경우다.
    await sql("CREATE TABLE later (photo_id TEXT REFERENCES photos (id))");
    await sql("INSERT INTO later VALUES ('photo-02')");
    const result = await run();

    expect(result.purged_photo_ids.sort()).toEqual(["photo-01", "photo-03"]);
    expect(result.failed).toEqual([{ photo_id: "photo-02", reason: "record_failed" }]);
  });

  it("첫 묶음의 실패 이유를 기록하지 못했을 때, 다음 묶음은 계속 지우고 기록하지 못한 사진은 표시가 남아야 한다", async () => {
    const ids = ["photo-01", "photo-02", "photo-03", "photo-04", "photo-05", "photo-06"];
    await trash(ids);
    const [locked] = await keysOf("photo-01");
    const env = await envWith(lockedBucket([locked]), (real) => ({
      prepare: (text: string) => {
        if (text.startsWith("UPDATE photos SET purge_error")) throw new Error("D1에 닿지 않음");
        return real.prepare(text);
      },
    }));

    const { purged_photo_ids, failed } = await purgeTrash(env, at(NOW));
    expect(purged_photo_ids.sort()).toEqual(ids.slice(1));
    expect(failed).toEqual([{ photo_id: "photo-01", reason: "original_remains" }]);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
  });

  it("뒤늦게 깨어난 실행이 있을 때, 이미 다른 실행이 맡은 사진의 표시를 풀거나 파일을 지우지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const wake = Promise.withResolvers<void>();
    const asleep = Promise.withResolvers<void>();
    const late = purgeTrash(
      await envWith(() => ({}), (real) => ({
        prepare: (text: string) => {
          const statement = real.prepare(text);
          if (!text.startsWith("UPDATE photos SET purge_erasing_at")) return statement;
          return {
            bind: (...values: unknown[]) => ({
              all: async () => {
                asleep.resolve();
                await wake.promise;
                return statement.bind(...values).all();
              },
            }),
          };
        },
      })),
      at(NOW),
    );
    await asleep.promise;
    // 다음 실행이 넘겨받은 뒤 아직 지우는 중이다.
    await sql("UPDATE photos SET purge_run_id = 'next', purge_attempted_at = '2026-12-20T02:00:00Z' WHERE id = 'photo-01'");
    wake.resolve();

    expect((await late).purged_photo_ids).toEqual([]);
    expect(await stored(keys)).toEqual([true, true, true]);
    expect((await row("photo-01"))!.purge_run_id).toBe("next");
  });

  it("파일을 다 지운 뒤 다른 실행이 넘겨받았을 때, 사진 정보는 넘겨받은 실행이 지우도록 남겨야 한다", async () => {
    await trash(["photo-01"]);
    const env = await envWith(() => ({}), (real) => ({
      batch: async (statements: D1PreparedStatement[]) => {
        await sql("UPDATE photos SET purge_run_id = 'next' WHERE id = 'photo-01'");
        return real.batch(statements);
      },
    }));

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toEqual([]);
    expect(await row("photo-01")).toMatchObject({ purge_run_id: "next", purge_error: null });
    expect(await count("purge_log")).toBe(0);
  });
});

describe("지우는 중인 사진", () => {
  const purging = () => sql("UPDATE photos SET purge_run_id = 'run', purge_attempted_at = '2026-12-20T00:00:00Z' WHERE id = 'photo-01'");
  const refused = { status: 409, body: { error: "photo_purging", photo_ids: ["photo-01"] } };

  it("복구, 폴더 이동, 즐겨찾기, 다시 버리기를 보냈을 때, 함께 고른 사진까지 하나도 바뀌지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"]);
    await purging();
    const before = [await row("photo-01"), await row("photo-02")];
    const both = ["photo-01", "photo-02"];
    const edit = (set: Json) =>
      server.request("PATCH", "/photos", { photos: both.map((id) => ({ id, set })), confirmed_count: 2 });

    expect(await restore(both)).toEqual(refused);
    expect(await edit({ folder_id: "folder-keep" })).toEqual(refused);
    expect(await edit({ favorite: true })).toEqual(refused);
    expect(await server.request("POST", "/photos/trash", { photo_ids: both, confirmed_count: 2 })).toEqual(refused);
    expect([await row("photo-01"), await row("photo-02")]).toEqual(before);
    expect(await count("photo_changes")).toBe(0);
  });

  it("휴지통에 넣은 작업을 되돌렸을 때, 함께 버린 사진까지 하나도 되돌리지 않아야 한다", async () => {
    const { body } = await server.request("POST", "/photos/trash", {
      photo_ids: ["photo-01", "photo-02"],
      confirmed_count: 2,
    });
    await purging();

    expect(await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 2 })).toEqual(refused);
    expect(await count("photos", "deleted_at IS NOT NULL")).toBe(2);
  });

  it("같은 파일을 올리거나 기록하려 할 때, 이미 있는 사진이라고 답하지 않아야 한다", async () => {
    await trash(["photo-01"]);
    const { sha256, r2_key } = (await row("photo-01"))!;
    const { BUCKET } = await server.env();
    const original = (await BUCKET.head(r2_key))!;
    const record = {
      ...newPhoto,
      sha256,
      bytes: original.size,
      md5: createHash("md5").update("photo-01").digest("hex"),
    };
    expect((await server.request("POST", "/photos", record)).status).toBe(200);
    await purging();

    expect(await server.request("POST", "/uploads", { sha256, file_name: "a.heic" })).toEqual(refused);
    expect(await server.request("POST", "/photos", record)).toEqual(refused);
  });

  it("다 지운 뒤 같은 파일을 다시 올릴 때, 새 사진처럼 올릴 주소를 주어야 한다", async () => {
    await trash(["photo-01"]);
    const { sha256 } = (await row("photo-01"))!;
    await run();

    expect((await server.request("POST", "/uploads", { sha256, file_name: "a.heic" })).body).toEqual({
      status: "upload",
      uploads: { original: expect.any(Object), thumb_sm: expect.any(Object), thumb_lg: expect.any(Object) },
    });
  });
});

describe("사진 정보 정리", () => {
  const ids = ["photo-40", "photo-46"];

  it("사진을 가리키는 모든 곳을 정리하고, 다른 사진의 데이터와 변경 기록은 그대로여야 한다", async () => {
    await sql(`INSERT INTO faces VALUES ('face-1', 'photo-40', 'tag-mom', '{}', x'00'), ('face-2', 'photo-41', 'tag-mom', '{}', x'00')`);
    await sql(`INSERT INTO dismissed_suggestions VALUES ('large_video', 'photo-40', ''), ('large_video', 'photo-41', '')`);
    await sql(`INSERT INTO memos VALUES ('day', 'day', '2026-10-02', '날짜 메모', '')`);
    const move = { photos: [{ id: "photo-40", set: { favorite: true } }] };
    await server.request("PATCH", "/photos", move);
    await trash(ids);
    const tables = {
      folders: "cover_photo_id",
      memos: "target_id",
      links: "photo_id",
      photo_tags: "photo_id",
      faces: "photo_id",
      similar_members: "photo_id",
      similar_groups: "cover_photo_id",
      dismissed_suggestions: "target_id",
      photos: "id",
    };
    const others = async () =>
      Object.fromEntries(
        await Promise.all(
          Object.entries(tables).map(async ([table, column]) => [
            table,
            await count(table, `${column} IS NULL OR ${column} NOT IN ('photo-40', 'photo-46')`),
          ]),
        ),
      );
    const before = await others();
    expect((await run()).purged_photo_ids.sort()).toEqual(ids);

    for (const [table, column] of Object.entries(tables)) {
      expect(await count(table, `${column} IN ('photo-40', 'photo-46')`), table).toBe(0);
    }
    // 대표 사진이 없어진 폴더 둘과 묶음 하나는 남는다.
    expect(await others()).toEqual({ ...before, folders: before.folders + 2, similar_groups: 1 });
    expect(await count("photo_changes", "photo_id = 'photo-40'")).toBe(1);
  });

  it("인물 탭에서 숨긴 얼굴의 사진을 지웠을 때, 그 얼굴을 숨긴 기록도 없어지고 다른 얼굴과 사람의 기록은 남아야 한다", async () => {
    await sql(`INSERT INTO faces VALUES ('face-1', 'photo-40', NULL, '{}', x'00'), ('face-2', 'photo-41', NULL, '{}', x'00')`);
    await sql(`INSERT INTO dismissed_suggestions VALUES
      ('hidden_face', 'face-1', ''), ('hidden_face', 'face-2', ''), ('hidden_person', 'tag-mom', '')`);
    await trash(ids);
    expect((await run()).purged_photo_ids.sort()).toEqual(ids);

    const { results } = await (await server.env()).DB.prepare("SELECT kind, target_id FROM dismissed_suggestions ORDER BY target_id").all();
    expect(results).toEqual([
      { kind: "hidden_face", target_id: "face-2" },
      { kind: "hidden_person", target_id: "tag-mom" },
    ]);
  });

  it("묶음의 대표 사진이 없어졌을 때, 휴지통에 없는 남은 사진이 대표가 되고 사진이 하나도 없으면 묶음도 없어져야 한다", async () => {
    const { DB } = await server.env();
    const members = await DB.prepare("SELECT photo_id FROM similar_members ORDER BY photo_id").all<Json>();
    const all = members.results.map(({ photo_id }) => photo_id as string);
    const cover = () => DB.prepare("SELECT cover_photo_id FROM similar_groups").first("cover_photo_id");
    await sql("UPDATE similar_members SET distance = 0.5");
    await sql(`UPDATE similar_members SET distance = 0.1 WHERE photo_id IN ('${all[2]}', '${all[3]}')`);
    await trash(["photo-46"]);
    await trash([all.filter((id) => id !== "photo-46")[0]!], "2026-12-19T00:00:00Z");
    await run();
    const next = (await cover()) as string;
    expect(all).toContain(next);
    expect((await row(next))!.deleted_at).toBeNull();

    await trash(all.filter((id) => id !== "photo-46"));
    await run();
    expect([await count("similar_groups"), await count("similar_members")]).toEqual([0, 0]);
  });

  it("사진을 가리키는 외래 키가 새로 생겼을 때, 정리하는 문장을 더할 때까지 이 테스트가 실패해야 한다", async () => {
    const { DB } = await server.env();
    const { results } = await DB.prepare(
      `SELECT m.name || '.' || f."from" AS ref FROM sqlite_master m JOIN pragma_foreign_key_list(m.name) f
       WHERE m.type = 'table' AND f."table" = 'photos' ORDER BY ref`,
    ).all<{ ref: string }>();

    expect(results.map(({ ref }) => ref)).toEqual([
      "faces.photo_id",
      "folders.cover_photo_id",
      "links.photo_id",
      "photo_tags.photo_id",
      "similar_groups.cover_photo_id",
      "similar_members.photo_id",
    ]);
  });

  it("지워진 사진이 섞인 작업을 되돌렸을 때, 아무것도 바꾸지 않고 어떤 사진인지 알려야 한다", async () => {
    const photos = ["photo-01", "photo-02"].map((id) => ({ id, set: { favorite: true } }));
    const { body } = await server.request("PATCH", "/photos", { photos, confirmed_count: 2 });
    await trash(["photo-01"]);
    await run();

    expect(await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 2 })).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-01"] },
    });
    expect((await row("photo-02"))!.favorite).toBe(1);
  });
});

describe("변경 기록의 메모 글", () => {
  const changesOf = async (id: string) => {
    const { DB } = await server.env();
    const { results } = await DB.prepare("SELECT * FROM photo_changes WHERE photo_id = ? ORDER BY rowid").bind(id).all<Json>();
    return results;
  };
  const addMemo = async (photo_id: string, body: string) =>
    (await server.request("POST", "/memos", { photo_id, body })).body as { change_id: string; memos: Json[] };
  const memosOf = async (id: string) => {
    const { DB } = await server.env();
    return (await DB.prepare("SELECT * FROM memos WHERE target_id = ? ORDER BY rowid").bind(id).all<Json>()).results;
  };
  /** 모든 테이블의 모든 컬럼에서 글을 찾는다. 나중에 메모를 복사해 두는 테이블이 생겨도 걸린다. */
  const tablesWith = async (text: string) => {
    const { DB } = await server.env();
    const { results } = await DB.prepare(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'",
    ).all<{ name: string }>();
    const found = await Promise.all(
      results.map(async ({ name }) => {
        const rows = (await DB.prepare(`SELECT * FROM "${name}"`).all()).results;
        return JSON.stringify(rows).includes(text) ? [name] : [];
      }),
    );
    return found.flat().sort();
  };

  /** 추가, 수정, 되돌리기, 삭제를 거쳐 before와 after에 모두 글이 남은 사진. `글-번호`마다 다른 글이다. */
  async function writeMemos(id: string, text: string) {
    const added = (await addMemo(id, `${text}-1`)).memos.at(-1)!;
    const edited = await server.request("PATCH", `/memos/${added.id}`, { body: `${text}-2 "따옴표" \\ 🐶\n둘째 줄` });
    expect((await server.request("POST", `/changes/${edited.body.change_id}/undo`, {})).status).toBe(200);
    await server.request("PATCH", `/memos/${added.id}`, { body: `${text}-3` });
    await server.request("POST", `/memos/${added.id}/remove`, {});
    await addMemo(id, `${text}-4`);
  }

  it("메모를 쓰고 고치고 지운 사진을 완전히 지웠을 때, 글은 DB 어디에도 없고 다른 사진의 글과 나머지 기록은 그대로여야 한다", async () => {
    await writeMemos("photo-40", "지울글");
    await writeMemos("photo-41", "남길글");
    await server.request("POST", "/links", { photo_id: "photo-40", url: "https://a.example/", label: "링크 이름", app: null });
    const both = ["photo-40", "photo-41"];
    await server.request("PATCH", "/photo-tags", { photo_ids: both, add_tag_ids: ["tag-best"], confirmed_count: 2 });
    const edits = { taken_at_override: "2020-01-01T00:00:00Z", place_name: "제주" };
    await server.request("PATCH", "/photos", { photos: both.map((id) => ({ id, set: edits })), confirmed_count: 2 });
    expect(await tablesWith("지울글")).toEqual(["memos", "photo_changes"]);
    const before = { gone: await changesOf("photo-40"), kept: await changesOf("photo-41"), memos: await memosOf("photo-41") };
    await trash(["photo-40"]);
    expect((await run()).purged_photo_ids).toEqual(["photo-40"]);

    expect(await tablesWith("지울글")).toEqual([]);
    // 글만 빠지고 줄, 메모의 id와 시각, 없던 메모를 뜻하는 null, 링크와 태그와 날짜의 기록은 같다.
    const withoutBody = (json: string) => JSON.stringify(JSON.parse(json, (key, value) => (key === "body" ? undefined : value)));
    expect(before.gone).toHaveLength(8);
    expect(await changesOf("photo-40")).toEqual(
      before.gone.map((change) => ({
        ...change,
        before_json: withoutBody(change.before_json),
        after_json: withoutBody(change.after_json),
      })),
    );
    expect(await changesOf("photo-41")).toEqual(before.kept);
    expect(await memosOf("photo-41")).toEqual(before.memos);
  });

  it("같은 변경에 든 사진 중 한 장만 지웠을 때, 다른 사진의 글과 기록은 바뀌지 않아야 한다", async () => {
    const after = { shared: { body: "함께 쓴 글", updated_at: "2026-12-20T00:00:00Z" } };
    // 라우트는 메모를 한 장씩만 바꾼다. 여러 장을 한 번에 바꾸는 기록은 직접 넣는다.
    for (const id of ["photo-01", "photo-02"]) {
      await (await server.env()).DB.prepare("INSERT INTO photo_changes VALUES ('both', ?, 'edit', ?, ?, '2026-12-20T00:00:00Z', NULL)")
        .bind(id, '{"memos":{"shared":null},"favorite":0}', JSON.stringify({ memos: after, favorite: 1 }))
        .run();
    }
    const kept = await changesOf("photo-02");
    await trash(["photo-01"]);
    await run();

    expect(await changesOf("photo-02")).toEqual(kept);
    expect(await changesOf("photo-01")).toEqual([
      expect.objectContaining({
        before_json: '{"memos":{"shared":null},"favorite":0}',
        after_json: '{"memos":{"shared":{"updated_at":"2026-12-20T00:00:00Z"}},"favorite":1}',
      }),
    ]);
  });

  it("원본이 잠겨 지우지 못한 사진이 섞였을 때, 그 사진의 글은 남아 복구한 뒤 메모를 되돌릴 수 있어야 한다", async () => {
    const [before] = await memosOf("photo-40");
    const { body } = await server.request("PATCH", `/memos/${before!.id}`, { body: "고친 글" });
    await addMemo("photo-01", "지울글");
    await trash(["photo-01", "photo-40"]);
    const changes = await changesOf("photo-40");
    const [original] = await keysOf("photo-40");
    const result = await purgeTrash(await envWith(lockedBucket([original])), at(NOW));
    expect(result).toEqual({
      purged_photo_ids: ["photo-01"],
      failed: [{ photo_id: "photo-40", reason: "original_remains" }],
      live_videos: NO_VIDEOS,
    });

    expect(await tablesWith("지울글")).toEqual([]);
    expect(await changesOf("photo-40")).toEqual(changes);
    expect((await restore(["photo-40"])).status).toBe(200);
    expect((await server.request("POST", `/changes/${body.change_id}/undo`, {})).status).toBe(200);
    expect(await memosOf("photo-40")).toEqual([before]);
  });

  it("원본이 지워졌는지 확인하지 못했을 때, 글을 남기고 다 지운 다음 실행에서 없애야 한다", async () => {
    await addMemo("photo-01", "지울글");
    await trash(["photo-01"]);
    const env = await envWith(() => ({
      head: async () => {
        throw new Error("R2에 닿지 않음");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "unconfirmed" }]);
    expect(await tablesWith("지울글")).toEqual(["memos", "photo_changes"]);
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
    expect(await tablesWith("지울글")).toEqual([]);
  });

  it("사진 행을 지우는 마지막 문장이 실패했을 때, 글도 사진 정보도 지워지지 않아야 한다", async () => {
    await addMemo("photo-01", "지울글");
    await trash(["photo-01"]);
    await sql("CREATE TABLE later (photo_id TEXT REFERENCES photos (id))");
    await sql("INSERT INTO later VALUES ('photo-01')");
    const before = [await changesOf("photo-01"), await memosOf("photo-01")];

    expect((await run()).failed).toEqual([{ photo_id: "photo-01", reason: "record_failed" }]);
    expect([await changesOf("photo-01"), await memosOf("photo-01")]).toEqual(before);
  });

  it("파일을 지운 뒤 다른 실행이 사진을 넘겨받았을 때, 글을 넘겨받은 실행이 지우도록 남겨야 한다", async () => {
    await addMemo("photo-01", "지울글");
    await trash(["photo-01"]);
    const before = await changesOf("photo-01");
    const env = await envWith(() => ({}), (real) => ({
      batch: async (statements: D1PreparedStatement[]) => {
        await sql("UPDATE photos SET purge_run_id = 'next' WHERE id = 'photo-01'");
        return real.batch(statements);
      },
    }));

    expect((await purgeTrash(env, at(NOW))).purged_photo_ids).toEqual([]);
    expect(await changesOf("photo-01")).toEqual(before);
  });

  it("글을 지운 기록을 되돌리려 할 때, 글 없는 메모를 만들지 않고 거절해야 한다", async () => {
    const { change_id } = await addMemo("photo-01", "지울글");
    await trash(["photo-01"]);
    await run();

    expect(await server.request("POST", `/changes/${change_id}/undo`, {})).toEqual({
      status: 409,
      body: { error: "changed_later", photo_ids: ["photo-01"] },
    });
    expect(await memosOf("photo-01")).toEqual([]);
  });
});

describe("라이브 포토의 영상", () => {
  const videoSha = createHash("sha256").update("영상").digest("hex");
  const VIDEO = `live/${videoSha}.mov`;

  /** 목데이터 사진을 라이브 포토로 바꾸고 영상을 로컬 R2에 넣는다. */
  async function makeLive(ids: string[], key = VIDEO) {
    const { BUCKET } = await server.env();
    await BUCKET.put(key, "영상");
    for (const id of ids) await sql(`UPDATE photos SET kind = 'live', live_video_key = '${key}' WHERE id = '${id}'`);
  }

  it("라이브 포토를 비웠을 때, 원본, 썸네일, 영상이 모두 지워지고 휴지통 밖의 사진 파일은 남아야 한다", async () => {
    await makeLive(["photo-01"]);
    await trash(["photo-01"]);
    // 휴지통 밖의 사진. 파일을 넣고 바로 꺼낸다.
    await trash(["photo-02"]);
    await sql("UPDATE photos SET deleted_at = NULL WHERE id = 'photo-02'");
    const keys = await keysOf("photo-01");

    expect(await run()).toEqual({ purged_photo_ids: ["photo-01"], failed: [], live_videos: NO_VIDEOS });
    expect(await stored([...keys, VIDEO])).toEqual([false, false, false, false]);
    expect(await stored(await keysOf("photo-02"))).toEqual([true, true, true]);
  });

  it.each([
    ["휴지통 밖", null],
    ["휴지통에 있지만 30일이 안 됨", "2026-12-19T00:00:00Z"],
  ])("같은 영상을 다른 사진(%s)이 쓰고 있을 때, 영상은 남기고 그 사진까지 지운 뒤에 지워야 한다", async (_, deletedAt) => {
    await makeLive(["photo-01", "photo-02"]);
    await trash(["photo-01"]);
    await trash(["photo-02"], deletedAt);

    expect((await run()).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored([VIDEO, ...(await keysOf("photo-02"))])).toEqual([true, true, true, true]);

    await trash(["photo-02"]);
    expect((await run()).purged_photo_ids).toEqual(["photo-02"]);
    expect(await stored([VIDEO])).toEqual([false]);
  });

  it("영상과 같은 내용의 동영상 사진이 있을 때, 라이브 포토를 비워도 그 동영상의 원본은 남아야 한다", async () => {
    await makeLive(["photo-01"]);
    await sql(`UPDATE photos SET sha256 = '${videoSha}', r2_key = 'originals/${videoSha}.mov', kind = 'video' WHERE id = 'photo-02'`);
    await trash(["photo-02"]);
    await sql("UPDATE photos SET deleted_at = NULL WHERE id = 'photo-02'");
    await trash(["photo-01"]);

    expect((await run()).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored([VIDEO, `originals/${videoSha}.mov`])).toEqual([false, true]);
  });

  it("원본이 잠겨 지우지 못했을 때, 복구할 수 있는 사진이므로 영상도 남아야 한다", async () => {
    await makeLive(["photo-01"]);
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const result = await purgeTrash(await envWith(lockedBucket([keys[0]])), at(NOW));

    expect(result.failed).toEqual([{ photo_id: "photo-01", reason: "original_remains" }]);
    expect(await stored([...keys, VIDEO])).toEqual([true, true, true, true]);
  });

  it("원본 지우기의 결과를 모를 때, 썸네일과 영상은 지우지 않고 표시를 남겨야 한다", async () => {
    await makeLive(["photo-01"]);
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const requested: string[] = [];
    const env = await envWith(() => ({
      delete: async (key: string | string[]) => {
        requested.push(...[key].flat());
        throw new Error("Network connection lost.");
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "unconfirmed" }]);
    expect(requested).toEqual([keys[0]]);
    expect(await stored([...keys, VIDEO])).toEqual([true, true, true, true]);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");
  });

  it("원본을 지운 뒤 썸네일과 영상 지우기의 결과를 모를 때, 표시를 남기고 다음 실행이 이어서 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const env = await envWith((real) => ({
      delete: async (key: string | string[]) => {
        if (Array.isArray(key)) throw new Error("Network connection lost.");
        await real.delete(key);
      },
    }));

    expect((await purgeTrash(env, at(NOW))).failed).toEqual([{ photo_id: "photo-01", reason: "thumbs_remain" }]);
    expect(await stored([...keys, VIDEO])).toEqual([false, true, true, true]);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored([...keys, VIDEO])).toEqual([false, false, false, false]);
  });

  it("영상만 잠겨 있을 때, 원본이 이미 없으므로 표시를 남기고 다음 실행이 이어서 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await trash(["photo-01"]);
    const keys = await keysOf("photo-01");
    const result = await purgeTrash(await envWith(lockedBucket([VIDEO])), at(NOW));

    expect(result.failed).toEqual([{ photo_id: "photo-01", reason: "thumbs_remain" }]);
    expect(await stored([keys[0], VIDEO])).toEqual([false, true]);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");
    expect((await run(NOW + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored([...keys, VIDEO])).toEqual([false, false, false, false]);
  });

  it("같은 영상을 쓰는 두 사진을 한 실행에서 지울 때, 서로를 남은 사진으로 보고 영상을 지우지 않아야 한다", async () => {
    // 한쪽이 실패해 복구될 수 있어서다. 영상은 R2에 남고 가리키는 사진이 없게 된다(README "라이브 포토의 영상").
    await makeLive(["photo-01", "photo-02"]);
    await trash(["photo-01", "photo-02"]);

    expect((await run()).purged_photo_ids.sort()).toEqual(["photo-01", "photo-02"]);
    expect(await stored([VIDEO])).toEqual([true]);
  });
});

describe("GET /photos/trash", () => {
  it("휴지통을 열었을 때, 최근에 버린 사진부터 비우기 상태와 함께 나와야 한다", async () => {
    await trash(["photo-01"], "2026-12-01T00:00:00Z");
    await trash(["photo-02"], "2026-12-10T00:00:00Z");
    await sql("UPDATE photos SET purge_requested_at = '2026-12-11T00:00:00Z', purge_error = 'original_remains' WHERE id = 'photo-01'");
    const { body } = await server.request("GET", "/photos/trash");
    // 한 장 읽기에는 없고 목록에만 있는 칸까지 맞춘다.
    const state = {
      exif_json: undefined,
      edit_save_id: undefined,
      trash_folder_id: null,
      purge_requested_at: null,
      purge_after: null,
      purge_error: null,
      purging: false,
    };

    expect(body.items).toEqual([
      { ...(await server.request("GET", "/photos/photo-02")).body, ...state },
      {
        ...(await server.request("GET", "/photos/photo-01")).body,
        ...state,
        purge_requested_at: "2026-12-11T00:00:00Z",
        purge_after: "2026-12-12T00:00:00Z",
        purge_error: "original_remains",
      },
    ]);
  });
});

describe("POST /photos/purge", () => {
  const JUST_NOW = new Date().toISOString();

  it("장 수를 확인하고 처음 요청했을 때, 요청만 남기고 아무것도 지우지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"], JUST_NOW);
    const keys = await keysOf("photo-01");

    expect(await empty(["photo-01", "photo-02"], 2)).toEqual({ status: 200, body: requested(2) });
    expect(await stored(keys)).toEqual([true, true, true]);
    expect(await count("photos", "purge_requested_at IS NOT NULL AND purge_run_id IS NULL")).toBe(2);
    expect(await count("purge_log")).toBe(0);
    // 기다리는 동안 다시 보내도 요청 시각은 그대로고 지우지 않는다.
    const requestedAt = (await row("photo-01"))!.purge_requested_at;
    expect((await empty(["photo-01", "photo-02"], 2)).body).toEqual({ ...requested(2), requested_count: 0 });
    expect((await row("photo-01"))!.purge_requested_at).toBe(requestedAt);
    expect(await stored(keys)).toEqual([true, true, true]);
  });

  it("요청한 지 24시간이 지나 다시 보냈을 때, 30일이 안 된 사진도 지우고 고르지 않은 사진은 남겨야 한다", async () => {
    await trash(["photo-01", "photo-02", "photo-03"], JUST_NOW);
    await trash(["photo-04"]);
    const keys = await keysOf("photo-01");
    await empty(["photo-01", "photo-02"], 2);
    await waited(["photo-01", "photo-02"]);
    const { status, body } = await empty(["photo-01", "photo-02"], 2);

    expect(status).toBe(200);
    expect(body).toEqual({ purged_photo_ids: expect.any(Array), failed: [], ...DUE, not_attempted_count: 0 });
    expect(body.purged_photo_ids.sort()).toEqual(["photo-01", "photo-02"]);
    expect(await stored(keys)).toEqual([false, false, false]);
    // 확인한 뒤에 들어온 사진과 같다. 30일이 지난 사진이어도 이 요청으로는 지우지 않는다.
    expect((await server.request("GET", "/photos/trash")).body.items.map(({ id }: Json) => id)).toEqual(["photo-03", "photo-04"]);
    expect(await count("purge_log", "requested_at IS NOT NULL")).toBe(2);
  });

  it.each([
    [["photo-01"], undefined],
    [["photo-01"], 0],
    [["photo-01"], 2],
    [["photo-01", "photo-02"], undefined],
    [["photo-01", "photo-02"], 1],
    [["photo-01", "photo-02"], 3],
  ])("%j인데 확인한 장 수가 %s일 때, 아무것도 지우지 않고 실제 장 수를 알려야 한다", async (ids, confirmed) => {
    await trash(["photo-01", "photo-02"], JUST_NOW);

    expect(await empty(ids, confirmed)).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: ids.length },
    });
    expect(await count("photos", "purge_requested_at IS NULL AND purge_run_id IS NULL")).toBe(60);
  });

  it("그사이 복구했거나 없는 사진이 섞였을 때, 아무것도 지우지 않고 어떤 사진인지 알려야 한다", async () => {
    await trash(["photo-01"], JUST_NOW);

    expect(await empty(["photo-01", "photo-02"], 2)).toEqual({
      status: 409,
      body: { error: "not_in_trash", photo_ids: ["photo-02"] },
    });
    expect((await empty(["photo-01", "photo-02"], 1)).status).toBe(409);
    expect(await empty(["photo-01", "none"], 2)).toEqual({
      status: 404,
      body: { error: "photo_not_found", photo_ids: ["none"] },
    });
    expect(await count("photos", "purge_requested_at IS NULL")).toBe(60);
  });

  it("복구했다가 다시 버린 사진에 예전 요청이 늦게 도착했을 때, 함께 고른 사진까지 아무것도 지우지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"], "2026-12-18T00:00:00Z");
    const photos = await seenNow(["photo-01", "photo-02"]);
    expect((await restore(["photo-01"])).status).toBe(200);
    await server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] });

    expect(await server.request("POST", "/photos/purge", { photos, confirmed_count: 2 })).toEqual({
      status: 409,
      body: { error: "trashed_again", photo_ids: ["photo-01"] },
    });
    expect(await count("photos", "purge_requested_at IS NULL AND purge_run_id IS NULL")).toBe(60);
  });

  it.each(["2026-12-18T00:00:00.000Z", "2026-12-18T09:00:00+09:00"])("같은 시각을 %s로 적어 보냈을 때, 같은 것으로 보고 지워야 한다", async (deleted_at) => {
    await trash(["photo-01"], "2026-12-18T00:00:00Z");
    await waited(["photo-01"]);
    const request = { photos: [{ id: "photo-01", deleted_at }], confirmed_count: 1 };

    expect((await server.request("POST", "/photos/purge", request)).body.purged_photo_ids).toEqual(["photo-01"]);
  });

  it("버린 시각이 없거나 시각이 아니거나 같은 사진이 두 번 왔을 때, 400으로 거절해야 한다", async () => {
    await trash(["photo-01"], "2026-12-18T00:00:00Z");
    const good = { id: "photo-01", deleted_at: "2026-12-18T00:00:00Z" };

    for (const photos of [[{ id: "photo-01" }], [{ ...good, deleted_at: "2026" }], [good, good], []]) {
      expect((await server.request("POST", "/photos/purge", { photos, confirmed_count: photos.length })).status).toBe(400);
    }
    expect((await row("photo-01"))!.purge_requested_at).toBeNull();
  });

  it("장 수를 확인한 직후에 복구가 끼어들었을 때, 복구한 사진도 나머지도 지우지 않아야 한다", async () => {
    await trash(["photo-01", "photo-02"], JUST_NOW);
    const env = await envWith(() => ({}), (real) => ({
      batch: async (statements: D1PreparedStatement[]) => {
        await restore(["photo-01"]);
        return real.batch(statements);
      },
    }));

    await expect(emptyTrash(env, await seenNow(["photo-01", "photo-02"]), 2)).rejects.toMatchObject({ code: "not_in_trash" });
    expect(await count("photos", "purge_requested_at IS NOT NULL")).toBe(0);
  });

  it("버킷이 잠겨 있을 때, 요청이 남아 잠금이 풀린 뒤의 정기 실행이 30일을 기다리지 않고 지워야 한다", async () => {
    await trash(["photo-01"], "2026-12-19T00:00:00Z");
    const [original] = await keysOf("photo-01");
    const locked = await envWith(lockedBucket([original]));
    await emptyTrash(locked, await seenNow(["photo-01"]), 1);
    await waited(["photo-01"]);

    expect(await emptyTrash(locked, await seenNow(["photo-01"]), 1)).toEqual({
      purged_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "original_remains" }],
      ...DUE,
      not_attempted_count: 0,
    });
    await emptyTrash(locked, await seenNow(["photo-01"]), 1);
    expect((await row("photo-01"))!.purge_requested_at).toBe(WAITED);

    expect((await run()).purged_photo_ids).toEqual(["photo-01"]);
  });

  it("지우기 요청의 결과를 모를 때, unconfirmed로 답하고 바로 다시 비워도 1시간 동안은 맡지 않으며 그 뒤 정기 실행이 지워야 한다", async () => {
    await trash(["photo-01"], "2026-12-19T00:00:00Z");
    const keys = await keysOf("photo-01");
    const unknown = await envWith(() => ({ delete: async () => Promise.reject(new Error("Network connection lost.")) }));
    await empty(["photo-01"], 1);
    await waited(["photo-01"]);

    expect(await emptyTrash(unknown, await seenNow(["photo-01"]), 1)).toEqual({
      purged_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "unconfirmed" }],
      ...DUE,
      not_attempted_count: 0,
    });
    expect((await empty(["photo-01"], 1)).body).toEqual({ purged_photo_ids: [], failed: [], ...DUE, not_attempted_count: 1 });
    expect(await stored(keys)).toEqual([true, true, true]);
    expect((await restore(["photo-01"])).body.error).toBe("photo_purging");

    expect((await run(Date.now() + 2 * HOUR)).purged_photo_ids).toEqual(["photo-01"]);
    expect(await stored(keys)).toEqual([false, false, false]);
  });

  it("잠금이 풀리기 전에 복구했을 때, 비우기 요청도 취소되어 다시 버리면 30일을 새로 세어야 한다", async () => {
    const { body } = await server.request("POST", "/photos/trash", { photo_ids: ["photo-01", "photo-02"], confirmed_count: 2 });
    const originals = await Promise.all(["photo-01", "photo-02"].map(async (id) => (await keysOf(id))[0]));
    const { BUCKET } = await server.env();
    for (const key of originals) await BUCKET.put(key, "원본");
    await empty(["photo-01", "photo-02"], 2);
    await waited(["photo-01", "photo-02"]);
    await emptyTrash(await envWith(lockedBucket(originals)), await seenNow(["photo-01", "photo-02"]), 2);
    expect(await count("photos", "purge_requested_at IS NOT NULL AND purge_error IS NOT NULL")).toBe(2);

    // 복구하는 두 길 모두 요청을 취소한다.
    expect((await server.request("POST", `/changes/${body.change_id}/undo`, { confirmed_count: 2 })).status).toBe(200);
    expect(await count("photos", "purge_requested_at IS NOT NULL OR purge_error IS NOT NULL")).toBe(0);
    await trash(["photo-01"], JUST_NOW);
    await sql("UPDATE photos SET purge_requested_at = '2026-12-20T00:00:00Z' WHERE id = 'photo-01'");
    const restored = await restore(["photo-01"]);
    // 복구를 되돌려 다시 휴지통에 들어가도 취소한 요청은 살아나지 않는다.
    await server.request("POST", `/changes/${restored.body.change_id}/undo`, {});
    expect(await row("photo-01")).toMatchObject({ deleted_at: expect.any(String), purge_requested_at: null });
    expect((await run(Date.now())).purged_photo_ids).toEqual([]);
  });

  it("휴지통 밖의 값을 바꿨을 때, 비우기 요청은 그대로 남아야 한다", async () => {
    await trash(["photo-01"], JUST_NOW);
    await sql("UPDATE photos SET purge_requested_at = '2026-12-20T00:00:00Z' WHERE id = 'photo-01'");
    await server.request("PATCH", "/photos", { photos: [{ id: "photo-01", set: { favorite: true } }] });

    expect((await row("photo-01"))!.purge_requested_at).toBe("2026-12-20T00:00:00Z");
  });

  it("같은 비우기 요청이 동시에 두 번 왔을 때, 한 장은 한 번만 지워져야 한다", async () => {
    const ids = ["photo-01", "photo-02"];
    await trash(ids, JUST_NOW);
    await empty(ids, 2);
    await waited(ids);
    const responses = await Promise.all([empty(ids, 2), empty(ids, 2)]);

    expect(responses.flatMap(({ body }) => body.purged_photo_ids ?? []).sort()).toEqual(ids);
    expect(await count("purge_log")).toBe(2);
  });

  describe("버린 지 30일이 지난 사진", () => {
    const empty30 = async (ids: string[], time: number) =>
      emptyTrash(await server.env(), await seenNow(ids), ids.length, at(time));

    it("처음 비우기를 요청했을 때, 바로 지우지 않고 기다린다고 답해야 한다", async () => {
      await trash(["photo-01"]);
      const keys = await keysOf("photo-01");

      expect(await empty30(["photo-01"], NOW)).toEqual(requested(1));
      expect(await stored(keys)).toEqual([true, true, true]);
      expect(await count("purge_log")).toBe(0);
    });

    it("24시간 안에 복구했을 때, 요청이 취소되어 그 뒤의 비우기와 정기 실행이 지우지 않아야 한다", async () => {
      await trash(["photo-01"]);
      const keys = await keysOf("photo-01");
      await empty30(["photo-01"], NOW);
      expect((await restore(["photo-01"])).status).toBe(200);

      expect(await row("photo-01")).toMatchObject({ deleted_at: null, purge_requested_at: null });
      expect((await run(NOW + DAY + 1000)).purged_photo_ids).toEqual([]);
      expect(await stored(keys)).toEqual([true, true, true]);
    });

    it("요청한 지 24시간이 지나 다시 보냈을 때, 정확히 24시간에는 기다리고 그 뒤에 지워야 한다", async () => {
      await trash(["photo-01"]);
      const keys = await keysOf("photo-01");
      await empty30(["photo-01"], NOW);

      expect(await empty30(["photo-01"], NOW + DAY)).toEqual({ ...requested(1), requested_count: 0 });
      expect(await stored(keys)).toEqual([true, true, true]);
      expect(await empty30(["photo-01"], NOW + DAY + 1000)).toEqual({
        purged_photo_ids: ["photo-01"],
        failed: [],
        ...DUE,
        not_attempted_count: 0,
      });
      expect(await stored(keys)).toEqual([false, false, false]);
    });

    it("요청한 사진에 정기 실행이 먼저 돌았을 때, 24시간을 채운 뒤에 지우고 요청하지 않은 사진은 전처럼 지워야 한다", async () => {
      await trash(["photo-01", "photo-02"]);
      await empty30(["photo-01"], NOW);

      expect((await run(NOW + 23 * HOUR)).purged_photo_ids).toEqual(["photo-02"]);
      expect((await run(NOW + DAY)).purged_photo_ids).toEqual([]);
      expect((await row("photo-01"))?.id).toBe("photo-01");
      expect((await run(NOW + DAY + 1000)).purged_photo_ids).toEqual(["photo-01"]);
    });
  });

  it("요청한 지 정확히 24시간일 때는 아직 지우지 않고, 1초가 더 지나면 지워야 한다", async () => {
    await trash(["photo-01"], JUST_NOW);
    const env = await server.env();
    const seen = await seenNow(["photo-01"]);
    await emptyTrash(env, seen, 1, at(NOW));

    expect(await emptyTrash(env, seen, 1, at(NOW + DAY))).toMatchObject({ purged_photo_ids: [], waiting_count: 1 });
    // 정기 실행도 같은 기한을 본다. 요청이 있다고 바로 지우지 않는다.
    expect((await run(NOW + DAY)).purged_photo_ids).toEqual([]);
    expect(await emptyTrash(env, seen, 1, at(NOW + DAY + 1000))).toMatchObject({ purged_photo_ids: ["photo-01"], waiting_count: 0 });
  });

  it("기다리는 동안 되살렸다가 다시 버리고 요청했을 때, 24시간을 처음부터 다시 기다려야 한다", async () => {
    await trash(["photo-01"], JUST_NOW);
    const env = await server.env();
    await emptyTrash(env, await seenNow(["photo-01"]), 1, at(NOW));
    expect((await restore(["photo-01"])).status).toBe(200);
    expect((await row("photo-01"))!.purge_requested_at).toBeNull();
    await trash(["photo-01"], JUST_NOW);

    expect(await emptyTrash(env, await seenNow(["photo-01"]), 1, at(NOW + DAY + HOUR))).toMatchObject({
      purged_photo_ids: [],
      requested_count: 1,
      waiting_count: 1,
    });
    expect(await stored(await keysOf("photo-01"))).toEqual([true, true, true]);
  });

  describe("요청 알림", () => {
    const PHONE = "11111111-1111-4111-8111-111111111111";
    const PAD = "22222222-2222-4222-8222-222222222222";
    const addDevice = (id: string, on: 0 | 1) =>
      sql(
        `INSERT INTO devices (id, apns_token, apns_env, notify_backup, notify_blog_waiting, updated_at)
         VALUES ('${id}', '${id.replaceAll("-", "").padEnd(64, "0")}', 'sandbox', ${on}, ${on}, '2026-12-01T00:00:00Z')`,
      );
    const fakeSender = (answer: (device: PushDevice) => Promise<"sent" | "unregistered"> = async () => "sent") => {
      const sent: { device: string; notification: Notification }[] = [];
      const sender: PushSender = {
        send: async (device, notification) => {
          sent.push({ device: device.id, notification });
          return answer(device);
        },
      };
      return { sender, sent };
    };
    const sends = async () =>
      (await (await server.env()).DB.prepare("SELECT kind, sent_at, photo_count FROM notification_sends").all()).results;

    it("처음 요청했을 때, 알림 설정을 끈 기기까지 모든 기기에 장 수를 알리고 보낸 기록을 남겨야 한다", async () => {
      await trash(["photo-01", "photo-02"], JUST_NOW);
      await addDevice(PHONE, 1);
      await addDevice(PAD, 0);
      const { sender, sent } = fakeSender();
      const result = await emptyTrash(await server.env(), await seenNow(["photo-01", "photo-02"]), 2, { sender, ...at(NOW) });

      expect(result).toMatchObject({ requested_count: 2, notified_device_count: 2 });
      expect(sent.map(({ device }) => device)).toEqual([PHONE, PAD]);
      expect(sent[0]!.notification).toEqual({
        kind: "purge_requested",
        title: "24시간 뒤 사진 2장을 완전히 지워요",
        body: "내가 한 게 아니면 휴지통에서 되살려 주세요",
        photo_count: 2,
      });
      expect(await sends()).toEqual([{ kind: "purge_requested", sent_at: "2026-12-20T00:00:00Z", photo_count: 2 }]);
    });

    it("이미 요청한 사진만 다시 보냈을 때는 알리지 않고, 새 사진이 섞이면 새로 요청한 장 수만 알려야 한다", async () => {
      await trash(["photo-01", "photo-02"], JUST_NOW);
      await addDevice(PHONE, 1);
      const { sender, sent } = fakeSender();
      const env = await server.env();
      await emptyTrash(env, await seenNow(["photo-01"]), 1, { sender, ...at(NOW) });
      await emptyTrash(env, await seenNow(["photo-01"]), 1, { sender, ...at(NOW + HOUR) });
      expect(sent).toHaveLength(1);

      await emptyTrash(env, await seenNow(["photo-01", "photo-02"]), 2, { sender, ...at(NOW + HOUR) });
      expect(sent.map(({ notification }) => notification.photo_count)).toEqual([1, 1]);
    });

    it("장 수 확인이 틀렸을 때, 알리지 않아야 한다", async () => {
      await trash(["photo-01"], JUST_NOW);
      await addDevice(PHONE, 1);
      const { sender, sent } = fakeSender();

      await expect(emptyTrash(await server.env(), await seenNow(["photo-01"]), 2, { sender })).rejects.toMatchObject({ code: "confirmation_required" });
      expect(sent).toEqual([]);
    });

    it("알림을 보내지 못했을 때, 요청은 남고 응답은 알린 기기가 0이어야 한다", async () => {
      await trash(["photo-01"], JUST_NOW);
      await addDevice(PHONE, 1);
      const { sender } = fakeSender(async () => Promise.reject(new Error("APNs 503 unknown")));
      const result = await emptyTrash(await server.env(), await seenNow(["photo-01"]), 1, { sender });

      expect(result).toMatchObject({ requested_count: 1, waiting_count: 1, notified_device_count: 0 });
      expect((await row("photo-01"))!.purge_requested_at).not.toBeNull();
      expect(await sends()).toEqual([]);
    });

    it("더는 받을 수 없는 기기였을 때, 그 기기를 없애고 나머지에는 보내야 한다", async () => {
      await trash(["photo-01"], JUST_NOW);
      await addDevice(PHONE, 1);
      await addDevice(PAD, 1);
      const { sender } = fakeSender(async ({ id }) => (id === PHONE ? "unregistered" : "sent"));
      const result = await emptyTrash(await server.env(), await seenNow(["photo-01"]), 1, { sender });

      expect(result.notified_device_count).toBe(1);
      expect(await count("devices")).toBe(1);
    });

    it("등록된 기기가 없을 때, 요청은 남기고 보내지 않아야 한다", async () => {
      await trash(["photo-01"], JUST_NOW);
      const { sender, sent } = fakeSender();

      expect(await emptyTrash(await server.env(), await seenNow(["photo-01"]), 1, { sender })).toMatchObject({ requested_count: 1, notified_device_count: 0 });
      expect(sent).toEqual([]);
    });
  });

  it("세션 없이 localhost가 아닌 주소로 왔을 때, 아무것도 지우지 않고 거절해야 한다", async () => {
    await trash(["photo-01"], JUST_NOW);
    const request = new Request("https://chaenpics.example/photos/purge", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ photos: await seenNow(["photo-01"]), confirmed_count: 1 }),
    });

    expect((await worker.fetch(request, await server.env())).status).toBe(401);
    expect((await row("photo-01"))!.purge_requested_at).toBeNull();
  });
});

const newPhoto = {
  folder_id: "folder-inbox",
  mime: "image/heic",
  width: 1,
  height: 1,
  duration_ms: null,
  kind: "photo",
  favorite: false,
  film_stock: null,
  roll_no: null,
  taken_at_original: "2026-12-19T15:30:00Z",
  taken_at_override: null,
  tz_offset: 540,
  lat: null,
  lng: null,
  location_override: null,
  place_name: null,
  source: "photo_library",
  source_asset_id: null,
  file_name: "a.heic",
  exif_json: null,
};
