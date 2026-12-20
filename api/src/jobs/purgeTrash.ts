import type { Env } from "../env.ts";
import { ApiError } from "../errors.ts";
import { toUtcSeconds } from "../validate.ts";

/**
 * R2의 파일을 지우는 유일한 코드(AGENTS.md 0-2). 앱에 있는 사진이 유일한 사본일 수 있어서,
 * 확신할 수 없으면 지우지 않고 다음 실행으로 넘긴다. 실패해도 버킷 잠금은 건드리지 않는다.
 *
 * 표시(`purge_run_id`) → 원본 → 썸네일 → 사진 정보 순서로 지운다. 사진 정보를 마지막에 지우므로
 * 어디서 멈춰도 무엇을 지우던 중인지 DB에 남고, 다음 실행이 같은 사진을 처음부터 다시 해도 결과가 같다.
 */

const TRASH_SECONDS = 30 * 24 * 60 * 60;

/**
 * 한 번에 처리하는 장 수. 한 장에 R2 요청을 5번까지 쓰고, D1 문장은 batch 안까지 모두 세어 40개 안쪽이다.
 * Worker 무료 플랜의 한도(실행마다 Cloudflare 서비스 요청 1,000번, D1 쿼리 50개)보다 작게 둔다.
 */
const PHOTOS_PER_RUN = 100;

/** 동시에 지우는 장 수. Worker는 연결을 동시에 6개까지만 연다. */
const PHOTOS_AT_ONCE = 5;

/** 이 시간이 지나면 R2에 새로 지우기를 요청하지 않는다. */
const RUN_SECONDS = 5 * 60;

/**
 * 멈춘 실행의 표시를 다음 실행이 넘겨받기까지 기다리는 시간. `RUN_SECONDS`보다 훨씬 길어야 한다.
 * 먼저 온 실행이 아직 지우는 중이면, 나중 실행이 "원본이 남아 있다"고 보고 표시를 푼 뒤에 원본이 지워질 수 있다.
 */
const TAKEOVER_SECONDS = 60 * 60;

/** 휴지통에 있고, 30일이 지났거나 사용자가 "지금 비우기"를 확인했다. 정확히 30일인 사진은 아직 지우지 않는다. */
const purgeable = (cutoff: string) => `deleted_at IS NOT NULL
  AND (purge_requested_at IS NOT NULL OR unixepoch(deleted_at) < ${cutoff})`;

type ClaimedPhoto = { id: string; r2_key: string; thumb_sm_key: string; thumb_lg_key: string };

type Failure = {
  photo_id: string;
  /**
   * - `original_remains`: 원본이 남아 있다. 버킷 잠금이면 잠금이 풀린 뒤에 지워진다
   * - `unconfirmed`: 원본이나 썸네일이 지워졌는지 확인하지 못했다
   * - `thumbs_remain`: 원본은 지웠고 썸네일이 남았다
   * - `record_failed`: 파일은 다 지웠고 사진 정보가 남았다
   */
  reason: "original_remains" | "unconfirmed" | "thumbs_remain" | "record_failed";
};

type PurgeResult = { purged_photo_ids: string[]; failed: Failure[] };

type PurgeOptions = {
  /** 이 사진들로 좁힌다. 없으면 지울 수 있는 사진 전부가 대상이다. */
  photoIds?: string[];
  /** 지금 시각(밀리초). 테스트에서만 바꾼다. */
  clock?: () => number;
};

