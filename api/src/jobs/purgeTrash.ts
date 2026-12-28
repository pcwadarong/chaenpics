import { ENVIRONMENT_KEY, type Env } from "../env.ts";
import { ApiError } from "../errors.ts";
import { PURGE_WAIT_SECONDS } from "../photo.ts";
import { toUtcSeconds } from "../validate.ts";
import { type PushSender, notifyPurgeRequested } from "./notify.ts";

/**
 * R2의 파일을 지우는 유일한 코드(AGENTS.md 0-2). 앱에 있는 사진이 유일한 사본일 수 있어서,
 * 확신할 수 없으면 지우지 않고 다음 실행으로 넘긴다. 실패해도 버킷 잠금은 건드리지 않는다.
 * 지우기 요청의 결과를 모르면 원본이 보여도 복구를 막아 두고 다음 실행이 이어서 지운다(소유자 결정 2026-12-20).
 *
 * 두 입구(`purgeTrash`, `emptyTrash`)는 무엇보다 먼저 버킷과 DB의 환경 이름을 견준다(`assertSameEnvironment`).
 * 다른 환경의 버킷에 묶였으면 DB의 키로 그 환경의 진짜 원본을 지울 수 있어서, 확인하지 못하면 그 실행 전체를 멈춘다.
 *
 * 표시(`purge_run_id`) → 원본이 있는지 확인 → 지우기 시작 기록(`purge_erasing_at`) → 원본 → 썸네일과 라이브 포토의 영상
 * → 사진 정보 순서다.
 * 사진 정보를 마지막에 지우므로 어디서 멈춰도 무엇을 지우던 중인지 DB에 남고, 다음 실행이 이어서 지운다.
 *
 * 정기 실행은 이어서 끈 지 30일이 넘은 라이브 포토의 영상만 지운다(`eraseOffVideos`). 사진의 원본과 썸네일은 건드리지 않는다.
 */

const TRASH_SECONDS = 30 * 24 * 60 * 60;

/**
 * 한 번에 처리하는 장 수. D1은 무료 플랜에서 실행마다 쿼리를 1,000개까지 받고 `batch` 한 번을 하나로 센다
 * (https://developers.cloudflare.com/d1/platform/limits/, 2026-12-26 확인). 그 한도로는 여유가 커서 장 수를 정하는 것은 D1 쿼리가 아니다.
 * 환경 이름 확인에 1개, "비우기" 확인과 표시에 2개, 요청 알림에 2개(기기 읽기, 보낸 기록), 묶음마다 최대 8개(시작 기록, 정리,
 * 한 장씩 다시 정리 5, 실패 기록)라서 모든 묶음에 정리할 수 없는 사진이 있어도 1 + 2 + 2 + 5 × 8 = 45개다.
 * 정기 실행은 "비우기" 확인이 없고 끈 영상 지우기에 3개를 더해 1 + 1 + 5 × 8 + 3 = 45개다.
 */
const PHOTOS_PER_RUN = 25;

/** 동시에 지우고 한 번에 정리하는 장 수. Worker는 연결을 동시에 6개까지만 연다. */
const PHOTOS_AT_ONCE = 5;

/** 한 번에 영상만 지우는 사진 수. 한 묶음이라 D1 쿼리는 맡기, 지우기 시작 기록, 정리의 3개다. */
const VIDEOS_PER_RUN = PHOTOS_AT_ONCE;

/** 이 시간이 지나면 R2에 새로 지우기를 요청하지 않는다. */
const RUN_SECONDS = 5 * 60;

/**
 * 멈춘 실행의 표시를 다음 실행이 넘겨받기까지 기다리는 시간. `RUN_SECONDS`보다 훨씬 길어야 한다.
 * 먼저 온 실행이 아직 지우는 중이면, 나중 실행이 "원본이 남아 있다"고 보고 표시를 푼 뒤에 원본이 지워질 수 있다.
 */
const TAKEOVER_SECONDS = 60 * 60;

/** `cutoff`(지금보다 30일 전)에 더하면 "비우기"를 기다리는 시간만큼 전이 된다. 바인딩 하나로 두 기한을 본다. */
const REQUEST_CUTOFF_OFFSET = TRASH_SECONDS - PURGE_WAIT_SECONDS;

/**
 * 휴지통에 있고, 사용자가 "비우기"를 확인한 지 24시간(`PURGE_WAIT_SECONDS`)이 지났다.
 * 정기 실행(`requestedOnly`가 false)이면 비우기를 요청하지 않은 채 30일이 지난 사진도 지운다.
 * 요청한 사진은 30일이 지났어도 24시간을 채운다. 화면이 "24시간 뒤, 그 전에 복구하면 취소"라고 약속해서다(소유자 결정 2026-12-28).
 * 정확히 30일, 정확히 24시간인 사진은 아직 지우지 않는다.
 * 모양을 먼저 보는 이유는 `unixepoch()`가 "2026"이나 "12:00"도 아주 오래된 시각으로 읽기 때문이다.
 * 숫자인지는 `unixepoch()`가 본다(아니면 null). D1은 GLOB 패턴을 50바이트까지만 받는다.
 */
const purgeable = (cutoff: string, requestedOnly: boolean) => `deleted_at IS NOT NULL AND (
  (purge_requested_at GLOB '????-??-??T??:??:??*'
    AND unixepoch(purge_requested_at) < ${cutoff} + ${REQUEST_CUTOFF_OFFSET})${requestedOnly ? "" : `
  OR (purge_requested_at IS NULL AND deleted_at GLOB '????-??-??T??:??:??*'
    AND unixepoch(deleted_at) < ${cutoff})`})`;

