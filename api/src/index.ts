import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import { z } from "zod";
import { apnsSenderFor } from "./apns.ts";
import { AppleKeys } from "./auth/apple.ts";
import { requireSession } from "./auth/session.ts";
import { undoChange } from "./changes.ts";
import type { AppEnv, Env } from "./env.ts";
import { ApiError } from "./errors.ts";
import { eraseDayMemos } from "./jobs/eraseDayMemos.ts";
import { notify } from "./jobs/notify.ts";
import { purgeTrash } from "./jobs/purgeTrash.ts";
import { runSteps } from "./jobs/runSteps.ts";
import { auth } from "./routes/auth.ts";
import { backups } from "./routes/backups.ts";
import { cleanup } from "./routes/cleanup.ts";
import { copies } from "./routes/copies.ts";
import { devices } from "./routes/devices.ts";
import { folders } from "./routes/folders.ts";
import { library } from "./routes/library.ts";
import { people } from "./routes/people.ts";
import { photos } from "./routes/photos.ts";
import { similar } from "./routes/similar.ts";
import { sync } from "./routes/sync.ts";
import { temporaryTags } from "./routes/temporaryTags.ts";
import { uploads } from "./routes/uploads.ts";
import { parseBody } from "./validate.ts";

/** 본문의 값을 D1에 문자열 하나로 넘긴다. 서버가 더하는 값까지 D1의 문자열 제한(2,000,000바이트)에 들어가야 한다. */
const MAX_BODY_BYTES = 1_900_000;

const undoBody = z.strictObject({ confirmed_count: z.int().optional() });

const app = new Hono<AppEnv>();

// 로그인(POST /auth/apple) 밖의 모든 요청은 세션이 있어야 한다. 로컬 설정의 localhost만 예외다.
app.use(requireSession);

app.use(bodyLimit({ maxSize: MAX_BODY_BYTES, onError: (c) => c.json({ error: "body_too_large" }, 413) }));

app.route("/auth", auth(new AppleKeys()));
app.route("/folders", folders);
app.route("/photos", photos);
app.route("/uploads", uploads);
app.route("/backups", backups);
app.route("/devices", devices);
app.route("/", library);
app.route("/", people);
app.route("/", temporaryTags);
app.route("/", cleanup);
app.route("/", similar);
app.route("/", copies);
app.route("/", sync);
app.post("/changes/:id/undo", async (c) => {
  const { confirmed_count } = await parseBody(c.req.raw, undoBody);
  return c.json(await undoChange(c.env.DB, c.req.param("id").toLowerCase(), confirmed_count));
});

app.notFound((c) => c.json({ error: "route_not_found" }, 404));
app.onError((error, c) => {
  if (error instanceof ApiError) return c.json({ error: error.code, ...error.detail }, error.status);
  // 에러 객체를 그대로 찍으면 붙어 있는 값(주소, 키)까지 로그에 남는다.
  console.error(error.stack ?? error.message);
  return c.json({ error: "internal" }, 500);
});

export default {
  fetch: app.fetch,
  /**
   * 예약 실행. staging에서만 하루 한 번 돈다(`wrangler.jsonc`의 `env.staging.triggers`).
   * 휴지통 비우기, 알림, 하루 메모 글 지우기는 서로 상관없어서, 하나가 실패해도 나머지는 돈다(`runSteps`).
   */
  async scheduled(controller: ScheduledController, env: Env) {
    await runSteps([
      [
        "휴지통 비우기",
        async () => {
          const { purged_photo_ids, failed, live_videos } = await purgeTrash(env);
          console.log(`휴지통 비우기: ${purged_photo_ids.length}장 지움, ${failed.length}장 남음`);
          console.log(`끈 라이브 포토 영상: ${live_videos?.erased_photo_ids.length ?? 0}개 지움, ${live_videos?.failed.length ?? 0}개 남음`);
        },
      ],
      [
        "알림",
        async () => {
          // 푸시 키가 하나라도 비어 있으면 sender가 없어서 규칙만 보고 보내지도 남기지도 않는다.
          const { sent, held, unsent, failed, removed_devices } = await notify(env.DB, { now: controller.scheduledTime, sender: apnsSenderFor(env) });
          console.log(
            `알림: 보냄 [${sent}], 일주일 안에 보내서 쉼 [${held}], 보낼 곳 없음 [${unsent}], 실패 [${failed}], 받을 수 없어 없앤 기기 ${removed_devices.length}대`,
          );
        },
      ],
      [
        "하루 메모 글 지우기",
        async () => {
          console.log(`하루 메모 글 지우기: 기록 ${await eraseDayMemos(env.DB)}줄`);
        },
      ],
    ]);
  },
};
