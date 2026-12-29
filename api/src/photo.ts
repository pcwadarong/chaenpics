import { z } from "zod";
import { ApiError } from "./errors.ts";
import { EXIF_DATES_COLUMN, takenAtFromExif } from "./exifTakenAt.ts";
import { readPage, type List } from "./page.ts";
import { toUtcSeconds, utcTime } from "./validate.ts";

const coordinate = z.strictObject({
  lat: z.number().min(-90).max(90),
  lng: z.number().min(-180).max(180),
});

/** 파일에서 온 값은 여기에 없다. 날짜와 위치는 `*_override`에만 쓰고 원래 값을 남긴다(AGENTS.md 0-4). */
export const photoEdits = z.strictObject({
  folder_id: z.string().min(1).optional(),
  favorite: z.boolean().optional(),
  film_stock: z.string().min(1).nullable().optional(),
  roll_no: z.string().min(1).nullable().optional(),
  taken_at_override: utcTime.nullable().optional(),
  location_override: coordinate.nullable().optional(),
  place_name: z.string().min(1).nullable().optional(),
  place_detail: z.string().min(1).nullable().optional(),
  /** 편집(docs/PHOTO_EDIT.md 1-2). JSON 글자로 받아 `edit.ts`가 검사하고 정규화한다. null이면 원래대로다. */
  edit_json: z.string().nullable().optional(),
});

/** 사진 한 행이 D1의 한 행 제한(2,000,000바이트)에 걸리지 않게 한다. */
const MAX_EXIF_BYTES = 500_000;

export const contentHash = z.string().regex(/^[0-9a-f]{64}$/);

/** 저장 키를 정하는 두 값. */
export const fileIdentity = z.strictObject({
  sha256: contentHash,
  file_name: z.string().min(1),
});

/** 폰의 파일과 R2의 파일이 같은지 확인하는 값. 저장하지 않는다. */
const md5 = z.string().regex(/^[0-9a-f]{32}$/);

/** 앱이 업로드를 마친 뒤 보내는 값. 저장 키, 가져온 시각, 휴지통 여부는 서버가 정한다. */
export const newPhoto = fileIdentity
  .extend({
    folder_id: z.string().min(1),
    mime: z.string().min(1),
    bytes: z.int().positive(),
    /** 저장하지 않는다. R2에 있는 원본이 폰의 원본과 같은지 확인할 때만 쓴다. */
    md5,
    width: z.int().positive(),
    height: z.int().positive(),
    duration_ms: z.int().nonnegative().nullable(),
    kind: z.enum(["photo", "video", "live", "screenshot", "screen_recording", "film_scan"]),
    favorite: z.boolean(),
    film_stock: z.string().min(1).nullable(),
    roll_no: z.string().min(1).nullable(),
    taken_at_original: utcTime,
    taken_at_override: utcTime.nullable(),
    tz_offset: z.int().min(-12 * 60).max(14 * 60),
    lat: z.number().min(-90).max(90).nullable(),
    lng: z.number().min(-180).max(180).nullable(),
    location_override: coordinate.nullable(),
    place_name: z.string().min(1).nullable(),
    source: z.enum(["photo_library", "film_scan"]),
    source_asset_id: z.string().min(1).nullable(),
    exif_json: z
      .string()
      .refine((text) => new TextEncoder().encode(text).length <= MAX_EXIF_BYTES, `${MAX_EXIF_BYTES}바이트를 넘는다`)
      .nullable(),
    /** 라이브 포토의 영상. 키는 `sha256`으로 정하고, `bytes`와 `md5`는 원본처럼 확인에만 쓴다. */
    live_video: z.strictObject({ sha256: contentHash, bytes: z.int().positive(), md5 }).optional(),
    /**
     * 함께 찍은 파일의 묶음 번호(RAW와 JPEG). 없거나 null이면 혼자인 사진이다. 기록한 뒤에는 바꾸지 않는다.
     * 같은 번호의 사진은 출처가 같아야 한다(`routes/photos.ts`). 출처를 가르려면 사진 앱 id가 있어야 한다.
     */
    bundle_id: z.string().min(1).max(200).nullable().optional(),
    /**
     * 아래 셋은 생략할 수 있다. 필수로 두면 서버를 먼저 배포했을 때 지금 폰에 깔린 앱이 올리는 사진이 모두 400이다.
     * 같은 해시의 사진이 이미 있으면 그 사진의 값을 바꾸지 않는다. 묶음 번호처럼 새로 기록할 때만 정한다.
     */
    place_detail: z.string().min(1).nullable().optional(),
    /** "새 사진으로 저장"의 바탕 사진. 정보 화면에만 쓴다. 바탕 사진은 나중에 지워질 수 있어서 있는지 보지 않는다. */
    edited_from_id: z.string().min(1).max(200).nullable().optional(),
    /**
     * "새 사진으로 저장" 한 번에 앱이 만든 UUID. 응답의 값이 앱이 보낸 값과 같을 때만 이 저장으로 만든 사진이다(PHOTO_EDIT.md 5절).
     * 앱이 글자 그대로 견주므로 대소문자를 바꾸지 않는다.
     */
    edit_save_id: z.uuid().nullable().optional(),
  })
  .refine(({ lat, lng }) => (lat === null) === (lng === null), "lat과 lng는 함께 있거나 함께 없어야 한다")
  .refine(
    ({ kind, live_video }) => (kind === "live") === (live_video !== undefined),
    "라이브 포토는 영상과 함께, 라이브 포토가 아니면 영상 없이 기록한다",
  )
  .refine(
    ({ bundle_id, source_asset_id }) => bundle_id == null || source_asset_id !== null,
    "묶음 번호가 있으면 사진 앱 id도 있어야 한다. 없으면 번호가 겹친 다른 사진과 묶일 수 있다",
  );