/**
 * 휴지통 밖에 있고, 라이브 포토의 영상을 끈 지 30일이 넘었다. 모양을 먼저 보는 이유는 `purgeable`과 같다.
 * 휴지통에 있는 사진은 사진째 지울 때 영상도 지우므로 뺀다. 그래서 두 작업이 같은 사진을 맡지 않는다.
 * 맡은 사진은 휴지통에 넣을 수 없다(`changes.ts`의 `allChangeable`).
 */
const videoOff = (cutoff: string) => `deleted_at IS NULL AND live_video_key IS NOT NULL
  AND live_video_off_at GLOB '????-??-??T??:??:??*' AND unixepoch(live_video_off_at) < ${cutoff}`;

type ClaimedPhoto = {
  id: string;
  r2_key: string;
  thumb_sm_key: string;
  thumb_lg_key: string;
  /**
   * 라이브 포토의 영상. 라이브 포토가 아니거나, 다른 사진이 같은 영상을 쓰고 있으면 null이다.
   * 표시한 뒤에는 같은 영상을 쓰는 사진이 새로 기록되지 않아서(`routes/photos.ts`) 표시할 때 본 것으로 충분하다.
   */
  live_video_key: string | null;
  purge_erasing_at: string | null;
};

/**
 * - `original_remains`: 원본이 남아 있다. 버킷 잠금이면 잠금이 풀린 뒤에 지워진다
 * - `original_missing`: 지우기 시작한 적이 없는데 원본이 없다. 엉뚱한 버킷에 연결됐을 수 있어 사진 정보를 남긴다
 * - `unconfirmed`: 원본이나 썸네일이 지워졌는지 확인하지 못했다. 원본이 보여도 지우기 요청의 결과를 모르면 여기다.
 *   요청이 늦게 적용될 수 있어 표시를 남기고, 1시간이 지난 다음 실행이 다시 지운다(그때는 앞 요청이 끝났다)
 * - `thumbs_remain`: 원본은 지웠고 썸네일이나 라이브 포토의 영상이 남았다
 * - `record_failed`: 파일은 다 지웠고 사진 정보가 남았다
 */
type Reason = "original_remains" | "original_missing" | "unconfirmed" | "thumbs_remain" | "record_failed";

type Failure = { photo_id: string; reason: Reason };

/** 원본이 남아 있거나 지우기 시작한 적이 없어서 표시를 풀어도 되는 이유. */
const RELEASED: Reason[] = ["original_remains", "original_missing"];

type ClaimedVideo = {
  id: string;
  /** 지울 영상. 다른 사진이 같은 영상을 쓰고 있으면 null이라 파일은 두고 이 사진의 `live_video_key`만 비운다. */
  erase_key: string | null;
  purge_erasing_at: string | null;
};

/**
 * 끈 영상을 다 지우지 못한 이유. 사진은 휴지통 밖에 있어서 휴지통 화면에 보이지 않으므로 `purge_error`에 남기지 않는다.
 * - `video_remains`: 영상이 남아 있다. 버킷 잠금이면 잠금이 풀린 뒤에 지워진다
 * - `video_missing`: 지우기 시작한 적이 없는데 영상이 없다. 엉뚱한 버킷에 연결됐을 수 있어 `live_video_key`를 남긴다
 * - `unconfirmed`: 영상이 지워졌는지 확인하지 못했다. 영상이 보여도 지우기 요청의 결과를 모르면 여기다
 * - `record_failed`: 영상은 지웠고 `live_video_key`가 남았다
 */
type VideoReason = "video_remains" | "video_missing" | "unconfirmed" | "record_failed";

/** 영상이 남아 있거나 지우기 시작한 적이 없어서 표시를 풀어도 되는 이유. 표시를 풀면 다시 켤 수 있다. */
const VIDEO_RELEASED: VideoReason[] = ["video_remains", "video_missing"];

type VideoResult = { erased_photo_ids: string[]; failed: { photo_id: string; reason: VideoReason }[] };

/** `live_videos`는 정기 실행에만 있다. "비우기"는 고른 휴지통 사진만 지운다. */
type PurgeResult = { purged_photo_ids: string[]; failed: Failure[]; live_videos?: VideoResult };

type PurgeOptions = {
  /** 이 사진들로 좁힌다. 없으면 지울 수 있는 사진 전부가 대상이다. */
  photoIds?: string[];
  /** 지금 시각(밀리초). 테스트에서만 바꾼다. */
  clock?: () => number;
};

/** 정기 실행. 비우기를 요청하지 않고 30일이 지난 휴지통 사진, 요청한 지 24시간이 지난 사진, 끈 지 30일이 넘은 라이브 포토의 영상을 지운다. `photoIds`는 테스트만 쓴다. */
export async function purgeTrash(env: Env, options: PurgeOptions = {}): Promise<PurgeResult> {
  await assertSameEnvironment(env);
  return runPurge(env, options);
}

/**
 * 맡기부터 정리까지. 환경 이름을 확인한 두 입구만 부른다. 맡기(`claimPhotos`, `claimVideos`)가 새 사진, 멈춘 실행의 사진,
 * 결과를 모르던 사진을 모두 고르므로, 이어 하는 실행도 이 확인을 지난 뒤에만 지운다.
 */
