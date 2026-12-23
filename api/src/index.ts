import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import { z } from "zod";
import { undoChange } from "./changes.ts";
import type { AppEnv, Env } from "./env.ts";
import { ApiError } from "./errors.ts";
import { notify } from "./jobs/notify.ts";
import { purgeTrash } from "./jobs/purgeTrash.ts";
import { runSteps } from "./jobs/runSteps.ts";
import { backups } from "./routes/backups.ts";
import { cleanup } from "./routes/cleanup.ts";
import { folders } from "./routes/folders.ts";
import { library } from "./routes/library.ts";
import { people } from "./routes/people.ts";
import { photos } from "./routes/photos.ts";
import { similar } from "./routes/similar.ts";
import { temporaryTags } from "./routes/temporaryTags.ts";
import { uploads } from "./routes/uploads.ts";
import { parseBody } from "./validate.ts";

const LOCAL_HOSTS = ["localhost", "127.0.0.1"];

/** 본문의 값을 D1에 문자열 하나로 넘긴다. 서버가 더하는 값까지 D1의 문자열 제한(2,000,000바이트)에 들어가야 한다. */
const MAX_BODY_BYTES = 1_900_000;

const undoBody = z.strictObject({ confirmed_count: z.int().optional() });

const app = new Hono<AppEnv>();

// 로그인이 아직 없어(#18) 로컬 주소만 받는다. 실수를 막는 장치일 뿐 인증을 대신하지 못한다.
app.use(async (c, next) => {
  if (!LOCAL_HOSTS.includes(new URL(c.req.url).hostname)) throw new ApiError(403, "local_only");
  await next();
});

app.use(bodyLimit({ maxSize: MAX_BODY_BYTES, onError: (c) => c.json({ error: "body_too_large" }, 413) }));

app.route("/folders", folders);
app.route("/photos", photos);
app.route("/uploads", uploads);
app.route("/backups", backups);
app.route("/", library);
app.route("/", people);
app.route("/", temporaryTags);
app.route("/", cleanup);
app.route("/", similar);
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
   * 예약 실행. 실제로 켜는 설정(`triggers.crons`)은 배포할 때 넣는다(#18).
   * 휴지통 비우기와 알림은 서로 상관없어서, 하나가 실패해도 다른 하나는 돈다(`runSteps`).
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
          // 애플 푸시로 보내는 곳은 푸시 키가 생긴 뒤에 붙인다(#20). 그 전에는 규칙만 보고 보내지도 남기지도 않는다.
          const { sent, held, unsent, failed } = await notify(env.DB, { now: controller.scheduledTime });
          console.log(`알림: 보냄 [${sent}], 일주일 안에 보내서 쉼 [${held}], 보낼 곳 없음 [${unsent}], 실패 [${failed}]`);
        },
      ],
    ]);
  },
};