export type PhotoRow = {
  id: string;
  sha256: string;
  r2_key: string;
  live_video_key: string | null;
  live_video_off_at: string | null;
  favorite: 0 | 1;
  location_override: string | null;
  deleted_at: string | null;
  purge_requested_at: string | null;
  purge_run_id: string | null;
  purge_attempted_at: string | null;
  purge_erasing_at: string | null;
  purge_error: string | null;
  [column: string]: string | number | null;
};

/**
 * 휴지통의 사진 `p`가 폴더 묶음(`trashChangeId`, migrations/0017의 `trash_change_id`)의 폴더 칸에 드는지.
 * 사진의 폴더가 그 묶음이고, 그 묶음의 변경이 이 사진을 휴지통에 넣었다. 묶음보다 먼저 버린 사진은 기록이 없어 낱장으로 남는다.
 * 시각이 같은지로 가리지 않는다. 같은 초에 따로 버린 사진이 섞인다. `photo_changes`의 기본 키라 사진마다 한 번 찾는다.
 */
export const IN_TRASHED_FOLDER = (trashChangeId: string, p = "p") => `${p}.deleted_at IS NOT NULL
  AND ${p}.folder_id IN (SELECT id FROM folders WHERE trash_change_id = ${trashChangeId})
  AND EXISTS (SELECT 1 FROM photo_changes x WHERE x.change_id = ${trashChangeId} AND x.photo_id = ${p}.id AND x.undone_at IS NULL)`;

/**
 * 휴지통 사진이 든 폴더 칸의 맨 위 폴더 id(`GET /folders/trash`의 `id`). 폴더 칸에 들지 않거나 휴지통 밖이면 null이다.
 * 앱과 웹이 휴지통을 폴더 칸과 낱장으로 나눌 때 같은 답을 쓰게 서버가 정한다. 옛 앱은 모르는 칸이라 무시한다.
 * 맨 위 폴더는 묶음의 기록(`folder_trash`)의 `after_json`에 있어서 사진마다 폴더, 기록, 사진의 기록을 한 번씩 찾는다.
 * 휴지통 밖의 사진은 찾지 않는다.
 */