/** `requestedOnly`는 손으로 누른 비우기(`emptyTrash`)만 켠다. 켜면 30일 조건으로는 지우지 않는다. */
async function runPurge(
  env: Env,
  { photoIds, clock = Date.now, requestedOnly = false }: PurgeOptions & { requestedOnly?: boolean },
): Promise<PurgeResult> {
  const startedAt = clock();
  const runId = crypto.randomUUID();
  const cutoff = Math.floor(startedAt / 1000) - TRASH_SECONDS;
  // 다른 파일은 `Env`의 좁은 타입 때문에 지우기를 부를 수 없다.
  const bucket = env.BUCKET as R2Bucket;

  const erase = async (keys: string | string[]): Promise<Sent> => {
    if (clock() - startedAt > RUN_SECONDS * 1000) {
      console.error("실행 시간이 지나 지우지 않았다");
      return "refused";
    }
    try {
      await bucket.delete(keys);
      return "answered";
    } catch (error) {
      logError(error);
      return refusedByPolicy(error) ? "refused" : "unknown";
    }
  };

  const result: PurgeResult = { purged_photo_ids: [], failed: [] };
  const claimed = await claimPhotos(env.DB, { runId, startedAt, cutoff, photoIds, requestedOnly });
  for (let start = 0; start < claimed.length; start += PHOTOS_AT_ONCE) {
    // 묶음마다 DB까지 정리한다. 실행이 죽어도 원본 없이 표시만 남는 사진이 한 묶음을 넘지 않는다.
    const group = claimed.slice(start, start + PHOTOS_AT_ONCE);
    const reasons = await eraseGroup(group);
    const erased = group.filter(({ id }) => reasons.get(id) === null).map(({ id }) => id);
    const purged = await removeRows(env.DB, runId, erased);
    const failed = group
      .filter(({ id }) => !purged.includes(id))
      .map(({ id }) => ({ photo_id: id, reason: reasons.get(id) ?? ("record_failed" as const) }));
    // 기록하지 못해도 표시가 남을 뿐이라 나머지 묶음을 계속한다.
    await recordFailures(env.DB, runId, failed).catch(logError);
    result.purged_photo_ids.push(...purged);
    result.failed.push(...failed);
  }
  if (photoIds === undefined) result.live_videos = await eraseOffVideos();
  return result;

  /** 사진마다 다 지웠으면 null, 아니면 이유. */
  async function eraseGroup(group: ClaimedPhoto[]): Promise<Map<string, Reason | null>> {
    /** 원본이 있으면 true, 없으면 false, 확인하지 못했으면 undefined. */
    const present = new Map(
      await Promise.all(
        group.map(async ({ id, r2_key }) => {
          const original = await bucket.head(r2_key).catch(logError);
          return [id, original === undefined ? undefined : original !== null] as const;
        }),
      ),
    );
    const erasable = group.filter(
      ({ id, purge_erasing_at }) => present.get(id) || (present.get(id) === false && purge_erasing_at !== null),
    );
    const started = await startErasing(env.DB, {
      runId,
      cutoff,
      requestedOnly,
      now: toUtcSeconds(clock()),
      ids: erasable.map(({ id }) => id),
    }).catch(logError);

    return new Map(
      await Promise.all(
        group.map(async (photo) => {
          const erasing = started?.has(photo.id) ?? false;
          const reason = erasing
            ? await eraseFiles(bucket, erase, photo).catch((error) => {
                logError(error);
                return "unconfirmed" as const;
              })
            : reasonToSkip(present.get(photo.id), photo);
          return [photo.id, reason] as const;
        }),
      ),
    );
  }

  /**
   * 끈 지 30일이 넘은 영상만 지우고 `live_video_key`를 비운다. 사진째 지우기와 같은 표시와 순서를 쓴다.
   * 표시(`purge_run_id`) → 영상이 있는지 확인 → 지우기 시작 기록(`purge_erasing_at`) → 영상 → 영상이 없는지 확인 → 키 비우기.
   * 맡은 동안에는 다시 켜기, 되돌리기, 휴지통이 `photo_purging`으로 막힌다.
   */
  async function eraseOffVideos(): Promise<VideoResult> {
    const claimed = await claimVideos(env.DB, { runId, startedAt, cutoff });
    if (claimed.length === 0) return { erased_photo_ids: [], failed: [] };
    /** 영상이 있으면 true, 없으면 false, 확인하지 못했으면 undefined. 같은 영상을 다른 사진이 쓰면 볼 필요가 없다. */
    const present = new Map(
      await Promise.all(
        claimed.map(async ({ id, erase_key }) => {
          const video = erase_key === null ? null : await bucket.head(erase_key).catch(logError);
          return [id, video === undefined ? undefined : video !== null] as const;
        }),
      ),
    );
    const erasable = claimed.filter(
      ({ id, erase_key, purge_erasing_at }) =>
        erase_key === null || present.get(id) || (present.get(id) === false && purge_erasing_at !== null),
    );
    const started = await startErasingVideos(env.DB, {
      runId,
      cutoff,
      now: toUtcSeconds(clock()),
      ids: erasable.map(({ id }) => id),
    }).catch(logError);

    const reasons = new Map(
      await Promise.all(
        claimed.map(async ({ id, erase_key, purge_erasing_at }) => {
          if (!(started?.has(id) ?? false)) return [id, reasonToSkipVideo(present.get(id), purge_erasing_at)] as const;
          if (erase_key === null) return [id, null] as const;
          const reason = await eraseVideo(bucket, erase, erase_key).catch((error) => {
            logError(error);
            return "unconfirmed" as const;
          });
          return [id, reason] as const;
        }),
      ),
    );
    const done = claimed.filter(({ id }) => reasons.get(id) === null).map(({ id }) => id);
    const notDone = claimed.flatMap(({ id }) => {
      const reason = reasons.get(id);
      return reason === null || reason === undefined ? [] : [{ photo_id: id, reason }];
    });
    const cleared = (await finishVideos(env.DB, runId, done, notDone).catch(logError)) ?? [];
    const failed = claimed
      .filter(({ id }) => !cleared.includes(id))
      .map(({ id }) => ({ photo_id: id, reason: reasons.get(id) ?? ("record_failed" as const) }));
    return { erased_photo_ids: cleared, failed };
  }
}

