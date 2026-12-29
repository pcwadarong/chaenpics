import { Hono } from "hono";
import { z } from "zod";
import { apnsSenderFor } from "../apns.ts";
import { changeOnce, changePhotos } from "../changes.ts";
import { assertEditFits, editsMatch, explainEditBlocked, normalizeEdit, type Edit, type EditCheck } from "../edit.ts";
import type { AppEnv } from "../env.ts";
import { ApiError } from "../errors.ts";
import { emptyTrash } from "../jobs/purgeTrash.ts";
import { mapPage } from "../page.ts";
import {
  assertFoldersExist,
  assertNotPurging,
  findPhotos,
  LIVE_FOLDER,
  LIVE_FOLDER_IDS,
  newPhoto,
  photoEdits,
  readPhotoPage,
  toColumns,
  toPhoto,
  toTrashedPhoto,
  type PhotoRow,
} from "../photo.ts";
import { assertStored, findStorageKeys, liveVideoKey, signDownload } from "../storage.ts";
import { changeId, MAX_PHOTOS, nowUtc, parseBody, photoIds, unique } from "../validate.ts";
import { INBOX_FOLDER_ID } from "./folders.ts";

const KEY_COLUMNS = {
  original: "r2_key",
  thumb_sm: "thumb_sm_key",
  thumb_lg: "thumb_lg_key",
  live_video: "live_video_key",
} as const;

/** 사진 앱이 주는 라이브 포토의 영상은 늘 QuickTime이다(`liveVideoKey`). */
const fileType = (file: keyof typeof KEY_COLUMNS, mime: string) =>
  ({ original: originalType(mime), thumb_sm: "image/jpeg", thumb_lg: "image/jpeg", live_video: "video/quicktime" })[file];

/**
 * 원본을 이 형식으로만 준다. mime은 앱이 보낸 글자 그대로라 무엇이든 올 수 있고, SVG처럼 스크립트를 담는 형식도 `image/`로 시작한다.
 * 여기에 없는 형식(카메라마다 다른 RAW 등)도 받을 수는 있고, 앱은 형식을 사진 정보에서 읽는다.
 */
const SERVED_TYPES = [
  ...["image/heic", "image/heif", "image/jpeg", "image/png", "image/gif", "image/webp", "image/avif", "image/tiff"],
  ...["image/x-adobe-dng", "video/quicktime", "video/mp4", "video/x-m4v"],
];
const originalType = (mime: string) => (SERVED_TYPES.includes(mime) ? mime : "application/octet-stream");

