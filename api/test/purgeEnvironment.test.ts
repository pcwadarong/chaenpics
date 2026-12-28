import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError } from "../src/errors.ts";
import worker from "../src/index.ts";
import { emptyTrash, purgeTrash } from "../src/jobs/purgeTrash.ts";
import { ENVIRONMENT_KEY, type Env } from "../src/env.ts";
import { useServer, type Json } from "./server.ts";

/**
 * 휴지통 비우기가 버킷과 DB의 환경 이름을 견주는지. 다른 환경의 버킷에 묶이면 같은 키의 진짜 원본을 지울 수 있다.
 * 멈춘 실행은 R2에 지우기를 한 번도 보내지 않고, 사진의 purge 칸과 `purge_log`를 하나도 바꾸지 않아야 한다.
 * 시험 서버는 로컬 설정(`LOCAL_DEV` = "1")이라 Worker가 아는 환경은 local이다. 두 쪽은 server.ts가 local로 적어 둔다.
 */
const server = useServer();

let errors: string[];
beforeEach(() => {
  errors = [];
  vi.spyOn(console, "error").mockImplementation((...args: unknown[]) => void errors.push(args.map(String).join(" ")));
});
afterEach(() => void vi.restoreAllMocks());

const NOW = Date.parse("2026-12-20T00:00:00Z");
const HOUR = 60 * 60 * 1000;
const LONG_AGO = "2026-01-01T00:00:00Z";
const STOPPED = { status: 503, body: { error: "environment_unverified" } };

const sql = async (text: string, ...values: unknown[]) => (await server.env()).DB.prepare(text).bind(...values).run();
const row = async (id: string) =>
  (await server.env()).DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>();

/** 사진마다 지우기와 관련된 칸 전부. 멈춘 실행 앞뒤로 같아야 한다. */
async function purgeState() {
  const { DB } = await server.env();
  const photos = await DB.prepare(
    `SELECT id, deleted_at, purge_requested_at, purge_run_id, purge_attempted_at, purge_error, purge_erasing_at,
       live_video_key, live_video_off_at FROM photos ORDER BY id`,
  ).all();
  const log = await DB.prepare("SELECT * FROM purge_log ORDER BY photo_id").all();
  return { photos: photos.results, log: log.results };
}

/** 원본과 썸네일을 R2에 넣고 휴지통에 넣는다. 버린 지 30일이 넘었다. */
async function trash(ids: string[]) {
  const { DB, BUCKET } = await server.env();
  for (const id of ids) {
    for (const key of await keysOf(id)) await BUCKET.put(key, id);
    await DB.prepare("UPDATE photos SET deleted_at = ? WHERE id = ?").bind(LONG_AGO, id).run();
  }
}
/** 손으로 누른 비우기가 지울 수 있게, 요청한 지 24시간이 지난 것으로 둔다. 정기 실행도 이 사진을 지운다. */
const requestedLongAgo = (id: string) => sql("UPDATE photos SET purge_requested_at = ? WHERE id = ?", LONG_AGO, id);
const keysOf = async (id: string) => {
  const photo = (await row(id))!;
  return [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key] as string[];
};
const stored = async (keys: string[]) => {
  const { BUCKET } = await server.env();
  return Promise.all(keys.map(async (key) => (await BUCKET.head(key)) !== null));
};

/** 두 쪽의 환경 이름을 바꾼다. null이면 없앤다. DB 표는 고칠 수 없어서 줄을 없애고 새로 넣는다. */
async function label({ db, bucket }: { db?: string | null; bucket?: string | null }) {
  const { DB, BUCKET } = await server.env();
  if (db !== undefined) {
    await DB.prepare("DELETE FROM environment").run();
    if (db !== null) await DB.prepare("INSERT INTO environment (id, name) VALUES (1, ?)").bind(db).run();
  }
  if (bucket !== undefined) {
    await BUCKET.delete(ENVIRONMENT_KEY);
    if (bucket !== null) await BUCKET.put(ENVIRONMENT_KEY, bucket);
  }
}

