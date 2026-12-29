/**
 * `taken_at_original`이 EXIF(영상은 QuickTime)의 촬영 시각에서 왔는지. 앱이 날짜를 짐작한 사진과 확실한 사진을 가를 때 쓴다.
 * 어디서 정했는지는 올리기 스크립트의 보고에만 있어서(scripts/bulk-upload/src/takenAt.ts), 남은 EXIF 원문과 견줘 되짚는다.
 * `taken_at_original`만 말한다. 소유자가 고친 날짜(`taken_at_override`)가 맞는지는 모른다.
 *
 * 스크립트는 시각 글자에 시차가 붙어 있으면 그대로 읽고, 없으면 파일의 시간대나 PC의 시간대로 읽어 그 시차를 `tz_offset`에 넣었다.
 * 그래서 시차가 없는 글자는 `tz_offset`을 빼서 견주면 스크립트가 쓴 시간대와 상관없이 맞는다.
 * EXIF에 시각이 있어도 `taken_at_original`과 다르면(미래 날짜라 건너뛰었거나 다른 값을 썼으면) 거짓이다.
 * 스크립트가 믿지 않았을 수 있는 시각(올린 때보다 뒤, 1900년 전)은 같아도 거짓이다. 시계가 틀린 카메라는 파일 수정 시각도
 * 같은 값으로 남겨, 스크립트가 EXIF를 버리고 수정 시각을 써도 EXIF와 같아진다.
 *
 * 틀린 참보다 잃는 참이 낫다. 시차 없는 영상의 CreateDate는 스크립트가 UTC로 읽었는지 현지 시각으로 읽었는지, 애플 영상인지
 * 다른 카메라인지(`quicktime_camera`, 몇 시간 틀릴 수 있음)를 파일 이름과 파일의 시간대까지 봐야 가를 수 있고, 시간대는 EXIF 원문에
 * 남지 않는다. 그래서 시차가 붙은 CreateDate만 본다.
 */

/**
 * 목록에 EXIF 원문(한 장에 몇 KB)을 싣지 않고 견줄 칸만 꺼낸다. 같은 행에서 꺼내서 D1이 읽는 행 수는 그대로다.
 * 깨진 JSON에 `json_extract`를 부르면 문장 전체가 실패해서 `json_valid`로 먼저 거른다. CASE는 고른 갈래만 계산한다.
 */
export const EXIF_DATES_COLUMN = `CASE WHEN json_valid(exif_json) THEN json_object(
    'original', json_extract(exif_json, '$.DateTimeOriginal'),
    'creation', json_extract(exif_json, '$.CreationDate'),
    'create', json_extract(exif_json, '$.CreateDate')) END AS exif_dates`;

type ExifDates = { original?: unknown; creation?: unknown; create?: unknown };

/** 서버가 받는 시차의 범위(분). 스크립트도 이 밖의 시차는 버린다. */
const MIN_OFFSET = -12 * 60;
const MAX_OFFSET = 14 * 60;
const validOffset = (minutes: number) => Number.isInteger(minutes) && minutes >= MIN_OFFSET && minutes <= MAX_OFFSET;

/** 시계를 맞추지 않은 기기가 적는 시작점. 스크립트는 이 순간의 시각을 빈 값으로 본다. */
const EPOCHS = new Set([Date.UTC(1970, 0, 1), Date.UTC(1904, 0, 1)]);
const EARLIEST = Date.UTC(1900, 0, 1);

type Wall = { ms: number; offsetMinutes: number | null };