export async function purgeTrash(env: Env, { photoIds, clock = Date.now }: PurgeOptions = {}): Promise<PurgeResult> {
  const startedAt = clock();
  const runId = crypto.randomUUID();
  const cutoff = Math.floor(startedAt / 1000) - TRASH_SECONDS;
  // 다른 파일은 `Env`의 좁은 타입 때문에 지우기를 부를 수 없다.
  const bucket = env.BUCKET as R2Bucket;

  const erase = async (keys: string | string[]) => {
    if (clock() - startedAt > RUN_SECONDS * 1000) throw new Error("실행 시간이 지나 지우지 않았다");
    await bucket.delete(keys);
  };

  const claimed = await claimPhotos(env.DB, { runId, startedAt, cutoff, photoIds });
  const erased: string[] = [];
  const failed: Failure[] = [];
  for (let start = 0; start < claimed.length; start += PHOTOS_AT_ONCE) {
    const group = claimed.slice(start, start + PHOTOS_AT_ONCE);
    // 여기서 DB 오류로 멈추면 앞에서 지운 사진의 기록까지 다음 실행으로 밀리므로, 확인하지 못한 묶음만 건너뛴다.
    const stillMine = await findStillMine(env.DB, { runId, cutoff, ids: group.map(({ id }) => id) }).catch(logError);
    await Promise.all(
      group.map(async (photo) => {
        const reason = await eraseFiles(bucket, erase, photo, stillMine?.has(photo.id) ?? false).catch((error) => {
          logError(error);
          return "unconfirmed" as const;
        });
        if (reason === null) erased.push(photo.id);
        else failed.push({ photo_id: photo.id, reason });
      }),
    );
  }

  const purged = await removeRows(env.DB, runId, erased);
  failed.push(
    ...erased.filter((id) => !purged.includes(id)).map((id) => ({ photo_id: id, reason: "record_failed" as const })),
  );
  await recordFailures(env.DB, runId, failed);
  return { purged_photo_ids: purged, failed };
}

/**
 * "지금 비우기". 30일을 기다리지 않는다는 요청을 남긴 뒤 바로 한 번 실행한다.
 * 이번에 지우지 못한 사진은 요청이 남아 있어 다음 실행이 30일을 다시 기다리지 않는다.
 *
 * 되돌릴 수 없어서 한 장이어도 장 수를 확인받는다. 확인과 쓰기를 한 트랜잭션에 둔다.
 * 나누면 그 사이에 복구한 사진까지 지운다. 화면에 있던 사진의 id로만 지우므로 확인한 뒤 들어온 사진은 남는다.
 */
export async function emptyTrash(env: Env, photoIds: string[], confirmedCount: number | undefined) {
  const ids = JSON.stringify(photoIds);
  const [found] = await env.DB.batch<{ id: string; in_trash: 0 | 1 }>([
    env.DB
      .prepare("SELECT id, deleted_at IS NOT NULL AS in_trash FROM photos WHERE id IN (SELECT value FROM json_each(?))")
      .bind(ids),
    env.DB
      .prepare(
        `UPDATE photos SET purge_requested_at = ifnull(purge_requested_at, ?2)
         WHERE id IN (SELECT value FROM json_each(?1)) AND json_array_length(?1) = ?3 AND ?3 = (
           SELECT count(*) FROM photos WHERE id IN (SELECT value FROM json_each(?1)) AND deleted_at IS NOT NULL)`,
      )
      .bind(ids, toUtcSeconds(Date.now()), confirmedCount ?? null),
  ]);

  const inTrash = new Map(found!.results.map(({ id, in_trash }) => [id, in_trash === 1]));
  const missing = photoIds.filter((id) => !inTrash.has(id));
  if (missing.length > 0) throw new ApiError(404, "photo_not_found", { photo_ids: missing });
  const restored = photoIds.filter((id) => !inTrash.get(id));
  if (restored.length > 0) throw new ApiError(409, "not_in_trash", { photo_ids: restored });
  if (confirmedCount !== photoIds.length) {
    throw new ApiError(409, "confirmation_required", { target_count: photoIds.length });
  }

  const result = await purgeTrash(env, { photoIds });
  return {
    ...result,
    /** 요청은 남겼지만 이번 실행이 맡지 않은 장 수. 한 번에 처리하는 장 수를 넘었거나 다른 실행이 지우는 중이다. */
    not_attempted_count: photoIds.length - result.purged_photo_ids.length - result.failed.length,
  };
}

type Claim = { runId: string; startedAt: number; cutoff: number; photoIds: string[] | undefined };

/**
 * 지울 사진을 고르는 것과 표시를 한 문장으로 한다. 나누면 그 사이에 복구한 사진을 지우거나 두 실행이 같은 사진을 맡는다.
 * 실패한 지 오래된 사진부터 다시 맡아서, 잠긴 사진이 많아도 나머지가 밀리지 않는다.
 */
