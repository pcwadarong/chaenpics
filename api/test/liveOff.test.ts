import { createHash } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Env } from "../src/env.ts";
import { emptyTrash, purgeTrash } from "../src/jobs/purgeTrash.ts";
import { useServer, type Json } from "./server.ts";

const server = useServer();

// 실패를 흉내 내면 purgeTrash가 에러를 로그로 남긴다.
beforeEach(() => void vi.spyOn(console, "error").mockImplementation(() => {}));
afterEach(() => void vi.restoreAllMocks());

const NOW = Date.parse("2026-12-20T00:00:00Z");
const HOUR = 60 * 60 * 1000;
const LONG_AGO = "2026-01-01T00:00:00Z";
const at = (time: number) => ({ clock: () => time });
const run = async (time = NOW) => purgeTrash(await server.env(), at(time));

const sql = async (text: string) => (await server.env()).DB.prepare(text).run();
const row = async (id: string) =>
  (await server.env()).DB.prepare("SELECT * FROM photos WHERE id = ?").bind(id).first<Json>();
const stored = async (keys: string[]) => {
  const { BUCKET } = await server.env();
  return Promise.all(keys.map(async (key) => (await BUCKET.head(key)) !== null));
};
const fileKeys = async (id: string) => {
  const photo = (await row(id))!;
  return [photo.r2_key, photo.thumb_sm_key, photo.thumb_lg_key] as string[];
};

const videoSha = createHash("sha256").update("영상").digest("hex");
const VIDEO = `live/${videoSha}.mov`;

/** 목데이터 사진을 라이브 포토로 바꾸고 원본, 썸네일, 영상을 로컬 R2에 넣는다. */
async function makeLive(ids: string[], key = VIDEO) {
  const { BUCKET } = await server.env();
  await BUCKET.put(key, "영상");
  for (const id of ids) {
    await sql(`UPDATE photos SET kind = 'live', live_video_key = '${key}' WHERE id = '${id}'`);
    for (const file of await fileKeys(id)) await BUCKET.put(file, id);
  }
}

const liveOff = (photo_ids: string[], extra: Json = {}) =>
  server.request("POST", "/photos/live-off", { photo_ids, confirmed_count: photo_ids.length, ...extra });
const liveOn = (photo_ids: string[]) =>
  server.request("POST", "/photos/live-on", { photo_ids, confirmed_count: photo_ids.length });
const undo = (changeId: string, confirmed_count?: number) =>
  server.request("POST", `/changes/${changeId}/undo`, confirmed_count === undefined ? {} : { confirmed_count });

/**
 * 영상을 끈 시각을 바꾼다. API는 지금 시각으로 끄므로 30일이 지난 것을 흉내 낸다.
 * 끈 기록의 시각도 함께 바꾼다. 사진만 바꾸면 되돌리기가 그 뒤에 바뀐 사진(`changed_later`)으로 본다.
 */
async function offSince(id: string, time = LONG_AGO) {
  await sql(`UPDATE photos SET live_video_off_at = '${time}' WHERE id = '${id}'`);
  await sql(
    `UPDATE photo_changes SET after_json = json_set(after_json, '$.live_video_off_at', '${time}')
     WHERE photo_id = '${id}' AND action = 'live_off'`,
  );
}

/** 실제 로컬 D1과 R2에 요청하되 일부 응답만 바꾼다. */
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

const lockedBucket = (locked: string[]) => (real: R2Bucket) => ({
  delete: async (keys: string | string[]) => {
    if ([keys].flat().some((key) => locked.includes(key))) throw refusedByPolicy();
    await real.delete(keys);
  },
});

const nothing = { erased_photo_ids: [], failed: [] };