const TRASH_FOLDER_ID = `CASE WHEN photos.deleted_at IS NOT NULL THEN (
    SELECT c.after_json ->> '$.folder_id' FROM folders f JOIN person_changes c ON c.change_id = f.trash_change_id
    WHERE f.id = photos.folder_id AND EXISTS (
      SELECT 1 FROM photo_changes x WHERE x.change_id = f.trash_change_id AND x.photo_id = photos.id AND x.undone_at IS NULL)) END
  AS trash_folder_id`;

/**
 * 목록과 변경 응답에 넣는 컬럼. `exif_json`이 없다. 한 장에 몇 KB라 사진 정보의 대부분을 차지하는데 사진 정보 화면에서만 쓴다.
 * 대신 찍은 때를 EXIF에서 정했는지 가릴 칸만 꺼내고(`EXIF_DATES_COLUMN`), `toPhoto`가 `taken_at_from_exif`로 바꾼다.
 * `edit_save_id`도 없다. 다시 보낸 `POST /photos`를 가리는 값이라 그 응답(모든 컬럼)에만 있으면 된다.
 * 컬럼을 더하면 여기에도 넣는다. 빠뜨리면 목록을 목데이터와 비교하는 테스트가 실패한다.
 * `photos`를 별칭 없이 읽는 문장에만 쓴다(`trash_folder_id`가 `photos.`로 가리킨다).
 */
export const LIST_COLUMNS = [
  ...["id", "folder_id", "sha256", "r2_key", "thumb_sm_key", "thumb_lg_key", "mime", "bytes", "width", "height"],
  ...["duration_ms", "kind", "favorite", "film_stock", "roll_no", "taken_at_original", "taken_at_override", "tz_offset"],
  ...["lat", "lng", "location_override", "place_name", "place_detail", "source", "source_asset_id", "file_name", "imported_at"],
  ...["live_video_key", "live_video_off_at", "bundle_id", "deleted_at", "purge_requested_at", "purge_run_id", "purge_error"],
  ...["blur_score", "edit_json", "edited_from_id", TRASH_FOLDER_ID, EXIF_DATES_COLUMN],
].join(", ");

/** 사진 목록 한 장. 목록마다 조건만 다르다. */
export const readPhotoPage = (db: D1Database, cursor: string | undefined, list: Omit<List, "from" | "columns">) =>
  readPage<PhotoRow>(db, cursor, { from: "photos", columns: LIST_COLUMNS, ...list });

/**
 * D1에는 true/false와 객체가 없다. 휴지통 비우기의 표시는 빼고, 나머지 컬럼은 저장한 값이 곧 응답이다.
 * 라이브 포토의 영상을 끈 사진은 보통 사진으로 준다. 영상이 아직 있어 다시 켤 수 있을 때만 `live_video_off_at`이 있다.
 */
export function toPhoto(row: PhotoRow) {
  const { purge_requested_at, purge_run_id, purge_attempted_at, purge_erasing_at, purge_error, exif_dates, ...photo } = row;
  const off = row.live_video_off_at !== null;
  const fromExif = takenAtFromExif(row);
  return {
    ...photo,
    ...(fromExif === undefined ? {} : { taken_at_from_exif: fromExif }),
    ...(off ? { kind: "photo", live_video_key: null } : {}),
    live_video_off_at: off && row.live_video_key !== null ? row.live_video_off_at : null,
    favorite: row.favorite === 1,
    location_override: row.location_override === null ? null : JSON.parse(row.location_override),
  };
}

/** `toPhoto`의 반대. */
export function toColumns(values: Record<string, unknown>): Record<string, string | number | null> {
  return Object.fromEntries(
    Object.entries(values).map(([column, value]) => {
      if (typeof value === "boolean") return [column, value ? 1 : 0];
      if (typeof value === "object" && value !== null) return [column, JSON.stringify(value)];
      return [column, value as string | number | null];
    }),
  );
}