/** 실제 로컬 서버의 env에 지우기 요청을 세는 버킷을 단다. `bucket`, `db`로 일부 응답을 바꾼다. */
async function countingEnv({
  bucket = () => ({}),
  db = () => ({}),
  vars = {},
}: { bucket?: (real: R2Bucket) => Json; db?: (real: D1Database) => Json; vars?: Partial<Env> } = {}) {
  const env = await server.env();
  const deletes: unknown[] = [];
  const counted: Env = {
    ...env,
    ...vars,
    DB: { prepare: (text: string) => env.DB.prepare(text), batch: (s: D1PreparedStatement[]) => env.DB.batch(s), ...db(env.DB) } as D1Database,
    BUCKET: {
      get: (key: string) => env.BUCKET.get(key),
      head: (key: string) => env.BUCKET.head(key),
      list: (options: R2ListOptions) => env.BUCKET.list(options),
      delete: (keys: string | string[]) => (deletes.push(keys), env.BUCKET.delete(keys)),
      ...bucket(env.BUCKET),
    } as unknown as R2Bucket,
  };
  return { env: counted, deletes };
}

/** 두 길. 정기 실행은 30일이 지난 사진을, "비우기"는 고른 사진을 지운다. 둘 다 photo-40을 지우려 한다. */
const PATHS = {
  정기실행: (env: Env) => purgeTrash(env, { clock: () => NOW }),
  지금비우기: async (env: Env) => emptyTrash(env, [{ id: "photo-40", deleted_at: LONG_AGO }], 1),
} as const;

/** 멈췄는지 본다. 503 `environment_unverified`를 던지고, 지우기를 보내지 않고, 사진도 기록도 그대로다. */
async function expectStopped(run: () => Promise<unknown>, deletes: unknown[], keys: string[]) {
  const before = await purgeState();
  const error = await run().then(() => undefined, (thrown: unknown) => thrown);
  expect(error).toBeInstanceOf(ApiError);
  expect([(error as ApiError).status, (error as ApiError).code]).toEqual([503, "environment_unverified"]);
  expect(deletes).toEqual([]);
  expect(await purgeState()).toEqual(before);
  expect(await stored(keys)).toEqual([true, true, true]);
}

describe("환경 이름이 맞을 때", () => {
  it.each(Object.keys(PATHS) as (keyof typeof PATHS)[])("%s는 사진을 지워야 한다", async (path) => {
    await trash(["photo-40"]);
    // 손으로 누른 비우기는 버린 지 30일이 지난 사진도 요청한 지 24시간이 지나야 지운다.
    if (path === "지금비우기") await requestedLongAgo("photo-40");
    const keys = await keysOf("photo-40");
    const { env, deletes } = await countingEnv();

    expect((await PATHS[path](env)).purged_photo_ids).toEqual(["photo-40"]);
    expect(deletes.length).toBeGreaterThan(0);
    expect(await stored(keys)).toEqual([false, false, false]);
  });

  it.each([
    ["버킷 파일 끝에 줄바꿈", { bucket: "local\n" }],
    ["버킷 파일 끝에 CRLF", { bucket: "local\r\n" }],
    ["버킷 파일 앞뒤에 공백", { bucket: "  local \t\n" }],
    ["DB 값 앞뒤에 공백과 줄바꿈", { db: " local\n" }],
  ])("%s이 붙어도, 같은 이름으로 보고 지워야 한다", async (_, labels) => {
    await label(labels);
    await trash(["photo-40"]);
    const { env } = await countingEnv();

    expect((await PATHS.정기실행(env)).purged_photo_ids).toEqual(["photo-40"]);
  });

  it("Worker가 로컬 설정이 아니고 두 쪽이 모두 staging이면, 지워야 한다", async () => {
    await label({ db: "staging", bucket: "staging\n" });
    await trash(["photo-40"]);
    const { env } = await countingEnv({ vars: { LOCAL_DEV: undefined } });

    expect((await PATHS.정기실행(env)).purged_photo_ids).toEqual(["photo-40"]);
  });
});