describe("POST /photos/live-off, /live-on", () => {
  it("영상을 껐을 때, 목록과 하나 보기는 보통 사진으로 주고 영상 주소는 404여야 한다. 영상 파일과 키는 남아야 한다", async () => {
    await makeLive(["photo-01"]);
    const { status, body } = await liveOff(["photo-01"]);

    expect([status, body.changed_count]).toEqual([200, 1]);
    const plain = { kind: "photo", live_video_key: null, live_video_off_at: expect.any(String) };
    expect(body.photos[0]).toMatchObject(plain);
    expect((await server.request("GET", "/photos/photo-01")).body).toMatchObject(plain);
    const { body: list } = await server.request("GET", "/photos");
    expect(list.items.find(({ id }: Json) => id === "photo-01")).toMatchObject(plain);
    expect(await server.request("GET", "/photos/photo-01/live_video")).toEqual({
      status: 404,
      body: { error: "live_video_not_found", photo_ids: ["photo-01"] },
    });
    expect(await row("photo-01")).toMatchObject({ kind: "live", live_video_key: VIDEO });
    expect(await stored([VIDEO])).toEqual([true]);
  });

  it("다시 켰을 때, 라이브 포토로 돌아오고 영상 주소를 줘야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    const { status, body } = await liveOn(["photo-01"]);

    expect([status, body.changed_count]).toEqual([200, 1]);
    expect(body.photos[0]).toMatchObject({ kind: "live", live_video_key: VIDEO, live_video_off_at: null });
    const response = await server.fetch("/photos/photo-01/live_video", { redirect: "manual" });
    expect(response.status).toBe(302);
  });

  it("끄기를 change_id로 되돌렸을 때, 라이브 포토로 돌아와야 한다", async () => {
    await makeLive(["photo-01"]);
    const { body } = await liveOff(["photo-01"]);
    const undone = await undo(body.change_id);

    expect(undone.status).toBe(200);
    expect(undone.body.photos[0]).toMatchObject({ kind: "live", live_video_key: VIDEO, live_video_off_at: null });
  });

  it("여러 장이면 장 수를 확인받고, 라이브 포토가 아니거나 이미 끈 사진은 건너뛰어야 한다", async () => {
    await makeLive(["photo-01"]);
    expect(await server.request("POST", "/photos/live-off", { photo_ids: ["photo-01", "photo-02"] })).toEqual({
      status: 409,
      body: { error: "confirmation_required", target_count: 2 },
    });
    expect((await row("photo-01"))!.live_video_off_at).toBeNull();

    const first = await liveOff(["photo-01", "photo-02"]);
    expect(first.body.changed_count).toBe(1);
    expect((await row("photo-02"))!.live_video_off_at).toBeNull();
    expect((await liveOff(["photo-01"])).body.changed_count).toBe(0);
    expect((await liveOn(["photo-02"])).body.changed_count).toBe(0);
  });

  it("응답을 못 받아 같은 change_id로 다시 보냈을 때, 다시 바꾸지 않고 처음 결과를 줘야 한다", async () => {
    await makeLive(["photo-01"]);
    const change_id = crypto.randomUUID();
    const first = await liveOff(["photo-01"], { change_id });
    const offAt = (await row("photo-01"))!.live_video_off_at;
    const again = await liveOff(["photo-01"], { change_id });

    expect(first.body.change_id).toBe(change_id);
    expect(again.body).toMatchObject({ change_id, changed_count: 1, replayed: true });
    expect((await row("photo-01"))!.live_video_off_at).toBe(offAt);
  });

  it("다시 켜기를 되돌렸을 때, 예전에 끈 시각이 아니라 지금부터 30일을 다시 세야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const { body } = await liveOn(["photo-01"]);
    await undo(body.change_id);

    const offAt = (await row("photo-01"))!.live_video_off_at as string;
    expect(Date.parse(offAt)).toBeGreaterThan(Date.now() - 60_000);
    // 예전 시각이 남았으면 이 실행이 영상을 지웠다.
    expect(await run(Date.now())).toMatchObject({ live_videos: nothing });
    expect(await stored([VIDEO])).toEqual([true]);
  });
});