/** 지우기를 요청하지 않은 사진의 이유. */
function reasonToSkip(present: boolean | undefined, { purge_erasing_at }: ClaimedPhoto): Reason {
  if (present) return "original_remains";
  return present === false && purge_erasing_at === null ? "original_missing" : "unconfirmed";
}

/** 요청 알림을 기다리는 시간. APNs가 답하지 않아도 비우기 응답이 이보다 오래 밀리지 않는다. */
const PUSH_WAIT_MS = 5_000;

type EmptyOptions = {
  /** 요청을 처음 남겼을 때 알림을 보낼 곳. 없으면 보내지 않는다(로컬, 푸시 키가 빈 환경). */
  sender?: PushSender;
  /** 지금 시각(밀리초). 테스트에서만 바꾼다. */
  clock?: () => number;
};

/**
 * "비우기". 30일을 기다리지 않는다는 요청을 남기고, 요청한 지 24시간(`PURGE_WAIT_SECONDS`)이 지난 사진만 지운다.
 * 처음 보낸 요청은 아무것도 지우지 않는다. 버린 지 30일이 지난 사진도 같다. 24시간 뒤 앱이 같은 사진으로 다시 보내면 그때 지운다.
 * prod에는 예약 실행이 없어 다시 보내는 요청이 지우는 유일한 길이다(소유자 결정 2026-12-27).
 * 요청을 새로 남긴 사진이 있으면 등록된 모든 기기에 알린다. 훔친 세션으로 비워도 소유자가 24시간 안에 되살릴 수 있게 하려는 것이다.
 * 복구하면 요청이 비워져서(`changes.ts`), 다시 요청하면 24시간을 처음부터 기다린다.
 * 이번에 지우지 못한 사진은 요청이 남아 있어 다음 실행이 다시 기다리지 않는다.
 *
 * 되돌릴 수 없어서 한 장이어도 장 수를 확인받는다. 확인과 쓰기를 한 트랜잭션에 둔다.
 * 나누면 그 사이에 복구한 사진까지 지운다. 화면에 있던 사진의 id로만 지우므로 확인한 뒤 들어온 사진은 남는다.
 * 화면에서 본 `deleted_at`도 같아야 한다. 늦게 다시 도착한 요청이, 복구했다가 다시 버린 사진을 30일 없이 지우지 않게 한다.
 */
export async function emptyTrash(
  env: Env,
  photos: { id: string; deleted_at: string }[],
  confirmedCount: number | undefined,
  { sender, clock = Date.now }: EmptyOptions = {},
) {
  // 비우기 요청(`purge_requested_at`)을 남기기 전에 본다. 멈춘 실행은 사진의 어떤 칸도 바꾸지 않는다.
  await assertSameEnvironment(env);
  const seen = JSON.stringify(photos);
  // 앱이 시각을 다시 적으면서 밀리초나 시간대 표기가 달라질 수 있어 초로 바꿔 비교한다.
  const sameTrash = "unixepoch(p.deleted_at) = unixepoch(s.value ->> 'deleted_at')";
  const now = clock();
  type Seen = { id: string; found: 0 | 1; in_trash: 0 | 1; same_trash: 0 | 1 | null; requested_at: string | null };
  const [found] = await env.DB.batch<Seen>([
    // 요청을 남기기 전의 값을 읽는다. `requested_at`이 비어 있던 사진이 이번에 새로 요청한 사진이다.
    env.DB
      .prepare(
        `SELECT s.value ->> 'id' AS id, p.id IS NOT NULL AS found, p.deleted_at IS NOT NULL AS in_trash,
           ${sameTrash} AS same_trash, p.purge_requested_at AS requested_at
         FROM json_each(?) s LEFT JOIN photos p ON p.id = s.value ->> 'id'`,
      )
      .bind(seen),
    env.DB
      .prepare(
        `UPDATE photos SET purge_requested_at = ifnull(purge_requested_at, ?2)
         WHERE id IN (SELECT value ->> 'id' FROM json_each(?1)) AND json_array_length(?1) = ?3 AND ?3 = (
           SELECT count(*) FROM json_each(?1) s JOIN photos p ON p.id = s.value ->> 'id' WHERE ${sameTrash})`,
      )
      .bind(seen, toUtcSeconds(now), confirmedCount ?? null),
  ]);

  const rows = found!.results;
  const reject = (status: 404 | 409, code: string, wrong: typeof rows) => {
    if (wrong.length > 0) throw new ApiError(status, code, { photo_ids: wrong.map(({ id }) => id) });
  };
  reject(404, "photo_not_found", rows.filter((row) => row.found === 0));
  reject(409, "not_in_trash", rows.filter((row) => row.in_trash === 0));
  reject(409, "trashed_again", rows.filter((row) => row.same_trash !== 1));
  if (confirmedCount !== photos.length) {
    throw new ApiError(409, "confirmation_required", { target_count: photos.length });
  }

  const requested = rows.filter((row) => row.requested_at === null).length;
  const notified = requested === 0 ? 0 : await notifyRequested(env.DB, sender, requested, now);
  // 30일이 지난 사진도 30일 조건으로 지우지 않는다. 화면과 알림이 "24시간 뒤, 그 전에 복구하면 취소"라고 약속해서다.
  const result = await runPurge(env, { photoIds: photos.map(({ id }) => id), clock, requestedOnly: true });
  // 아직 기다리는 사진. 방금 요청했거나, 요청한 지 24시간이 지나지 않았다. `purgeable`처럼 정확히 24시간이면 아직이다.
  // 이번 실행이 맡은 사진은 빼서, 네 장 수를 더하면 보낸 장 수를 넘지 않는다.
  const handled = new Set([...result.purged_photo_ids, ...result.failed.map(({ photo_id }) => photo_id)]);
  const waiting = rows.filter(
    (row) =>
      !handled.has(row.id) &&
      (row.requested_at === null || !(Date.parse(row.requested_at) < now - PURGE_WAIT_SECONDS * 1000)),
  ).length;
  return {
    ...result,
    /** 이번에 요청을 새로 남긴 장 수. 0이면 알림을 보내지 않았다. */
    requested_count: requested,
    /** 요청한 지 24시간이 지나지 않아 이번에 지우지 않은 장 수. `GET /photos/trash`의 `purge_after`가 지난 뒤 다시 보낸다. */
    waiting_count: waiting,
    /** 요청 알림을 받은 기기 수. 요청을 새로 남겼는데 0이면 알릴 기기가 없었거나 보내지 못했다. */
    notified_device_count: notified,
    /** 기다림이 끝났는데 이번 실행이 맡지 않은 장 수. 한 번에 처리하는 장 수를 넘었거나 다른 실행이 지우는 중이다. */
    not_attempted_count: Math.max(0, photos.length - waiting - result.purged_photo_ids.length - result.failed.length),
  };
}