async function claimPhotos(db: D1Database, { runId, startedAt, cutoff, photoIds }: Claim): Promise<ClaimedPhoto[]> {
  const { results } = await db
    .prepare(
      `UPDATE photos SET purge_run_id = ?1, purge_attempted_at = ?2, purge_error = NULL
       WHERE id IN (
         SELECT id FROM photos
         WHERE ${purgeable("?3")}
           AND (purge_run_id IS NULL OR unixepoch(purge_attempted_at) < unixepoch(?2) - ${TAKEOVER_SECONDS})
           AND (?4 IS NULL OR id IN (SELECT value FROM json_each(?4)))
         ORDER BY purge_attempted_at, deleted_at, id LIMIT ${PHOTOS_PER_RUN})
       RETURNING id, r2_key, thumb_sm_key, thumb_lg_key`,
    )
    .bind(runId, toUtcSeconds(startedAt), cutoff, photoIds === undefined ? null : JSON.stringify(photoIds))
    .all<ClaimedPhoto>();
  return results;
}

/** 지우기 직전에 다시 읽는다. 표시를 확인하지 않고 복구하는 코드가 생기거나 손으로 DB를 고쳐도 그 사진은 지우지 않는다. */
async function findStillMine(db: D1Database, { runId, cutoff, ids }: { runId: string; cutoff: number; ids: string[] }) {
  const { results } = await db
    .prepare(
      `SELECT id FROM photos WHERE id IN (SELECT value FROM json_each(?1)) AND purge_run_id = ?2 AND ${purgeable("?3")}`,
    )
    .bind(JSON.stringify(ids), runId, cutoff)
    .all<{ id: string }>();
  return new Set(results.map(({ id }) => id));
}

/**
 * 다 지웠으면 null. 지우기 요청의 성공이나 실패를 믿지 않고 파일이 남았는지 다시 확인한다.
 * 실패로 보여도 지워졌을 수 있고, R2의 S3 API는 여러 개를 지울 때 잠긴 파일이 있어도 200을 준다.
 */
async function eraseFiles(
  bucket: R2Bucket,
  erase: (keys: string | string[]) => Promise<void>,
  photo: ClaimedPhoto,
  mayErase: boolean,
): Promise<Failure["reason"] | null> {
  if (mayErase) await erase(photo.r2_key).catch(logError);
  if ((await bucket.head(photo.r2_key)) !== null) return "original_remains";
  if (!mayErase) return "unconfirmed";

  const thumbs = [photo.thumb_sm_key, photo.thumb_lg_key];
  await erase(thumbs).catch(logError);
  const remaining = await Promise.all(thumbs.map((key) => bucket.head(key)));
  return remaining.some((thumb) => thumb !== null) ? "thumbs_remain" : null;
}

/** 이번 실행이 맡은 사진만. 뒤의 문장은 모두 이 목록으로만 지운다. */
const GONE = "(SELECT id FROM photos WHERE purge_run_id = ?1 AND id IN (SELECT value FROM json_each(?2)))";

/** 사진을 가리키는 곳을 먼저 정리하고 사진을 마지막에 지운다. `photo_changes`는 기록이라 남긴다. */
const REMOVE_ROWS = [
  `UPDATE folders SET cover_photo_id = NULL WHERE cover_photo_id IN ${GONE}`,
  `DELETE FROM memos WHERE target_kind = 'photo' AND target_id IN ${GONE}`,
  `DELETE FROM links WHERE photo_id IN ${GONE}`,
  `DELETE FROM photo_tags WHERE photo_id IN ${GONE}`,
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
 * 이유를 남기고, 원본이 남아 있는 사진만 표시를 풀어 복구할 수 있게 한다.
 * 나머지는 원본이 없을 수 있어 표시를 남기고 다음 실행이 이어서 지운다.
 */
async function recordFailures(db: D1Database, runId: string, failed: Failure[]): Promise<void> {
  if (failed.length === 0) return;
  await db
    .prepare(
      `UPDATE photos SET purge_error = f.value ->> 'reason',
         purge_run_id = iif(f.value ->> 'reason' = 'original_remains', NULL, purge_run_id)
       FROM json_each(?2) f WHERE photos.id = f.value ->> 'photo_id' AND photos.purge_run_id = ?1`,
    )
    .bind(runId, JSON.stringify(failed))
    .run();
}

function logError(error: unknown): undefined {
  console.error(error);
}