describe("환경 이름을 확인하지 못했을 때", () => {
  const CASES: [string, Parameters<typeof label>[0], string][] = [
    ["DB와 버킷이 다름(staging과 prod)", { db: "staging", bucket: "prod" }, "DB staging, 버킷 prod"],
    ["DB와 버킷이 다름(local과 prod)", { bucket: "prod" }, "DB local, 버킷 prod"],
    ["DB에 이름이 없음", { db: null }, "DB 없음, 버킷 local"],
    ["버킷에 파일이 없음", { bucket: null }, "DB local, 버킷 없음"],
    ["두 쪽 다 없음", { db: null, bucket: null }, "DB 없음, 버킷 없음"],
    ["버킷이 모르는 값(대문자)", { bucket: "Local" }, "DB local, 버킷 모르는 값"],
    ["버킷이 모르는 값(production)", { db: "prod", bucket: "production" }, "DB prod, 버킷 모르는 값"],
    ["버킷이 모르는 값(두 줄)", { bucket: "local\nprod" }, "DB local, 버킷 모르는 값"],
    ["버킷이 빈 파일", { bucket: "" }, "DB local, 버킷 모르는 값"],
    ["버킷 파일이 너무 큼", { bucket: `local${" ".repeat(100)}` }, "DB local, 버킷 모르는 값"],
    ["DB가 모르는 값", { db: "dev" }, "DB 모르는 값, 버킷 local"],
    ["두 쪽이 같은 모르는 값", { db: "test", bucket: "test" }, "DB 모르는 값, 버킷 모르는 값"],
    ["로컬 설정 Worker인데 두 쪽 다 staging", { db: "staging", bucket: "staging" }, "DB staging, 버킷 staging, Worker 설정 local"],
  ];

  for (const path of Object.keys(PATHS) as (keyof typeof PATHS)[]) {
    it.each(CASES)(`${path}: %s이면, 아무것도 지우거나 바꾸지 않고 어느 쪽인지 로그에 남겨야 한다`, async (_, labels, logged) => {
      await trash(["photo-40"]);
      // 확인이 없으면 두 길 모두 실제로 지웠을 사진이다. 그래야 "지우지 않았다"가 확인 덕분인지 본다.
      await requestedLongAgo("photo-40");
      await label(labels);
      const { env, deletes } = await countingEnv();

      await expectStopped(() => PATHS[path](env), deletes, await keysOf("photo-40"));
      expect(errors).toEqual([expect.stringContaining(logged)]);
    });
  }

  it("Worker가 로컬 설정이 아닌데 두 쪽 다 local이면, 멈춰야 한다", async () => {
    await trash(["photo-40"]);
    const { env, deletes } = await countingEnv({ vars: { LOCAL_DEV: undefined } });

    await expectStopped(() => PATHS.정기실행(env), deletes, await keysOf("photo-40"));
    expect(errors).toEqual([expect.stringContaining("DB local, 버킷 local, Worker 설정 local이 아닌 환경")]);
  });

  it.each([
    [
      "DB를 읽다 오류",
      { db: (real: D1Database) => ({ prepare: (text: string) => (/FROM environment/.test(text) ? fail() : real.prepare(text)) }) },
      ["DB의 환경 이름을 읽지 못했다: 읽기 실패", "DB 읽지 못함, 버킷 local"],
    ],
    [
      "버킷을 읽다 오류",
      { bucket: () => ({ get: async () => fail() }) },
      ["버킷의 환경 이름을 읽지 못했다: 읽기 실패", "DB local, 버킷 읽지 못함"],
    ],
  ] as const)("%s가 나면, 두 길 모두 아무것도 지우거나 바꾸지 않아야 한다", async (_, override, logged) => {
    await trash(["photo-40"]);
    await requestedLongAgo("photo-40");
    for (const path of Object.keys(PATHS) as (keyof typeof PATHS)[]) {
      errors.length = 0;
      const { env, deletes } = await countingEnv(override);
      await expectStopped(() => PATHS[path](env), deletes, await keysOf("photo-40"));
      expect(errors).toEqual(logged.map((text) => expect.stringContaining(text)));
    }
  });

  it("마이그레이션 전이라 DB에 표가 없으면, 멈춰야 한다", async () => {
    await trash(["photo-40"]);
    await sql("DROP TABLE environment");
    const { env, deletes } = await countingEnv();

    await expectStopped(() => PATHS.정기실행(env), deletes, await keysOf("photo-40"));
    expect(errors.at(-1)).toContain("DB 읽지 못함, 버킷 local");
  });
});