const editBody = z.strictObject({
  change_id: changeId,
  photos: z
    .array(
      z
        .strictObject({
          id: z.string(),
          set: photoEdits.refine((edits) => Object.keys(edits).length > 0, "바꿀 값이 없다"),
          /** 편집 화면을 열 때 본 `edit_json`. 없었으면 null이다. 지금 값이 이것과 다르면 409 `edit_conflict`다(PHOTO_EDIT.md 1-5). */
          if_edit_json: z.string().nullable().optional(),
        })
        .refine(
          ({ set, if_edit_json }) => (set.edit_json === undefined) === (if_edit_json === undefined),
          "편집을 바꿀 때는 if_edit_json을 함께 보내고, 아니면 보내지 않는다",
        ),
    )
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

const trashBody = z.strictObject({
  change_id: changeId,
  photo_ids: photoIds,
  confirmed_count: z.int().optional(),
});

/**
 * 비슷한 사진 묶음 여러 개에서 한 번에 지울 때 묶음 하나. 남길 사진이 null이면 사용자가 남길 사진까지 골라 묶음 전체를 지운다.
 * 빠뜨린 것과 구별되게 null을 적어야 하고, 적지 않으면 거절한다.
 */
const keptGroup = z.strictObject({
  group_id: z.string().min(1),
  keep_photo_id: z.string().min(1).nullable(),
  photo_ids: z.array(z.string()).min(1),
});

/**
 * 비슷한 사진 묶음에서 지울 때는 남길 사진을 함께 보낸다. 그 사진이 지울 목록에 있으면 앱의 버그다.
 * 묶음 하나면 `keep_photo_id`, 둘 이상이면 `kept_groups`로 묶음마다 보낸다. 둘을 같이 보내면 어느 쪽을 지킬지 몰라 거절한다.
 * `kept_groups`의 사진을 모두 모으면 `photo_ids`와 같아야 하고, 한 사진이 두 묶음에 들어 있으면 거절한다.
 */
const trashKeepingBody = trashBody
  .extend({ keep_photo_id: z.string().optional(), kept_groups: z.array(keptGroup).min(1).optional() })
  .refine(({ keep_photo_id, kept_groups }) => keep_photo_id === undefined || kept_groups === undefined, "남길 사진을 두 가지로 보냈다")
  .refine(({ photo_ids, keep_photo_id }) => keep_photo_id === undefined || !photo_ids.includes(keep_photo_id), "남길 사진이 지울 목록에 있다")
  .refine(
    ({ photo_ids, kept_groups }) => {
      if (kept_groups === undefined) return true;
      const grouped = kept_groups.flatMap(({ photo_ids }) => photo_ids);
      const keeps = kept_groups.flatMap(({ keep_photo_id }) => keep_photo_id ?? []);
      return (
        unique(grouped) &&
        grouped.length === photo_ids.length &&
        grouped.every((id) => photo_ids.includes(id)) &&
        unique(kept_groups.map(({ group_id }) => group_id)) &&
        keeps.every((id) => !photo_ids.includes(id))
      );
    },
    "묶음마다 보낸 사진이 지울 목록과 다르거나, 한 사진이 두 묶음에 있거나, 남길 사진이 지울 목록에 있다",
  );

/**
 * 폰이 잰 선명도(0013_photo_blur.sql). 0 이상이고 클수록 선명하다. 어디부터 흐린지는 앱이 정해서 서버는 크기를 묻지 않는다.
 * JSON에 무한대와 NaN은 없지만 `1e400`처럼 큰 수는 Infinity로 읽힌다. `z.number()`가 유한한 수만 받아서 막는다.
 */
const blurBody = z.strictObject({
  photos: z
    .array(z.strictObject({ id: z.string(), blur_score: z.number().nonnegative() }))
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
});

const purgeBody = z.strictObject({
  photos: z
    .array(z.strictObject({ id: z.string(), deleted_at: z.iso.datetime({ offset: true }) }))
    .min(1)
    .max(MAX_PHOTOS)
    .refine((photos) => unique(photos.map(({ id }) => id)), "같은 사진이 두 번 들어 있다"),
  confirmed_count: z.int().optional(),
});

/**
 * 같은 묶음 번호인데 출처가 다른 사진. 앱이 정한 번호가 겹쳐도 다른 사진이 묶음에 끼어들지 않게 한다.
 * 휴지통에 있는 사진도 본다. 되살리면 다시 묶여 보이기 때문이다. `?`는 묶음 번호, 출처, 사진 앱 id 순서다.
 */
const OTHER_SOURCE_IN_BUNDLE = "bundle_id = ? AND (source IS NOT ? OR source_asset_id IS NOT ?)";

type Bundle = { id: string | null; source: string; sourceAssetId: string | null };

/**
 * 묶음에 출처가 다른 사진이 있으면 기록하지 않는다. 기록하면 다른 사진과 한 장처럼 보여서, 한쪽을 찾지 못하게 된다.
 * 기록하지 않으면 앱은 올리기가 끝나지 않은 것으로 보고 폰의 사진을 지우지 않는다.
 */
async function assertBundleMatches(db: D1Database, bundle: Bundle): Promise<void> {
  if (bundle.id === null) return;
  const { results } = await db
    .prepare(`SELECT id FROM photos WHERE ${OTHER_SOURCE_IN_BUNDLE}`)
    .bind(bundle.id, bundle.source, bundle.sourceAssetId)
    .all<{ id: string }>();
  if (results.length > 0) throw new ApiError(409, "bundle_mismatch", { photo_ids: results.map(({ id }) => id) });
}

/**
 * 끈 뒤 30일이 지나 영상을 지운 사진이 있으면 거절한다. 건너뛰면 앱은 다시 켰다고 믿는데 영상이 없다.
 * 쓰기는 같은 트랜잭션에서 이 조건으로 막히고(`changes.ts`의 `ALL_OF`), 여기서는 무엇 때문에 막혔는지 알린다.
 */
async function assertVideosKept(db: D1Database, ids: string[]): Promise<void> {
  const { results } = await db
    .prepare(
      `SELECT id FROM photos WHERE id IN (SELECT value FROM json_each(?))
         AND live_video_off_at IS NOT NULL AND live_video_key IS NULL`,
    )
    .bind(JSON.stringify(ids))
    .all<{ id: string }>();
  if (results.length > 0) throw new ApiError(409, "live_video_erased", { photo_ids: results.map(({ id }) => id) });
}

type RestoreFolder = { id: string; folder_id: string; live_id: string | null };

/**
 * 사진마다 지금 폴더와, 그 폴더부터 위로 따라 올라가 처음 만나는 살아 있는 폴더. 없으면 `live_id`가 null이다.
 * 지운 폴더의 줄은 남아 있어서(migrations/0017) 위로 가는 길이 끊기지 않는다. `UNION`이라 줄이 잘못 돌고 돌아도 멈춘다.
 */
const RESTORE_FOLDER = `WITH RECURSIVE up (id, folder_id, at) AS (
    SELECT p.id, p.folder_id, p.folder_id FROM json_each(?1) m JOIN photos p ON p.id = m.value
    UNION SELECT up.id, up.folder_id, f.parent_id FROM up JOIN folders f ON f.id = up.at
    WHERE f.deleted_at IS NOT NULL AND f.parent_id IS NOT NULL
  )
  SELECT up.id, up.folder_id, max(f.id) AS live_id FROM up LEFT JOIN folders f ON f.id = up.at AND f.${LIVE_FOLDER}
  GROUP BY up.id, up.folder_id`;

export const photos = new Hono<AppEnv>()
  /** 모든 폴더의 사진. 휴지통 사진은 뺀다. */
  .get("/", async (c) => {
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), { where: "deleted_at IS NULL" });
    return c.json(mapPage(page, toPhoto));
  })
  /** 최근에 버린 사진부터 준다. */
  .get("/trash", async (c) => {
    const page = await readPhotoPage(c.env.DB, c.req.query("cursor"), {
      name: "trash",
      where: "deleted_at IS NOT NULL",
      after: "(deleted_at, rowid) < (SELECT deleted_at, rowid FROM photos WHERE rowid = ?1)",
      orderBy: "deleted_at DESC, rowid DESC",
    });
    return c.json(mapPage(page, toTrashedPhoto));
  })
  /**
   * 파일은 R2에서 직접 받게 넘긴다. 키는 DB에서 찾고 요청에서는 받지 않는다. 휴지통에 있는 사진도 넘긴다.
   * 파일이 있는지는 보지 않는다. 없으면 넘어간 R2가 404를 준다.
   */
  .get("/:id/:file{original|thumb_sm|thumb_lg|live_video}", async (c) => {
    const id = c.req.param("id");
    const file = c.req.param("file") as keyof typeof KEY_COLUMNS;
    // 영상을 끈 사진은 보통 사진으로 다룬다. 영상이 아직 R2에 있어도 주지 않는다.
    const photo = await c.env.DB.prepare(
      `SELECT iif(?2 = 'live_video' AND live_video_off_at IS NOT NULL, NULL, ${KEY_COLUMNS[file]}) AS key, mime
       FROM photos WHERE id = ?1`,
    )
      .bind(id, file)
      .first<{ key: string | null; mime: string }>();
    if (photo === null) throw new ApiError(404, "photo_not_found", { photo_ids: [id] });
    if (photo.key === null) throw new ApiError(404, "live_video_not_found", { photo_ids: [id] });
    // 저장해 두면 주소가 만료된 뒤에 다시 쓴다.
    c.header("cache-control", "no-store");
    return c.redirect(await signDownload(c.env, c.req.url, photo.key, fileType(file, photo.mime)));
  })
  /** 휴지통에 있는 사진도 준다. */
  .get("/:id", async (c) => {
    const [row] = await findPhotos(c.env.DB, [c.req.param("id")]);
    return c.json(toPhoto(row!));
  })
  /**
   * 업로드가 끝난 사진을 기록한다. 같은 내용이 이미 있으면 새로 만들지 않고 있던 사진을 준다.
   * 어느 쪽이든 R2의 원본이 폰의 원본과 같을 때만 성공이다. 라이브 포토는 영상도 같아야 한다.
   * 이미 있던 사진의 묶음 번호는 바꾸지 않는다. 묶음은 새로 기록할 때만 정한다.
   */
  .post("/", async (c) => {
    const { md5, live_video, ...body } = await parseBody(c.req.raw, newPhoto);
    await assertFoldersExist(c.env.DB, [body.folder_id]);

    const phone = { bytes: body.bytes, md5 };
    const findExisting = async () => {
      const row = await c.env.DB.prepare("SELECT * FROM photos WHERE sha256 = ?").bind(body.sha256).first<PhotoRow>();
      if (row !== null) {
        assertNotPurging(row);
        await assertStored(c.env.BUCKET, "original", row.r2_key, phone);
        if (live_video !== undefined) {
          // 영상을 끈 지 30일이 지나 지운 사진이다. 다시 올려도 기록하지 않으므로 앱이 재시도하지 않게 따로 알린다.
          if (row.live_video_key === null && row.live_video_off_at !== null) {
            throw new ApiError(409, "live_video_erased", { photo_ids: [row.id] });
          }
          // 영상 없이 기록된 사진이다. 성공으로 답하면 앱이 폰의 라이브 포토를 지워 영상을 잃는다.
          if (row.live_video_key === null) throw new ApiError(409, "live_video_not_recorded", { photo_ids: [row.id] });
          await assertStored(c.env.BUCKET, "live_video", row.live_video_key, live_video);
        }
      }
      return row;
    };
    const existing = await findExisting();
    if (existing !== null) return c.json(toPhoto(existing));
    const bundle = { id: body.bundle_id ?? null, source: body.source, sourceAssetId: body.source_asset_id };
    await assertBundleMatches(c.env.DB, bundle);

    const keys = {
      ...(await findStorageKeys(c.env.BUCKET, body.sha256, body.file_name)),
      ...(live_video === undefined ? {} : { live_video: liveVideoKey(live_video.sha256) }),
    };
    const missing = (
      await Promise.all(
        Object.entries(keys).map(async ([name, key]) => ((await c.env.BUCKET.head(key)) === null ? [name] : [])),
      )
    ).flat();
    if (missing.length > 0) throw new ApiError(409, "upload_incomplete", { missing });
    await assertStored(c.env.BUCKET, "original", keys.original, phone);
    if (live_video !== undefined) await assertStored(c.env.BUCKET, "live_video", keys.live_video!, live_video);

    const id = crypto.randomUUID();
    const now = nowUtc();
    const columns = toColumns({
      id,
      ...body,
      r2_key: keys.original,
      thumb_sm_key: keys.thumb_sm,
      thumb_lg_key: keys.thumb_lg,
      live_video_key: keys.live_video ?? null,
      bundle_id: bundle.id,
      imported_at: now,
      deleted_at: null,
    });
    const names = Object.keys(columns);
    const [insertion] = await c.env.DB.batch<PhotoRow>([
      // 같은 영상을 쓰는 사진을 휴지통 비우기가 맡았으면 기록하지 않는다. 그 실행은 맡을 때 이 사진을 보지 못해 영상을 지운다.
      // 맡은 실행이 기록하기 전에 끝까지 돌았으면 이 확인을 지나므로, 기록한 뒤에 영상을 한 번 더 본다.
      // 묶음 확인도 여기서 한 번 더 한다. 위에서 확인한 뒤 출처가 다른 사진이 같은 번호로 먼저 기록될 수 있다.
      // 폴더도 한 번 더 본다. 위에서 확인한 뒤 폴더가 지워지면 아무 데도 보이지 않는 사진이 된다.
      c.env.DB.prepare(
        `INSERT INTO photos (${names.join(", ")}) SELECT ${names.map(() => "?").join(", ")}
         WHERE NOT EXISTS (SELECT 1 FROM photos WHERE live_video_key = ? AND purge_run_id IS NOT NULL)
           AND NOT EXISTS (SELECT 1 FROM photos WHERE ${OTHER_SOURCE_IN_BUNDLE})
           AND ? IN (${LIVE_FOLDER_IDS})
         ON CONFLICT (sha256) DO NOTHING RETURNING *`,
      ).bind(...Object.values(columns), columns.live_video_key, bundle.id, bundle.source, bundle.sourceAssetId, body.folder_id),
      c.env.DB.prepare(
        "UPDATE folders SET updated_at = max(updated_at, ?1) WHERE id = (SELECT folder_id FROM photos WHERE id = ?2)",
      ).bind(now, id),
    ]);
    const inserted = insertion!.results[0];
    if (inserted !== undefined) {
      // 영상을 확인한 뒤 기록하기 전에, 같은 영상을 쓰는 사진의 비우기가 끝까지 돌았으면 영상이 없다.
      // 기록한 뒤에는 이 사진이 같은 영상을 쓰므로 새로 시작하는 비우기가 영상을 지우지 않는다. 그래서 지금 한 번 더 보면 된다.
      // 줄은 남긴다. 앱이 POST /uploads로 같은 키에 영상을 다시 올리고 다시 보내면 위의 이미 기록된 사진 경로가 확인한다.
      if (keys.live_video !== undefined && (await c.env.BUCKET.head(keys.live_video)) === null) {
        throw new ApiError(409, "upload_incomplete", { missing: ["live_video"] });
      }
      return c.json(toPhoto(inserted), 201);
    }
    // 같은 파일의 기록 요청이 동시에 와서 다른 쪽이 먼저 들어갔거나, 묶음에 출처가 다른 사진이 먼저 들어갔거나,
    // 폴더가 지워졌거나, 같은 영상을 쓰는 사진을 지우는 중이다.
    const raced = await findExisting();
    if (raced !== null) return c.json(toPhoto(raced));
    await assertBundleMatches(c.env.DB, bundle);
    await assertFoldersExist(c.env.DB, [body.folder_id]);
    throw new ApiError(409, "live_video_purging");
  })
  /**
   * 사진의 값을 바꾼다. 편집(`edit_json`)은 정규화해서 저장하고, 같은 정규화를 거친 `if_edit_json`이 지금 값과 같을 때만 쓴다.
   * 그 조건은 `if_edit_json`이 있는 사진에만 건다. 장소 채우기처럼 편집을 바꾸지 않는 요청은 걸리지 않는다.
   */
  .patch("/", async (c) => {
    const parsed = await parseBody(c.req.raw, editBody);
    const edits = new Map<string, Edit>();
    // 정규화한 글자로 바꿔 둔다. 같은 편집을 다른 글자로 다시 보내도 같은 요청(`fingerprint`)이다.
    const body = {
      ...parsed,
      photos: parsed.photos.map(({ id, set, if_edit_json }) => {
        if (set.edit_json === undefined) return { id, set };
        const edit = set.edit_json === null ? { json: null, photoOnly: false, trim: undefined } : normalizeEdit(set.edit_json, id);
        edits.set(id, edit);
        const seen = if_edit_json === null || if_edit_json === undefined ? null : normalizeEdit(if_edit_json, id).json;
        return { id, set: { ...set, edit_json: edit.json }, if_edit_json: seen };
      }),
    };
    const checks: EditCheck[] = body.photos.flatMap(({ id, if_edit_json }) =>
      if_edit_json === undefined ? [] : [{ id, if_edit_json, trim_end_ms: edits.get(id)!.trim?.end_ms ?? null }],
    );
    const targets = body.photos.map(({ id, set }) => ({ id, after: toColumns(set) }));
    const result = await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: targets.map(({ id }) => id) }, async (request) => {
      await assertFoldersExist(
        c.env.DB,
        body.photos.flatMap(({ set }) => set.folder_id ?? []),
      );
      if (checks.length === 0) return changePhotos(c.env.DB, "edit", targets, body.confirmed_count, request);
      // 종류는 바뀌지 않는 값이라 쓰기 전에 읽어도 된다.
      for (const photo of await findPhotos(c.env.DB, [...edits.keys()], "id, kind")) {
        assertEditFits(edits.get(photo.id)!, { id: photo.id, kind: photo.kind ?? null });
      }
      const guard = { data: JSON.stringify(checks), sql: editsMatch };
      const changed = await changePhotos(c.env.DB, "edit", targets, body.confirmed_count, request, undefined, guard);
      // 편집은 같은 값이어도 늘 기록한다. 바뀐 사진이 없으면 조건에 막힌 것이다.
      if (changed.changed_count === 0) await explainEditBlocked(c.env.DB, checks);
      return changed;
    });
    return c.json(result);
  })
  .post("/trash", async (c) => {
    const body = await parseBody(c.req.raw, trashKeepingBody);
    const deleted_at = nowUtc();
    const targets = body.photo_ids.map((id) => ({ id, after: { deleted_at } }));
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, (request) =>
        changePhotos(
          c.env.DB, "trash", targets, body.confirmed_count, request,
          body.kept_groups?.map(({ group_id, keep_photo_id, photo_ids }) => ({ group: group_id, keep: keep_photo_id, ids: photo_ids }))
            ?? body.keep_photo_id,
        ),
      ),
    );
  })
  /**
   * 사진의 폴더가 지워졌으면 살아 있는 가장 가까운 위 폴더로, 없으면 받은 편지함으로 꺼낸다(docs/PLAN.md "폴더 지우기").
   * 서버가 정해서 옛 앱과 웹도 같다. 옮긴 폴더는 기록에 남아 되돌리면 원래 폴더로 간다.
   */
  .post("/restore", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, async (request) => {
        const { results } = await c.env.DB.prepare(RESTORE_FOLDER).bind(JSON.stringify(body.photo_ids)).all<RestoreFolder>();
        const places = new Map(results.map((row) => [row.id, row]));
        const targets = body.photo_ids.map((id) => {
          const after: Record<string, string | null> = { deleted_at: null };
          const place = places.get(id);
          const into = place?.live_id ?? INBOX_FOLDER_ID;
          // 폴더가 살아 있으면 지금처럼 폴더를 기록하지 않는다. 기록하면 그 뒤에 옮긴 사진의 복구를 되돌리지 못한다.
          if (place !== undefined && into !== place.folder_id) after.folder_id = into;
          return { id, after };
        });
        return changePhotos(c.env.DB, "restore", targets, body.confirmed_count, request);
      }),
    );
  })
  /**
   * 라이브 포토의 영상을 끈다. 영상은 바로 지우지 않고, 30일이 넘으면 휴지통 비우기가 영상 파일만 지운다.
   * 그 전에는 다시 켜거나 `change_id`로 되돌릴 수 있다. 라이브 포토가 아니거나 이미 끈 사진은 건너뛴다.
   */
  .post("/live-off", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const live_video_off_at = nowUtc();
    const targets = body.photo_ids.map((id) => ({ id, after: { live_video_off_at } }));
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, (request) =>
        changePhotos(c.env.DB, "live_off", targets, body.confirmed_count, request),
      ),
    );
  })
  /** 끈 영상을 다시 켠다. 켜져 있는 사진은 건너뛴다. 영상을 이미 지운 사진이 섞이면 아무것도 바꾸지 않는다. */
  .post("/live-on", async (c) => {
    const body = await parseBody(c.req.raw, trashBody);
    const targets = body.photo_ids.map((id) => ({ id, after: { live_video_off_at: null } }));
    return c.json(
      await changeOnce(c.env.DB, c.req, body, { table: "photos", photoIds: body.photo_ids }, async (request) => {
        const result = await changePhotos(c.env.DB, "live_on", targets, body.confirmed_count, request);
        // 막혔으면 아무것도 바뀌지 않았다. 바뀐 것이 없을 때만 다시 읽는다.
        if (result.changed_count === 0) await assertVideosKept(c.env.DB, body.photo_ids);
        return result;
      }),
    );
  })
  /**
   * 폰이 잰 선명도를 쓴다. 이미 있으면 덮어쓴다. 재는 방법이 바뀌면 앱이 다시 재서 보내기 때문이다.
   * 사진 정보가 아니라 사진에서 계산한 값이라 `photo_changes`에 남기지 않는다. 남기면 되돌리기와 변경 목록이 분석 기록으로 덮인다.
   * 같은 이유로 `revision`도 바꾸지 않는다(page.ts). 분석이 도는 내내 바꾸면 목록을 받던 앱이 처음부터 다시 받게 된다.
   * 휴지통에 있는 사진에도 쓴다. 되살리면 다시 재지 않고 정리 화면에 나온다.
   * 없는 사진이 섞이면 아무것도 쓰지 않고 404다. 확인과 쓰기가 한 트랜잭션이라 그사이에 휴지통 비우기가 지운 사진도 걸린다.
   * 장 수를 확인받지 않는다. 사용자가 고른 값이 아니고 화면에서 보이는 사진도 바뀌지 않는다.
   * 같은 값이면 쓰지 않는다. 답을 못 받아 다시 보내도 D1 하루 쓰기 한도(쓴 행)를 쓰지 않는다. 답에는 보낸 사진을 모두 지금 값으로 준다.
   */
  .post("/blur", async (c) => {
    const { photos } = await parseBody(c.req.raw, blurBody);
    const scores = JSON.stringify(photos);
    const missing = "SELECT s.value ->> 'id' AS id FROM json_each(?1) s WHERE s.value ->> 'id' NOT IN (SELECT id FROM photos)";
    const [found, , saved] = await c.env.DB.batch<{ id: string; blur_score: number }>([
      c.env.DB.prepare(missing).bind(scores),
      c.env.DB.prepare(
        `UPDATE photos SET blur_score = s.value ->> 'blur_score' FROM json_each(?1) s
         WHERE photos.id = s.value ->> 'id' AND photos.blur_score IS NOT s.value ->> 'blur_score' AND NOT EXISTS (${missing})`,
      ).bind(scores),
      c.env.DB.prepare("SELECT id, blur_score FROM photos WHERE id IN (SELECT s.value ->> 'id' FROM json_each(?1) s)").bind(scores),
    ]);
    if (found!.results.length > 0) throw new ApiError(404, "photo_not_found", { photo_ids: found!.results.map(({ id }) => id) });
    return c.json({ photos: saved!.results });
  })
  /**
   * 되돌릴 수 없다. 다른 작업과 달리 한 장이어도 장 수를 확인받는다.
   * 처음 보낸 요청은 남기고 알리기만 한다. 24시간 뒤(`purge_after`) 같은 사진으로 다시 보낸 요청이 지운다.
   */
  .post("/purge", async (c) => {
    const { photos, confirmed_count } = await parseBody(c.req.raw, purgeBody);
    return c.json(await emptyTrash(c.env, photos, confirmed_count, { sender: apnsSenderFor(c.env) }));
  });
