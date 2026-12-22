import { z } from "zod";
import { ApiError } from "./errors.ts";
import { readPage, type List } from "./page.ts";
import { utcTime } from "./validate.ts";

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
     * RAW와 JPEG를 함께 찍은 사진의 RAW. 원본은 JPEG이고 RAW는 함께 보관한다.
     * 키는 `sha256`과 `file_name`의 확장자로 정하고, `md5`는 확인에만 쓴다. `bytes`는 `raw_bytes`로 남긴다.
     */
    raw: fileIdentity.extend({ bytes: z.int().positive(), md5 }).optional(),
  })
  .refine(({ lat, lng }) => (lat === null) === (lng === null), "lat과 lng는 함께 있거나 함께 없어야 한다")
  .refine(
    ({ kind, live_video }) => (kind === "live") === (live_video !== undefined),
    "라이브 포토는 영상과 함께, 라이브 포토가 아니면 영상 없이 기록한다",
  );

export type PhotoRow = {
  id: string;
  sha256: string;
  r2_key: string;
  live_video_key: string | null;
  raw_key: string | null;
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
 * 목록과 변경 응답에 넣는 컬럼. `exif_json`만 없다. 한 장에 몇 KB라 사진 정보의 대부분을 차지하는데 사진 정보 화면에서만 쓴다.
 * 컬럼을 더하면 여기에도 넣는다. 빠뜨리면 목록을 목데이터와 비교하는 테스트가 실패한다.
 */
export const LIST_COLUMNS = [
  ...["id", "folder_id", "sha256", "r2_key", "thumb_sm_key", "thumb_lg_key", "mime", "bytes", "width", "height"],
  ...["duration_ms", "kind", "favorite", "film_stock", "roll_no", "taken_at_original", "taken_at_override", "tz_offset"],
  ...["lat", "lng", "location_override", "place_name", "place_detail", "source", "source_asset_id", "file_name", "imported_at"],
  ...["live_video_key", "raw_key", "raw_bytes", "deleted_at", "purge_requested_at", "purge_run_id", "purge_error"],
].join(", ");

/** 사진 목록 한 장. 목록마다 조건만 다르다. */
export const readPhotoPage = (db: D1Database, cursor: string | undefined, list: Omit<List, "from" | "columns">) =>
  readPage<PhotoRow>(db, cursor, { from: "photos", columns: LIST_COLUMNS, ...list });

/** D1에는 true/false와 객체가 없다. 휴지통 비우기의 표시는 빼고, 나머지 컬럼은 저장한 값이 곧 응답이다. */
export function toPhoto(row: PhotoRow) {
  const { purge_requested_at, purge_run_id, purge_attempted_at, purge_erasing_at, purge_error, ...photo } = row;
  return {
    ...photo,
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

/** 휴지통 화면에 필요한 상태까지 더한다. */
export function toTrashedPhoto(row: PhotoRow) {
  return {
    ...toPhoto(row),
    purge_requested_at: row.purge_requested_at,
    purge_error: row.purge_error,
    purging: row.purge_run_id !== null,
  };
}

/** 지우는 중인 사진은 원본이 이미 없을 수 있다. 있는 사진으로 답하면 앱이 폰의 원본을 지울 수 있다. */
export function assertNotPurging(row: PhotoRow): void {
  if (row.purge_run_id !== null) throw new ApiError(409, "photo_purging", { photo_ids: [row.id] });
}

/**
 * 같은 영상이나 RAW를 쓰는 사진을 휴지통 비우기가 맡았으면, 그 실행이 파일을 지울 수 있다.
 * 그 사이에 다시 올리면 새 파일이 버킷 잠금(30일)에 걸려 그 실행이 끝나지 못하고, 이 사진도 그동안 기록되지 못한다.
 * RAW는 아직 비우기가 지우지 않지만, 지우게 되어도 올리기와 기록 쪽을 다시 고치지 않게 영상과 같이 막는다.
 */
export async function assertSharedFilesNotPurging(db: D1Database, keys: { live_video?: string; raw?: string }): Promise<void> {
  if (keys.live_video === undefined && keys.raw === undefined) return;
  const purging = await db
    .prepare(
      `SELECT EXISTS (SELECT 1 FROM photos WHERE live_video_key = ?1 AND purge_run_id IS NOT NULL) AS live_video,
              EXISTS (SELECT 1 FROM photos WHERE raw_key = ?2 AND purge_run_id IS NOT NULL) AS raw`,
    )
    .bind(keys.live_video ?? null, keys.raw ?? null)
    .first<{ live_video: 0 | 1; raw: 0 | 1 }>();
  if (purging?.live_video === 1) throw new ApiError(409, "live_video_purging");
  if (purging?.raw === 1) throw new ApiError(409, "raw_purging");
}

export async function assertFoldersExist(db: D1Database, folderIds: string[]): Promise<void> {
  const { results } = await db
    .prepare("SELECT value AS id FROM json_each(?) WHERE value NOT IN (SELECT id FROM folders)")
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