/**
 * 요청은 이미 남겼으므로 알림이 실패하거나 늦어도 비우기 응답을 막지 않는다. 받은 기기 수를 준다.
 * 실패는 로그에만 남는다. 앱은 `notified_device_count`가 0인 것으로 안다.
 */
async function notifyRequested(db: D1Database, sender: PushSender | undefined, count: number, now: number): Promise<number> {
  if (!sender) return 0;
  const late = new Promise<number>((resolve) => setTimeout(() => resolve(0), PUSH_WAIT_MS));
  return Promise.race([notifyPurgeRequested(db, sender, { count, now }), late]).catch((error) => {
    logMessage("비우기 요청 알림을 보내지 못했다", error);
    return 0;
  });
}

type Claim = { runId: string; startedAt: number; cutoff: number; photoIds: string[] | undefined; requestedOnly: boolean };

/**
 * 지울 사진을 고르는 것과 표시를 한 문장으로 한다. 나누면 그 사이에 복구한 사진을 지우거나 두 실행이 같은 사진을 맡는다.
 * 실패한 지 오래된 사진부터 다시 맡아서, 잠긴 사진이 많아도 나머지가 밀리지 않는다.
 */
async function claimPhotos(db: D1Database, { runId, startedAt, cutoff, photoIds, requestedOnly }: Claim): Promise<ClaimedPhoto[]> {
  const { results } = await db
    .prepare(
      `UPDATE photos SET purge_run_id = ?1, purge_attempted_at = ?2, purge_error = NULL
       WHERE id IN (
         SELECT id FROM photos
         WHERE ${purgeable("?3", requestedOnly)}
           AND (purge_run_id IS NULL OR unixepoch(purge_attempted_at) < unixepoch(?2) - ${TAKEOVER_SECONDS})
           AND (?4 IS NULL OR id IN (SELECT value FROM json_each(?4)))
         ORDER BY purge_attempted_at, deleted_at, id LIMIT ${PHOTOS_PER_RUN})
       RETURNING id, r2_key, thumb_sm_key, thumb_lg_key, purge_erasing_at,
         iif(EXISTS (SELECT 1 FROM photos o WHERE o.live_video_key = photos.live_video_key AND o.id <> photos.id),
           NULL, live_video_key) AS live_video_key`,
    )
    .bind(runId, toUtcSeconds(startedAt), cutoff, photoIds === undefined ? null : JSON.stringify(photoIds))
    .all<ClaimedPhoto>();
  return results;
}

type Start = { runId: string; cutoff: number; now: string; ids: string[] };

/**
 * 지우기 직전에 다시 확인하면서 지우기 시작했다고 남긴다. 여기서 돌려준 사진만 지운다.
 * 표시를 보지 않고 복구하는 코드가 생기거나 손으로 DB를 고쳐도 그 사진은 빠진다.
 * 이 기록이 있어야 다음 실행이 "앞 실행이 원본을 지웠다"와 "원본이 처음부터 없었다"를 구분한다.
 */
async function startErasing(
  db: D1Database,
  { runId, cutoff, requestedOnly, now, ids }: Start & { requestedOnly: boolean },
): Promise<Set<string>> {
  if (ids.length === 0) return new Set();
  const { results } = await db
    .prepare(
      `UPDATE photos SET purge_erasing_at = ifnull(purge_erasing_at, ?4)
       WHERE id IN (SELECT value FROM json_each(?1)) AND purge_run_id = ?2 AND ${purgeable("?3", requestedOnly)} RETURNING id`,
    )
    .bind(JSON.stringify(ids), runId, cutoff, now)
    .all<{ id: string }>();
  return new Set(results.map(({ id }) => id));
}