describe("끈 영상 지우기", () => {
  it.each([
    ["정확히 30일", "2026-11-20T00:00:00Z", false],
    ["30일에서 1초 지남", "2026-11-19T23:59:59Z", true],
  ])("끈 지 %s일 때, 30일이 넘은 것만 영상 파일을 지우고 키를 비워야 한다", async (_, offAt, erased) => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01", offAt);

    const result = await run();
    expect(result.live_videos).toEqual(erased ? { erased_photo_ids: ["photo-01"], failed: [] } : nothing);
    expect(await stored([VIDEO])).toEqual([!erased]);
    expect(await row("photo-01")).toMatchObject({
      live_video_key: erased ? null : VIDEO,
      live_video_off_at: offAt,
      purge_run_id: null,
      purge_erasing_at: null,
    });
  });

  it("영상을 지웠을 때, 사진의 원본과 썸네일, 사진 정보는 그대로고 보통 사진으로 남아야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const keys = await fileKeys("photo-01");

    expect((await run()).purged_photo_ids).toEqual([]);
    expect(await stored([...keys, VIDEO])).toEqual([true, true, true, false]);
    const { status, body } = await server.request("GET", "/photos/photo-01");
    expect(status).toBe(200);
    // 영상이 없어 다시 켤 수 없으니 끈 시각도 주지 않는다.
    expect(body).toMatchObject({ kind: "photo", live_video_key: null, live_video_off_at: null, deleted_at: null });
  });

  it("영상을 지운 뒤에는, 다시 켜기와 끄기 되돌리기를 거절하고 아무것도 바꾸지 않아야 한다", async () => {
    await makeLive(["photo-01"]);
    const { body } = await liveOff(["photo-01"]);
    await offSince("photo-01");
    await run();

    expect(await liveOn(["photo-01", "photo-02"])).toEqual({
      status: 409,
      body: { error: "live_video_erased", photo_ids: ["photo-01"] },
    });
    expect(await undo(body.change_id)).toEqual({
      status: 409,
      body: { error: "live_video_erased", photo_ids: ["photo-01"] },
    });
    expect(await row("photo-01")).toMatchObject({ live_video_key: null, live_video_off_at: LONG_AGO });
  });

  it("다시 켤 사진에 영상을 지운 사진이 섞였을 때, 쓰는 트랜잭션에서 막아 아무것도 켜지 않고 요청도 남기지 않아야 한다", async () => {
    await makeLive(["photo-01"]);
    await makeLive(["photo-02"], "live/other.mov");
    await liveOff(["photo-01", "photo-02"]);
    // 쓰기 직전에 휴지통 비우기가 photo-01의 영상을 지운 상태. 쓰기 밖의 확인은 이미 지난 뒤다.
    await sql("UPDATE photos SET live_video_key = NULL WHERE id = 'photo-01'");
    const change_id = crypto.randomUUID();
    const body = { change_id, photo_ids: ["photo-01", "photo-02"], confirmed_count: 2 };

    expect(await server.request("POST", "/photos/live-on", body)).toEqual({
      status: 409,
      body: { error: "live_video_erased", photo_ids: ["photo-01"] },
    });
    expect((await row("photo-02"))!.live_video_off_at).not.toBeNull();
    const recorded = await (await server.env()).DB.prepare("SELECT count(*) AS n FROM photo_changes WHERE change_id = ?")
      .bind(`request:${change_id}`)
      .first<number>("n");
    expect(recorded).toBe(0);
  });

  it("다시 켠 뒤에는, 예전에 끈 지 30일이 넘었어도 영상을 지우지 않아야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    await liveOn(["photo-01"]);

    expect((await run()).live_videos).toEqual(nothing);
    expect(await stored([VIDEO])).toEqual([true]);
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, live_video_off_at: null });
  });

  it("같은 영상을 다른 사진이 쓰고 있을 때, 파일은 남기고 끈 사진의 키만 비운 뒤 그 사진을 비울 때 지워야 한다", async () => {
    await makeLive(["photo-01", "photo-02"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");

    expect((await run()).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(await stored([VIDEO])).toEqual([true]);
    expect((await row("photo-01"))!.live_video_key).toBeNull();
    expect((await row("photo-02"))!.live_video_key).toBe(VIDEO);

    await sql(`UPDATE photos SET deleted_at = '${LONG_AGO}' WHERE id = 'photo-02'`);
    expect((await run()).purged_photo_ids).toEqual(["photo-02"]);
    expect(await stored([VIDEO])).toEqual([false]);
  });

  it("영상이 잠겨 지우지 못했을 때, 표시를 풀어 다시 켤 수 있고 다음 실행이 이어서 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");

    const locked = await purgeTrash(await envWith(lockedBucket([VIDEO])), at(NOW));
    expect(locked.live_videos).toEqual({ erased_photo_ids: [], failed: [{ photo_id: "photo-01", reason: "video_remains" }] });
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, purge_run_id: null, purge_erasing_at: null });

    expect((await run()).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(await stored([VIDEO])).toEqual([false]);
  });

  it("영상 지우기가 결과를 모르는 오류로 끝나면, 영상이 보여도 표시를 남겨 다시 켜지 못하게 하고 1시간 뒤 이어서 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const unknown = await envWith(() => ({ delete: async () => Promise.reject(new Error("Network connection lost.")) }));

    expect((await purgeTrash(unknown, at(NOW))).live_videos).toEqual({
      erased_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "unconfirmed" }],
    });
    expect(await stored([VIDEO])).toEqual([true]);
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, purge_run_id: expect.any(String) });
    expect(await liveOn(["photo-01"])).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: ["photo-01"] } });

    expect((await run(NOW + HOUR)).live_videos).toEqual(nothing);
    expect((await run(NOW + 2 * HOUR)).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(await stored([VIDEO])).toEqual([false]);
  });

  it("영상이 지워졌는지 확인하지 못했을 때, 표시를 남겨 다시 켜지 못하게 하고 1시간 뒤 이어서 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    let heads = 0;
    const flaky = await envWith((real) => ({
      // 처음 확인은 되고, 지운 뒤 확인이 실패한다.
      head: async (key: string) => {
        if (key === VIDEO && ++heads === 2) throw new Error("network");
        return real.head(key);
      },
    }));

    expect((await purgeTrash(flaky, at(NOW))).live_videos).toEqual({
      erased_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "unconfirmed" }],
    });
    expect(await liveOn(["photo-01"])).toEqual({ status: 409, body: { error: "photo_purging", photo_ids: ["photo-01"] } });
    expect((await run(NOW + 30 * 60 * 1000)).live_videos).toEqual(nothing);
    expect((await run(NOW + 2 * HOUR)).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(await row("photo-01")).toMatchObject({ live_video_key: null, purge_run_id: null });
  });

  it("영상을 지운 뒤 키를 비우지 못했을 때, 다음 실행이 영상이 없는 것을 보고 키를 비워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const failing = await envWith(
      () => ({}),
      (real) => ({
        batch: async (statements: D1PreparedStatement[]) => {
          if (statements.length === 2) throw new Error("D1 down");
          return real.batch(statements);
        },
      }),
    );

    expect((await purgeTrash(failing, at(NOW))).live_videos).toEqual({
      erased_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "record_failed" }],
    });
    expect(await stored([VIDEO])).toEqual([false]);
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, purge_run_id: expect.any(String) });

    expect((await run(NOW + 2 * HOUR)).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect((await row("photo-01"))!.live_video_key).toBeNull();
  });

  it("영상이 처음부터 없을 때, 지우기를 요청하지 않고 키를 남긴 채 표시를 풀어야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    await (await server.env()).BUCKET.delete(VIDEO);
    const erase = vi.fn();
    const env = await envWith(() => ({ delete: erase }));
    const missing = { erased_photo_ids: [], failed: [{ photo_id: "photo-01", reason: "video_missing" }] };

    // 여러 번 실행해도 앞 실행이 지운 것으로 오해하지 않는다.
    expect((await purgeTrash(env, at(NOW))).live_videos).toEqual(missing);
    expect((await purgeTrash(env, at(NOW + 2 * HOUR))).live_videos).toEqual(missing);
    expect(erase).not.toHaveBeenCalled();
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, purge_run_id: null, purge_erasing_at: null });
  });

  it("지금 비우기는 끈 영상을 지우지 않고, 응답에 영상 결과가 없어야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    await sql(`UPDATE photos SET deleted_at = '${LONG_AGO}', purge_requested_at = '${LONG_AGO}' WHERE id = 'photo-02'`);
    const result = await emptyTrash(await server.env(), [{ id: "photo-02", deleted_at: LONG_AGO }], 1);

    expect(result).not.toHaveProperty("live_videos");
    expect(await stored([VIDEO])).toEqual([true]);
  });
});

