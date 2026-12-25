import { Hono } from "hono";
import { z } from "zod";
import { isLocalDev } from "../auth/session.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { nowUtc, parseBody } from "../validate.ts";

/** 앱이 설치될 때 만든 id. Swift의 `UUID`는 대문자로 나와서 소문자로 맞춘다. */
const deviceId = z.uuid().toLowerCase();

/**
 * APNs 기기 토큰은 지금 32바이트(16진수 64자)지만 Apple은 길이를 바꿀 수 있다고 한다. 100바이트까지 받는다.
 * 대소문자가 달라도 같은 토큰이라 소문자로 맞춰 하나로 둔다.
 */
const apnsToken = z.string().regex(/^[0-9a-fA-F]{64,200}$/).toLowerCase();

const registration = z.strictObject({
  apns_token: apnsToken,
  /** Xcode로 바로 설치한 앱은 sandbox, TestFlight와 App Store 앱은 production(docs/APPLE.md 6번). */
  apns_env: z.enum(["sandbox", "production"]),
  notify_backup: z.boolean(),
  notify_blog_waiting: z.boolean(),
});

/** 기기 줄을 없애는 SQL. 사진이 아니라 푸시를 보낼 곳이다. 레포 전체에서 이 글자 그대로만 쓴다(test/safety.test.ts). */
const REMOVE_DEVICES = "DELETE FROM devices";

const removal = z.strictObject({});

/**
 * APNs가 더는 받을 수 없다고 답한 토큰의 기기를 없애는 문장. 알림을 보낸 뒤 그 batch에 넣는다(jobs/notify.ts).
 * id가 아니라 토큰으로 지운다. 보내는 사이에 앱이 같은 id로 새 토큰을 등록했으면 그 줄은 남는다.
 */
export const removeUnregisteredDevices = (db: D1Database, apnsTokens: string[]) =>
  db.prepare(`${REMOVE_DEVICES} WHERE apns_token IN (SELECT value FROM json_each(?1))`).bind(JSON.stringify(apnsTokens));

type DeviceRow = { id: string; apns_env: string; notify_backup: number; notify_blog_waiting: number; updated_at: string };

/** 토큰은 응답에도 싣지 않는다. 앱은 보낸 값을 알고, 응답이 로그에 남아도 토큰이 새지 않는다. */
const toDevice = (row: DeviceRow) => ({
  id: row.id,
  apns_env: row.apns_env,
  notify_backup: row.notify_backup === 1,
  notify_blog_waiting: row.notify_blog_waiting === 1,
  updated_at: row.updated_at,
});

/**
 * 서버 푸시를 받을 기기. 앱 세션으로만 등록하고 지운다. 웹 세션은 기기 토큰이 없어서 403이다.
 * 로컬 설정의 localhost는 다른 라우트처럼 세션 없이 받는다(session.ts).
 */
export const devices = new Hono<AppEnv>()
  .use(async (c, next) => {
    // 통과시킬 것만 적는다. 웹만 막으면 나중에 세션 확인에 다른 우회가 생길 때 여기도 같이 열린다.
    if (c.get("client") !== "app" && !isLocalDev(c.env, c.req.url)) throw new ApiError(403, "app_session_required");
    await next();
  })
  /**
   * 등록과 갱신을 같은 요청으로 한다. 같은 id면 토큰, 환경, 알림 설정을 바꾼다.
   * 다른 id가 같은 토큰을 갖고 있으면 그 줄을 지운다. 다시 설치해 id가 바뀌었는데 토큰은 그대로인 때라, 남겨 두면 같은 폰에 두 번 보낸다.
   */
  .post("/:id", async (c) => {
    const parsed = deviceId.safeParse(c.req.param("id"));
    if (!parsed.success) throw new ApiError(400, "invalid_device_id");
    const id = parsed.data;
    const body = await parseBody(c.req.raw, registration);
    const [, saved] = await c.env.DB.batch<DeviceRow>([
      c.env.DB.prepare(`${REMOVE_DEVICES} WHERE apns_token = ?1 AND id <> ?2`).bind(body.apns_token, id),
      c.env.DB.prepare(
        `INSERT INTO devices (id, apns_token, apns_env, notify_backup, notify_blog_waiting, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT (id) DO UPDATE SET apns_token = excluded.apns_token, apns_env = excluded.apns_env,
           notify_backup = excluded.notify_backup, notify_blog_waiting = excluded.notify_blog_waiting, updated_at = excluded.updated_at
         RETURNING id, apns_env, notify_backup, notify_blog_waiting, updated_at`,
      ).bind(id, body.apns_token, body.apns_env, body.notify_backup ? 1 : 0, body.notify_blog_waiting ? 1 : 0, nowUtc()),
    ]);
    return c.json({ device: toDevice(saved!.results[0]!) });
  })
  /**
   * 로그아웃할 때 앱이 부른다. 없는 id도 200이다. 앱은 지워졌는지 몰라도 로그아웃을 이어 가야 한다.
   * 다른 없애는 요청처럼 `POST .../remove`다(api/README "라우트").
   */
  .post("/:id/remove", async (c) => {
    const parsed = deviceId.safeParse(c.req.param("id"));
    if (!parsed.success) throw new ApiError(400, "invalid_device_id");
    await parseBody(c.req.raw, removal);
    const { meta } = await c.env.DB.prepare(`${REMOVE_DEVICES} WHERE id = ?1`).bind(parsed.data).run();
    return c.json({ removed: meta.changes > 0 });
  });