/**
 * 지우기 요청이 어떻게 끝났는지.
 * - `answered`: R2가 에러 없이 답했다. 그 뒤에 남은 파일은 이 요청으로 지워지지 않는다
 * - `refused`: 지우지 않은 것이 분명하다. 버킷 정책이 거절했거나(`refusedByPolicy`) 실행 시간이 지나 보내지 않았다
 * - `unknown`: 시간 초과, 연결 끊김, 모르는 오류. R2에 닿았다면 바로 뒤의 확인보다 늦게 지워질 수 있다
 */
type Sent = "answered" | "refused" | "unknown";

/**
 * R2 바인딩은 `Error("delete: <설명> (<코드>)")`를 던진다(workerd `r2-rpc.c++`의 `throwIfError`). `code` 속성은 없다.
 * 10069는 버킷 정책이 막아 지우지 않은 파일이다. staging에서 본 메시지는 "delete: The object is locked by the bucket policy. (10069)"다.
 * 나중에 바인딩이 `code`를 실어 던지게 바뀌어도 알아보게 둘 다 본다. 모양이 다르면 거절로 보지 않는다(`unknown`).
 */
function refusedByPolicy(error: unknown): boolean {
  if (!(error instanceof Error)) return false;
  return (error as { code?: unknown }).code === 10069 || /^delete: .* \(10069\)$/s.test(error.message);
}

/**
 * 다 지웠으면 null. 지우기 요청의 성공이나 실패를 믿지 않고 파일이 남았는지 다시 확인한다.
 * 실패로 보여도 지워졌을 수 있고, R2의 S3 API는 여러 개를 지울 때 잠긴 파일이 있어도 200을 준다.
 * 원본이 남았어도 요청의 결과를 모르면 `unconfirmed`라 표시를 풀지 않는다. 풀면 복구한 뒤에 원본이 지워질 수 있다.
 */
async function eraseFiles(
  bucket: R2Bucket,
  erase: (keys: string | string[]) => Promise<Sent>,
  photo: ClaimedPhoto,
): Promise<Reason | null> {
  const sent = await erase(photo.r2_key);
  if ((await bucket.head(photo.r2_key)) !== null) return sent === "unknown" ? "unconfirmed" : "original_remains";

  // 영상은 원본이 없어진 뒤에 지운다. 원본이 잠겨 남으면 사진을 복구할 수 있고, 그때 영상도 있어야 한다.
  // 여기서부터는 원본이 없어 복구할 수 없으므로, 요청의 결과와 상관없이 남은 것이 있으면 표시를 남긴다.
  const rest = [photo.thumb_sm_key, photo.thumb_lg_key, ...(photo.live_video_key === null ? [] : [photo.live_video_key])];
  await erase(rest);
  const remaining = await Promise.all(rest.map((key) => bucket.head(key)));
  return remaining.some((thumb) => thumb !== null) ? "thumbs_remain" : null;
}

/** 지우기를 요청하지 않은 영상의 이유. */
function reasonToSkipVideo(present: boolean | undefined, purgeErasingAt: string | null): VideoReason {
  if (present) return "video_remains";
  return present === false && purgeErasingAt === null ? "video_missing" : "unconfirmed";
}

type VideoClaim = { runId: string; startedAt: number; cutoff: number };

/**
 * 영상을 지울 사진을 고르는 것과 표시를 한 문장으로 한다. 나누면 그 사이에 다시 켠 사진의 영상을 지운다.
 * 같은 영상을 쓰는 다른 사진이 있는지도 여기서 본다. 맡은 뒤에는 그 영상을 쓰는 사진이 새로 기록되지 않는다(`routes/photos.ts`).
 */
async function claimVideos(db: D1Database, { runId, startedAt, cutoff }: VideoClaim): Promise<ClaimedVideo[]> {
  const { results } = await db
    .prepare(
      `UPDATE photos SET purge_run_id = ?1, purge_attempted_at = ?2
       WHERE id IN (
         SELECT id FROM photos
         WHERE ${videoOff("?3")}
           AND (purge_run_id IS NULL OR unixepoch(purge_attempted_at) < unixepoch(?2) - ${TAKEOVER_SECONDS})
         ORDER BY purge_attempted_at, live_video_off_at, id LIMIT ${VIDEOS_PER_RUN})
       RETURNING id, purge_erasing_at,
         iif(EXISTS (SELECT 1 FROM photos o WHERE o.live_video_key = photos.live_video_key AND o.id <> photos.id),
           NULL, live_video_key) AS erase_key`,
    )
    .bind(runId, toUtcSeconds(startedAt), cutoff)
    .all<ClaimedVideo>();
  return results;
}

/** `startErasing`과 같다. 지우기 직전에 끈 지 30일이 넘은 채인지 다시 보고, 돌려준 사진의 영상만 지운다. */
async function startErasingVideos(db: D1Database, { runId, cutoff, now, ids }: Start): Promise<Set<string>> {
  if (ids.length === 0) return new Set();
  const { results } = await db
    .prepare(
      `UPDATE photos SET purge_erasing_at = ifnull(purge_erasing_at, ?4)
       WHERE id IN (SELECT value FROM json_each(?1)) AND purge_run_id = ?2 AND ${videoOff("?3")} RETURNING id`,
    )
    .bind(JSON.stringify(ids), runId, cutoff, now)
    .all<{ id: string }>();
  return new Set(results.map(({ id }) => id));
}

/**
 * 다 지웠으면 null. `eraseFiles`처럼 지우기 요청의 결과를 믿지 않고 영상이 남았는지 다시 확인한다.
 * 영상이 남았어도 요청의 결과를 모르면 `unconfirmed`다. 표시를 풀면 다시 켠 뒤에 영상이 지워질 수 있다.
 */