/**
 * "비우기"를 확인한 뒤 실제로 지우기까지 기다리는 시간. 정확히 이 시간이면 아직 지우지 않는다.
 * 세션 토큰을 훔친 사람이 휴지통에 넣고 바로 비워도, 소유자가 알림을 보고 되살릴 시간이 남는다(docs/PLAN.md "휴지통과 영구 삭제").
 * 지우는 코드(jobs/purgeTrash.ts)는 정해진 두 작업만 내보내야 해서(test/safety.test.ts) 값은 여기에 둔다.
 */
export const PURGE_WAIT_SECONDS = 24 * 60 * 60;

/** 이 시각이 지난 뒤의 비우기 요청이 실제로 지운다. 앱은 기다리는 시간을 따로 알지 않고 이 값만 본다. */
export function purgeAfter(requestedAt: string | null): string | null {
  const requested = requestedAt === null ? Number.NaN : Date.parse(requestedAt);
  return Number.isNaN(requested) ? null : toUtcSeconds(requested + PURGE_WAIT_SECONDS * 1000);
}

/** 휴지통 화면에 필요한 상태까지 더한다. */
export function toTrashedPhoto(row: PhotoRow) {
  return {
    ...toPhoto(row),
    purge_requested_at: row.purge_requested_at,
    purge_after: purgeAfter(row.purge_requested_at),
    purge_error: row.purge_error,
    purging: row.purge_run_id !== null,
  };
}

/** 지우는 중인 사진은 원본이 이미 없을 수 있다. 있는 사진으로 답하면 앱이 폰의 원본을 지울 수 있다. */
export function assertNotPurging(row: PhotoRow): void {
  if (row.purge_run_id !== null) throw new ApiError(409, "photo_purging", { photo_ids: [row.id] });
}

/**
 * 지운 폴더는 줄이 남아도 없는 것으로 본다(migrations/0017). 줄은 휴지통 사진과 하위 폴더가 가리켜서 남는다.
 * 목록, 옮기기, 새 사진, 새 하위 폴더, 되돌리기 모두 이 조건이다. 쓰는 문장에도 걸어야 확인한 뒤에 지워져도 막힌다.
 */
export const LIVE_FOLDER = "deleted_at IS NULL";
export const LIVE_FOLDER_IDS = `SELECT id FROM folders WHERE ${LIVE_FOLDER}`;

export async function assertFoldersExist(db: D1Database, folderIds: string[]): Promise<void> {
  const { results } = await db
    .prepare(`SELECT value AS id FROM json_each(?) WHERE value NOT IN (${LIVE_FOLDER_IDS})`)
    .bind(JSON.stringify([...new Set(folderIds)]))
    .all<{ id: string }>();
  if (results.length > 0) throw new ApiError(404, "folder_not_found", { folder_ids: results.map(({ id }) => id) });
}

/** 요청한 순서대로 준다. 없는 사진은 뺀다. 휴지통에 있는 사진도 준다. `columns`에는 `id`가 있어야 한다. */
export async function findRemainingPhotos(db: D1Database, ids: string[], columns = "*"): Promise<PhotoRow[]> {
  const { results } = await db
    .prepare(`SELECT ${columns} FROM photos WHERE id IN (SELECT value FROM json_each(?))`)
    .bind(JSON.stringify(ids))
    .all<PhotoRow>();
  const byId = new Map(results.map((row) => [row.id, row]));
  return ids.flatMap((id) => byId.get(id) ?? []);
}

/** `findRemainingPhotos`와 같지만, 하나라도 없으면 무엇이 없는지 알린다. */
export async function findPhotos(db: D1Database, ids: string[], columns = "*"): Promise<PhotoRow[]> {
  const rows = await findRemainingPhotos(db, ids, columns);
  if (rows.length === ids.length) return rows;
  const found = new Set(rows.map(({ id }) => id));
  throw new ApiError(404, "photo_not_found", { photo_ids: ids.filter((id) => !found.has(id)) });
}