describe("이어 하는 실행", () => {
  /** 앞 실행이 지우기를 시작한 채 멈춰서(결과를 모름) 표시와 시작 기록이 남은 사진. 1시간이 지나면 다음 실행이 다시 맡는다. */
  async function stuck(id: string) {
    await trash([id]);
    await sql(
      "UPDATE photos SET purge_run_id = 'old-run', purge_attempted_at = ?2, purge_erasing_at = ?2, purge_error = 'unconfirmed' WHERE id = ?1",
      id,
      "2026-12-19T00:00:00Z",
    );
  }

  it("멈춘 실행의 사진과 끈 지 30일이 넘은 영상이 있어도, 이름이 다르면 넘겨받지 않고 그대로 둬야 한다", async () => {
    await stuck("photo-40");
    const { BUCKET } = await server.env();
    await BUCKET.put("live/off.mov", "영상");
    await sql("UPDATE photos SET kind = 'live', live_video_key = 'live/off.mov', live_video_off_at = ? WHERE id = 'photo-01'", LONG_AGO);
    await label({ bucket: "staging" });
    const { env, deletes } = await countingEnv();

    await expectStopped(() => purgeTrash(env, { clock: () => NOW + HOUR }), deletes, await keysOf("photo-40"));
    expect(await stored(["live/off.mov"])).toEqual([true]);

    // 이름을 맞추면 같은 사진을 넘겨받아 지운다. 확인이 막은 것이 맞다는 대조다.
    await label({ bucket: "local" });
    const result = await purgeTrash(env, { clock: () => NOW + HOUR });
    expect(result.purged_photo_ids).toEqual(["photo-40"]);
    expect(result.live_videos!.erased_photo_ids).toEqual(["photo-01"]);
  });
});

describe("예약 실행 이벤트", () => {
  it("이름이 다르면, 휴지통 비우기만 실패로 남고 알림과 하루 메모 글 지우기는 돌아야 한다", async () => {
    await trash(["photo-40"]);
    await label({ db: "staging", bucket: "prod" });
    const logs: string[] = [];
    vi.spyOn(console, "log").mockImplementation((line: string) => void logs.push(line));
    const { env, deletes } = await countingEnv();
    const before = await purgeState();

    const thrown = await worker.scheduled({ scheduledTime: NOW } as ScheduledController, env).then(() => undefined, (e: unknown) => e);

    expect(thrown).toBeInstanceOf(ApiError);
    expect(deletes).toEqual([]);
    expect(await purgeState()).toEqual(before);
    expect(errors).toEqual([expect.stringContaining("DB staging, 버킷 prod"), "휴지통 비우기 실패: environment_unverified"]);
    expect(logs).toEqual([expect.stringMatching(/^알림: /), expect.stringMatching(/^하루 메모 글 지우기: /)]);
  });
});

describe("POST /photos/purge", () => {
  it("이름이 다르면, 503 environment_unverified로 답하고 비우기 요청도 남기지 않아야 한다", async () => {
    await trash(["photo-40"]);
    await label({ bucket: "staging" });
    const before = await purgeState();

    const response = await server.request("POST", "/photos/purge", {
      photos: [{ id: "photo-40", deleted_at: LONG_AGO }],
      confirmed_count: 1,
    });

    expect(response).toEqual(STOPPED);
    expect(await purgeState()).toEqual(before);
    expect(await stored(await keysOf("photo-40"))).toEqual([true, true, true]);
    // 장 수를 확인받지 않은 요청도 같다. 무엇이 잘못됐는지 알기 전에 비우기 자체를 멈춘다.
    expect(await server.request("POST", "/photos/purge", { photos: [{ id: "photo-40", deleted_at: LONG_AGO }] })).toEqual(STOPPED);
  });
});

describe("environment 표", () => {
  it.each([
    ["값을 고침", "UPDATE environment SET name = 'prod'"],
    ["두 번째 줄", "INSERT INTO environment (id, name) VALUES (2, 'prod')"],
    ["같은 id로 덮어씀", "INSERT OR REPLACE INTO environment (id, name) VALUES (1, 'prod')"],
    ["REPLACE", "REPLACE INTO environment (id, name) VALUES (1, 'prod')"],
    ["무시하며 넣기", "INSERT OR IGNORE INTO environment (id, name) VALUES (1, 'prod')"],
  ])("한 번 적은 뒤 %s 하려 하면, 거절되고 처음 값이 남아야 한다", async (_, text) => {
    await expect(sql(text)).rejects.toThrow();
    const { DB } = await server.env();
    expect((await DB.prepare("SELECT id, name FROM environment").all()).results).toEqual([{ id: 1, name: "local" }]);
  });

  it("id가 1이 아니면, 비어 있어도 넣을 수 없어야 한다", async () => {
    await label({ db: null });
    await expect(sql("INSERT INTO environment (id, name) VALUES (2, 'local')")).rejects.toThrow();
  });
});

function fail(): never {
  throw new Error("읽기 실패");
}