async function eraseVideo(
  bucket: R2Bucket,
  erase: (keys: string | string[]) => Promise<Sent>,
  key: string,
): Promise<VideoReason | null> {
  const sent = await erase(key);
  if ((await bucket.head(key)) === null) return null;
  return sent === "unknown" ? "unconfirmed" : "video_remains";
}

/**
 * 영상을 지운 사진은 `live_video_key`를 비우고 표시를 푼다. 끈 시각(`live_video_off_at`)은 남긴다.
 * 나머지는 `VIDEO_RELEASED`인 사진만 표시를 푼다. 남은 사진은 영상이 없을 수 있어 표시한 지 1시간이 지나면 다음 실행이 이어서 지운다.
 * 한 `batch`라 함께 실패하고, 실패하면 모두 표시가 남는다. 지운 사진은 다음 실행이 영상이 없는 것을 보고 키를 비운다.
 */
async function finishVideos(
  db: D1Database,
  runId: string,
  erased: string[],
  failed: { photo_id: string; reason: VideoReason }[],
): Promise<string[]> {
  const rows = failed.map((failure) => ({ ...failure, released: VIDEO_RELEASED.includes(failure.reason) }));
  const [cleared] = await db.batch<{ id: string }>([
    db
      .prepare(
        `UPDATE photos SET live_video_key = NULL, purge_run_id = NULL, purge_erasing_at = NULL
         WHERE id IN (SELECT value FROM json_each(?2)) AND purge_run_id = ?1 RETURNING id`,
      )
      .bind(runId, JSON.stringify(erased)),
    db
      .prepare(
        `UPDATE photos SET purge_run_id = iif(f.value ->> 'released', NULL, purge_run_id),
           purge_erasing_at = iif(f.value ->> 'released', NULL, purge_erasing_at)
         FROM json_each(?2) f WHERE photos.id = f.value ->> 'photo_id' AND photos.purge_run_id = ?1`,
      )
      .bind(runId, JSON.stringify(rows)),
  ]);
  return cleared!.results.map(({ id }) => id);
}

/** 이번 실행이 맡은 사진만. 뒤의 문장은 모두 이 목록으로만 지운다. */
const GONE = "(SELECT id FROM photos WHERE purge_run_id = ?1 AND id IN (SELECT value FROM json_each(?2)))";

/**
 * 변경 기록의 메모에서 글(`body`)만 뺀다. 메모의 id와 시각은 남기고, 없던 메모를 뜻하는 null도 그대로 둔다.
 * 메모의 모양은 `changes.ts`의 `ATTACHED`가 정한다. 메모가 없는 기록에서는 `json_replace`가 아무것도 더하지 않는다.
 */
const withoutMemoBody = (column: "before_json" | "after_json") => `json_replace(${column}, '$.memos', json((
     SELECT json_group_object(key, json(iif(type = 'null', 'null', json_remove(value, '$.body'))))
     FROM json_each(${column}, '$.memos'))))`;

/** 사진을 가리키는 곳을 먼저 정리하고 사진을 마지막에 지운다. `photo_changes`는 기록이라 메모 글만 없애고 줄은 남긴다. */
const REMOVE_ROWS = [
  `UPDATE photo_changes SET before_json = ${withoutMemoBody("before_json")}, after_json = ${withoutMemoBody("after_json")}
   WHERE photo_id IN ${GONE}
     AND (json_type(before_json, '$.memos') IS NOT NULL OR json_type(after_json, '$.memos') IS NOT NULL)`,
  `UPDATE folders SET cover_photo_id = NULL WHERE cover_photo_id IN ${GONE}`,
  `DELETE FROM memos WHERE target_kind = 'photo' AND target_id IN ${GONE}`,
  `DELETE FROM links WHERE photo_id IN ${GONE}`,
  `DELETE FROM photo_tags WHERE photo_id IN ${GONE}`,
  // 숨긴 얼굴은 사진이 아니라 얼굴의 id로 남아서, 얼굴을 지우기 전에 찾아 지운다.
  `DELETE FROM dismissed_suggestions WHERE kind = 'hidden_face' AND target_id IN (SELECT id FROM faces WHERE photo_id IN ${GONE})`,
  `DELETE FROM faces WHERE photo_id IN ${GONE}`,
  `DELETE FROM similar_members WHERE photo_id IN ${GONE}`,
  // 대표 사진이 없어지면 남은 사진 중에서 고른다. 휴지통에 없는 것, 남기기로 한 것, 가장 비슷한 것 순이다.
  `UPDATE similar_groups SET cover_photo_id = ifnull((
     SELECT m.photo_id FROM similar_members m JOIN photos p ON p.id = m.photo_id
     WHERE m.group_id = similar_groups.id
     ORDER BY p.deleted_at IS NOT NULL, m.keep DESC, m.distance, m.photo_id LIMIT 1), cover_photo_id)
   WHERE cover_photo_id IN ${GONE}`,
  `DELETE FROM dismissed_suggestions WHERE target_id IN ${GONE}
     OR target_id IN (SELECT id FROM similar_groups WHERE cover_photo_id IN ${GONE})`,
  // 여기까지 대표 사진이 그대로면 남은 사진이 없는 묶음이다.
  `DELETE FROM similar_groups WHERE cover_photo_id IN ${GONE}`,
  `INSERT INTO purge_log (photo_id, run_id, r2_key, bytes, deleted_at, requested_at, purged_at)
   SELECT id, purge_run_id, r2_key, bytes, deleted_at, purge_requested_at, strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
   FROM photos WHERE id IN ${GONE}`,
  `DELETE FROM photos WHERE id IN ${GONE} RETURNING id`,
];