describe("끄기와 비우기가 겹칠 때", () => {
  it("영상을 지우는 중에 다시 켜거나 끄기를 되돌리거나 휴지통에 넣으면, 409로 거절하고 영상은 그대로 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    const { body } = await liveOff(["photo-01"]);
    await offSince("photo-01");
    const during: Json[] = [];
    const env = await envWith((real) => ({
      delete: async (keys: string | string[]) => {
        during.push(await liveOn(["photo-01"]));
        during.push(await undo(body.change_id));
        during.push(await server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] }));
        await real.delete(keys);
      },
    }));

    expect((await purgeTrash(env, at(NOW))).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(during.map(({ status, body }) => [status, body.error])).toEqual(Array(3).fill([409, "photo_purging"]));
    expect(await row("photo-01")).toMatchObject({ live_video_key: null, deleted_at: null, live_video_off_at: LONG_AGO });
  });

  it("맡은 뒤 지우기 직전에 끈 상태가 풀렸으면, 영상을 지우지 않고 표시를 풀어야 한다", async () => {
    // 표시를 보지 않고 바꾸는 코드가 생기거나 손으로 DB를 고친 경우다.
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const erase = vi.fn();
    const env = await envWith((real) => ({
      head: async (key: string) => {
        await sql("UPDATE photos SET live_video_off_at = NULL WHERE id = 'photo-01'");
        return real.head(key);
      },
      delete: erase,
    }));

    expect((await purgeTrash(env, at(NOW))).live_videos).toEqual({
      erased_photo_ids: [],
      failed: [{ photo_id: "photo-01", reason: "video_remains" }],
    });
    expect(erase).not.toHaveBeenCalled();
    expect(await row("photo-01")).toMatchObject({ live_video_key: VIDEO, purge_run_id: null, purge_erasing_at: null });
  });

  it("같은 영상의 라이브 포토를 기록하려 할 때, 끈 영상을 지우는 중이면 409로 거절해야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    const during: Json[] = [];
    const env = await envWith((real) => ({
      delete: async (keys: string | string[]) => {
        during.push(await server.request("POST", "/uploads", { sha256: "b".repeat(64), file_name: "a.heic", live_video_sha256: videoSha }));
        await real.delete(keys);
      },
    }));

    await purgeTrash(env, at(NOW));
    expect(during.map(({ status, body }) => [status, body.error])).toEqual([[409, "live_video_purging"]]);
  });
});