/** `2024:10:02 14:30:00`, `2024:10:02 14:30:00.123+09:00`. 스크립트의 `parseTagDate`와 같은 모양만 받는다. */
function parseWall(value: unknown): Wall | null {
  if (typeof value !== "string") return null;
  const match = /^(\d{4})[:-](\d{2})[:-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$/.exec(value.trim());
  if (match === null) return null;
  const [year, month, day, hour, minute, second] = match.slice(1, 7).map(Number) as [number, number, number, number, number, number];
  const ms = Date.UTC(year, month - 1, day, hour, minute, second);
  const check = new Date(ms);
  // `2024:02:30`처럼 없는 날은 Date가 다음 달로 넘긴다. 넘겼으면 버린다.
  if (check.getUTCMonth() !== month - 1 || check.getUTCDate() !== day || hour > 23 || minute > 59 || second > 59) return null;
  const zone = match[7];
  if (zone === undefined) return { ms, offsetMinutes: null };
  if (zone === "Z") return { ms, offsetMinutes: 0 };
  const offset = /^([+-])(\d{2}):?(\d{2})$/.exec(zone);
  if (offset === null) return null;
  const minutes = (Number(offset[2]) * 60 + Number(offset[3])) * (offset[1] === "-" ? -1 : 1);
  return validOffset(minutes) ? { ms, offsetMinutes: minutes } : null;
}

/**
 * 그 시각 글자를 찍은 곳의 시각으로 읽었을 때 `taken`과 같은지. 시작점은 시각으로 보지 않는다.
 * 시작점인지는 스크립트(`parseTagDate`)처럼 시차 없는 글자를 UTC로 읽어 본다. `tz_offset`으로 읽으면 스크립트가 버린 글자를 받는다.
 */
function matchesLocal(wall: Wall | null, taken: number, tzOffset: number): boolean {
  if (wall === null || EPOCHS.has(wall.ms - (wall.offsetMinutes ?? 0) * 60_000)) return false;
  return wall.ms - (wall.offsetMinutes ?? tzOffset) * 60_000 === taken;
}

type Row = { taken_at_original: unknown; tz_offset: unknown; mime: unknown; imported_at: unknown };

export function isTakenAtFromExif(dates: ExifDates, row: Row): boolean {
  const taken = typeof row.taken_at_original === "string" ? Date.parse(row.taken_at_original) : Number.NaN;
  const imported = typeof row.imported_at === "string" ? Date.parse(row.imported_at) : Number.NaN;
  const tzOffset = row.tz_offset;
  if (Number.isNaN(taken) || typeof tzOffset !== "number" || !validOffset(tzOffset)) return false;
  // 스크립트의 `plausible`은 훑은 때 + 하루까지 믿고, 서버는 올린 때까지만 본다. 올리기가 훑은 뒤 하루 안에 끝나면
  // 올린 때가 그보다 일러서, 스크립트가 버린 시각은 여기서도 모두 거짓이다. 올린 때 뒤의 EXIF 시각은 잃지만 틀린 참보다 낫다.
  if (Number.isNaN(imported) || taken < EARLIEST || taken > imported) return false;
  if (matchesLocal(parseWall(dates.original), taken, tzOffset)) return true;
  // 사진의 CreationDate, CreateDate는 스크립트가 보지 않았다. 영상만 견준다.
  if (typeof row.mime !== "string" || !row.mime.startsWith("video/")) return false;
  if (matchesLocal(parseWall(dates.creation), taken, tzOffset)) return true;
  const create = parseWall(dates.create);
  return create !== null && create.offsetMinutes !== null && matchesLocal(create, taken, tzOffset);
}

/**
 * 행에서 `taken_at_from_exif`를 계산한다. 목록은 `exif_dates`, 한 장 읽기(`SELECT *`)는 `exif_json`을 본다.
 * 둘 다 읽지 않은 행이면 모른다는 뜻으로 `undefined`다. 앱은 칸이 없으면 모름으로 본다. 어떤 모양이 와도 던지지 않는다.
 */
export function takenAtFromExif(row: Record<string, unknown>): boolean | undefined {
  const source = "exif_dates" in row ? row.exif_dates : "exif_json" in row ? row.exif_json : undefined;
  if (source === undefined) return undefined;
  if (typeof source !== "string") return false;
  let parsed: unknown;
  try {
    parsed = JSON.parse(source);
  } catch {
    return false;
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return false;
  const raw = parsed as Record<string, unknown>;
  const dates: ExifDates =
    "exif_dates" in row ? raw : { original: raw.DateTimeOriginal, creation: raw.CreationDate, create: raw.CreateDate };
  return isTakenAtFromExif(dates, row as Row);
}