/** 실제로 없어진 사진의 id를 준다. 한꺼번에 지우다 실패하면 한 장씩 해서, 문제가 있는 사진만 남긴다. */
async function removeRows(db: D1Database, runId: string, ids: string[]): Promise<string[]> {
  if (ids.length === 0) return [];
  const remove = async (some: string[]) => {
    const results = await db.batch<{ id: string }>(
      REMOVE_ROWS.map((sql) => db.prepare(sql).bind(runId, JSON.stringify(some))),
    );
    return results.at(-1)!.results.map(({ id }) => id);
  };
  const together = await remove(ids).catch(logError);
  if (together !== undefined) return together;
  const purged: string[] = [];
  for (const id of ids) purged.push(...((await remove([id]).catch(logError)) ?? []));
  return purged;
}

/**
 * 이유를 남기고, `RELEASED`인 사진만 표시를 풀어 복구할 수 있게 한다.
 * 나머지는 원본이 없을 수 있어 표시를 남기고 다음 실행이 이어서 지운다.
 */
async function recordFailures(db: D1Database, runId: string, failed: Failure[]): Promise<void> {
  if (failed.length === 0) return;
  const rows = failed.map((failure) => ({ ...failure, released: RELEASED.includes(failure.reason) }));
  await db
    .prepare(
      `UPDATE photos SET purge_error = f.value ->> 'reason',
         purge_run_id = iif(f.value ->> 'released', NULL, purge_run_id),
         purge_erasing_at = iif(f.value ->> 'released', NULL, purge_erasing_at)
       FROM json_each(?2) f WHERE photos.id = f.value ->> 'photo_id' AND photos.purge_run_id = ?1`,
    )
    .bind(runId, JSON.stringify(rows))
    .run();
}

/** 비우기를 할 수 있는 환경 이름. 버킷 파일과 DB에 이 글자 그대로 적는다. 대소문자도 같아야 한다. */
const ENVIRONMENTS = ["local", "staging", "prod"];

/** 이 크기를 넘는 파일은 환경 이름이 아니다. 읽지 않고 모르는 값으로 본다. */
const LABEL_MAX_BYTES = 64;

/** 한쪽에서 읽은 환경 이름. 로그에는 정해 둔 이름만 찍고, 모르는 값은 글자를 찍지 않는다. */
type Label = { name: string } | "missing" | "unreadable" | "unknown";

/**
 * 버킷의 `ENVIRONMENT_KEY` 파일과 DB의 `environment` 표에 적힌 이름이 정해 둔 이름이고 서로 같은지 본다.
 * 없음, 읽기 실패, 모르는 값, 다름은 모두 로그에 어느 쪽인지 남기고 503 `environment_unverified`를 던진다.
 * Worker 설정도 견준다. 로컬 설정(`LOCAL_DEV`)이면 local이어야 하고, 아니면 local이 아니어야 한다.
 * 묶음(바인딩)은 배포할 때 정해지고 실행 중에 바뀌지 않아서 시작할 때 한 번 본다.
 * 파일 끝의 줄바꿈과 앞뒤 공백은 뺀다. 손으로 만든 파일에 흔히 붙고, 빼도 다른 이름과 헷갈리지 않는다.
 */
async function assertSameEnvironment(env: Env): Promise<void> {
  const [db, bucket] = await Promise.all([readDbLabel(env.DB), readBucketLabel(env.BUCKET as R2Bucket)]);
  const worker = env.LOCAL_DEV === "1" ? "local" : "local이 아닌 환경";
  if (typeof db === "object" && typeof bucket === "object" && db.name === bucket.name) {
    if ((db.name === "local") === (env.LOCAL_DEV === "1")) return;
  }
  const show = (label: Label) =>
    typeof label === "object" ? label.name : { missing: "없음", unreadable: "읽지 못함", unknown: "모르는 값" }[label];
  console.error(`환경 이름이 맞지 않아 휴지통 비우기를 멈췄다: DB ${show(db)}, 버킷 ${show(bucket)}, Worker 설정 ${worker}`);
  throw new ApiError(503, "environment_unverified");
}

async function readDbLabel(db: D1Database): Promise<Label> {
  try {
    const { results } = await db.prepare("SELECT name FROM environment").all<{ name: unknown }>();
    if (results.length === 0) return "missing";
    return toLabel(results.length === 1 ? results[0]!.name : undefined);
  } catch (error) {
    logMessage("DB의 환경 이름을 읽지 못했다", error);
    return "unreadable";
  }
}

async function readBucketLabel(bucket: R2Bucket): Promise<Label> {
  try {
    const file = await bucket.get(ENVIRONMENT_KEY);
    if (file === null) return "missing";
    if (file.size > LABEL_MAX_BYTES) {
      await file.body.cancel();
      return "unknown";
    }
    return toLabel(await file.text());
  } catch (error) {
    logMessage("버킷의 환경 이름을 읽지 못했다", error);
    return "unreadable";
  }
}

/** 에러 객체를 그대로 찍으면 붙어 있는 값(주소, 키)까지 남아서 메시지만 찍는다(`runSteps`와 같다). */
function logMessage(what: string, error: unknown) {
  console.error(`${what}: ${error instanceof Error ? error.message : "unknown"}`);
}

function toLabel(value: unknown): Label {
  const name = typeof value === "string" ? value.trim() : undefined;
  return name !== undefined && ENVIRONMENTS.includes(name) ? { name } : "unknown";
}

function logError(error: unknown): undefined {
  console.error(error);
}