describe("끈 사진을 휴지통에 넣었을 때", () => {
  it("휴지통에서 비우면, 사진째 지우면서 영상도 함께 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await sql(`UPDATE photos SET deleted_at = '${LONG_AGO}' WHERE id = 'photo-01'`);
    const keys = await fileKeys("photo-01");

    const result = await run();
    expect(result).toEqual({ purged_photo_ids: ["photo-01"], failed: [], live_videos: nothing });
    expect(await stored([...keys, VIDEO])).toEqual([false, false, false, false]);
  });

  it("끈 지 30일이 넘었어도 휴지통에 있는 동안은 영상을 따로 지우지 않고, 복구하면 그다음 실행이 지워야 한다", async () => {
    await makeLive(["photo-01"]);
    await liveOff(["photo-01"]);
    await offSince("photo-01");
    await server.request("POST", "/photos/trash", { photo_ids: ["photo-01"] });

    expect(await run()).toMatchObject({ purged_photo_ids: [], live_videos: nothing });
    expect(await stored([VIDEO])).toEqual([true]);

    await server.request("POST", "/photos/restore", { photo_ids: ["photo-01"] });
    expect((await run()).live_videos).toEqual({ erased_photo_ids: ["photo-01"], failed: [] });
    expect(await stored([...(await fileKeys("photo-01")), VIDEO])).toEqual([true, true, true, false]);
  });
});

describe("D1 쿼리 수", () => {
  it("모든 묶음에서 한 장씩 다시 정리하고 끈 영상도 지울 때, 정기 실행의 D1 쿼리 수는 README에 센 수와 같아야 한다", async () => {
    await sql(
      `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 25)
       INSERT INTO photos (id, folder_id, sha256, r2_key, thumb_sm_key, thumb_lg_key, mime, bytes, width, height, kind,
         favorite, taken_at_original, tz_offset, source, file_name, imported_at, deleted_at)
       SELECT 'bulk-' || i, 'folder-archive', 'bulk-' || i, 'o/' || i, 's/' || i, 'l/' || i, mime, bytes, width,
         height, kind, favorite, taken_at_original, tz_offset, source, file_name, imported_at, '${LONG_AGO}'
       FROM n, photos p WHERE p.id = 'photo-01'`,
    );
    const { BUCKET } = await server.env();
    for (let i = 1; i <= 25; i++) for (const key of [`o/${i}`, `s/${i}`, `l/${i}`]) await BUCKET.put(key, "x");
    await sql("CREATE TABLE later (photo_id TEXT REFERENCES photos (id))");
    await sql("INSERT INTO later SELECT id FROM photos WHERE deleted_at IS NOT NULL");
    const live = ["photo-01", "photo-02", "photo-04", "photo-05", "photo-06"];
    for (const [i, id] of live.entries()) await makeLive([id], `live/${i}.mov`);
    await liveOff(live);
    for (const id of live) await offSince(id);

    let queries = 0;
    const env = await envWith(
      () => ({}),
      (real) => ({
        prepare: (text: string) => (queries++, real.prepare(text)),
        batch: (statements: D1PreparedStatement[]) => {
          queries += 1 - statements.length;
          return real.batch(statements);
        },
      }),
    );
    const result = await purgeTrash(env, at(NOW));

    expect(result.failed.map(({ reason }) => reason)).toEqual(Array(25).fill("record_failed"));
    expect(result.live_videos!.erased_photo_ids.sort()).toEqual(live.sort());
    // 환경 이름 확인 1, 맡기 1, 묶음마다 8, 끈 영상 3(src/jobs/purgeTrash.ts의 PHOTOS_PER_RUN).
    expect(queries).toBe(1 + 1 + 5 * 8 + 3);
  });
});
