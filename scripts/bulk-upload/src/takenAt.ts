/**
 * 찍은 때와 시차를 고른다. 순서(설계 2.4, 소유자 결정 2026-12-26):
 *
 *   사진  1 EXIF DateTimeOriginal                       → 2 테이크아웃 JSON → 3 분명한 파일 이름 → 4 파일 수정 시각
 *   영상  1 QuickTime creationdate(시차 포함) 2 DateTimeOriginal 3 CreateDate → 4 테이크아웃 JSON → 5 분명한 파일 이름 → 6 파일 수정 시각
 *
 * 영상의 CreateDate는 규격상 UTC지만 카메라는 현지 시각을 적는 일이 많다. 파일이 시간대를 알려 주고 파일 이름의 날짜와
 * 시각이 CreateDate와 똑같을 때만 현지 시각으로 읽는다. 그 밖에는 UTC로 읽되 애플 기기가 아니거나 이름과 같아 헷갈리면
 * `quicktime_camera`로 남겨 보고에 따로 센다.
 *
 * 파일에는 시각이 벽시계 값(`2024:10:02 14:30:00`)으로만 있을 때가 많다. 시차는 날짜에 붙은 것 → 파일이 알려 주는 시간대
 * (`OffsetTimeOriginal`, GPS 자리) → 이 PC의 시간대 순으로 정한다. PC 시간대로 읽으면 해외 사진이 몇 시간 밀릴 수 있어
 * 그렇게 정한 수를 보고에 적는다.
 */

export type TakenAtSource =
  | "exif"
  | "quicktime"
  | "quicktime_utc"
  | "quicktime_camera"
  | "quicktime_wall"
  | "takeout"
  | "file_name"
  | "modified";
/** `date`: 날짜 값에 시차가 붙어 있음, `file`: 파일의 시차 칸, `gps`: GPS 자리의 시간대, `pc`: 이 PC의 시간대. */
export type TzSource = "date" | "file" | "gps" | "pc";

export type TakenAt = {
  /** `2024-10-02T05:30:00Z`. 서버의 `taken_at_original` 모양(초까지, UTC). */
  takenAtOriginal: string;
  /** 분. 서버의 시차 범위(-12시간~+14시간) 안이다. */
  tzOffset: number;
  takenAtSource: TakenAtSource;
  tzSource: TzSource;
};

export type DateInputs = {
  isVideo: boolean;
  /** 날짜 태그의 글자 그대로(`2024:10:02 14:30:00+09:00`). exiftool-vendored가 바꾸기 전 값이다. */
  exifOriginal: string | null;
  quicktimeLocal: string | null;
  quicktimeUtc: string | null;
  /** 영상의 제조사가 애플이면 CreateDate를 UTC로 믿는다. 아니면 UTC로 읽되 틀릴 수 있다고 남긴다. */
  appleDevice: boolean;
  /** 테이크아웃 JSON의 `photoTakenTime.timestamp`(초). */
  takeoutSeconds: number | null;
  fileName: string;
  mtimeMs: number;
  /** 파일이 알려 주는 시간대. `UTC+9`, `Europe/Paris` 같은 모양이다. 없으면 `null`. */
  fileZone: { zone: string; source: "file" | "gps" } | null;
  /** 이 PC의 시간대(IANA 이름). */
  pcZone: string;
  /** 이보다 늦은 날짜는 틀린 값으로 보고 다음 순서로 넘어간다. 카메라 시계가 조금 빠를 수 있어 하루를 더 둔다. */
  nowMs: number;
};

type Wall = { year: number; month: number; day: number; hour: number; minute: number; second: number };

const MIN_OFFSET = -12 * 60;
const MAX_OFFSET = 14 * 60;
const DAY_MS = 24 * 60 * 60 * 1000;

const validWall = (w: Wall) =>
  w.month >= 1 && w.month <= 12 && w.day >= 1 && w.day <= new Date(Date.UTC(w.year, w.month, 0)).getUTCDate() &&
  w.hour <= 23 && w.minute <= 59 && w.second <= 59;

const wallMs = (w: Wall) => Date.UTC(w.year, w.month - 1, w.day, w.hour, w.minute, w.second);

/** `+09:00`, `+0900`, `-03:30`, `Z`를 분으로. */
function offsetText(text: string): number | null {
  if (text === "Z") return 0;
  const match = /^([+-])(\d{2}):?(\d{2})$/.exec(text);
  if (match === null) return null;
  const minutes = (Number(match[2]) * 60 + Number(match[3])) * (match[1] === "-" ? -1 : 1);
  return minutes >= MIN_OFFSET && minutes <= MAX_OFFSET ? minutes : null;
}

/** 시계를 맞추지 않은 기기가 적는 시작점(순간). 그 순간에 찍은 사진은 없다고 보고 빈 값으로 둔다. */
const EPOCHS = new Set([Date.UTC(1970, 0, 1), Date.UTC(1904, 0, 1)]);

/** EXIF, QuickTime 날짜 글자. `0000:00:00 00:00:00`처럼 비워 둔 값, 1970년과 1904년의 시작점, 없는 날은 `null`. */
export function parseTagDate(raw: string | null): { wall: Wall; offset: number | null } | null {
  if (raw === null) return null;
  const match = /^(\d{4})[:-](\d{2})[:-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$/.exec(raw.trim());
  if (match === null) return null;
  const [, y, mo, d, h, mi, s, zone] = match;
  const wall = { year: Number(y), month: Number(mo), day: Number(d), hour: Number(h), minute: Number(mi), second: Number(s) };
  if (!validWall(wall)) return null;
  const offset = zone === undefined ? null : offsetText(zone);
  if (zone !== undefined && offset === null) return null;
  // `1970:01:01 09:00:00+09:00`도 같은 시작점이다. 시차가 없으면 UTC로 보고 견준다.
  if (EPOCHS.has(wallMs(wall) - (offset ?? 0) * 60_000)) return null;
  return { wall, offset };
}

/**
 * 파일 이름의 날짜와 시각. 모양이 분명한 것만 본다(소유자 결정 2026-12-26). 날짜만 있는 이름(`IMG-20241002-WA0001`)은 시각을 몰라 쓰지 않는다.
 * - `IMG_20241002_143000`, `VID_…`, `PXL_20241002_143000123`, `KakaoTalk_20241002_143000123`, `20241002_143000`, `Screenshot_20241002-143000`
 * - `Screenshot_2024-10-02-14-30-00`, `2024-10-02 14.30.00`
 * - 맥 스크린샷 `스크린샷 2024-10-02 오후 2.30.00`, `Screen Shot 2024-10-02 at 2.30.00 PM`
 * 서로 다른 날짜가 둘 이상 나오면 분명하지 않아 쓰지 않는다.
 */
export function fileNameDate(fileName: string): Wall | null {
  const name = fileName.normalize("NFC");
  const found: Wall[] = [];
  const add = (y: string, mo: string, d: string, h: number, mi: string, s: string) => {
    const wall = { year: Number(y), month: Number(mo), day: Number(d), hour: h, minute: Number(mi), second: Number(s) };
    if (validWall(wall)) found.push(wall);
  };
  for (const m of name.matchAll(/(?<!\d)((?:19|20)\d{2})(\d{2})(\d{2})[_-](\d{2})(\d{2})(\d{2})\d{0,3}(?!\d)/g)) add(m[1]!, m[2]!, m[3]!, Number(m[4]), m[5]!, m[6]!);
  for (const m of name.matchAll(/(?<!\d)((?:19|20)\d{2})-(\d{2})-(\d{2})[ _-](\d{2})[-.:](\d{2})[-.:](\d{2})(?!\d)/g)) add(m[1]!, m[2]!, m[3]!, Number(m[4]), m[5]!, m[6]!);
  const twelve = (hour: string, afternoon: boolean) => {
    const h = Number(hour);
    return h < 1 || h > 12 ? 99 : (h % 12) + (afternoon ? 12 : 0);
  };
  for (const m of name.matchAll(/(?<!\d)((?:19|20)\d{2})-(\d{2})-(\d{2}) (오전|오후) (\d{1,2})\.(\d{2})\.(\d{2})(?!\d)/g)) {
    add(m[1]!, m[2]!, m[3]!, twelve(m[5]!, m[4] === "오후"), m[6]!, m[7]!);
  }
  for (const m of name.matchAll(/(?<!\d)((?:19|20)\d{2})-(\d{2})-(\d{2}) at (\d{1,2})\.(\d{2})\.(\d{2}) ?([AP]M)(?![A-Za-z])/gi)) {
    add(m[1]!, m[2]!, m[3]!, twelve(m[4]!, m[7]!.toUpperCase() === "PM"), m[5]!, m[6]!);
  }
  const distinct = new Set(found.map(wallMs));
  return distinct.size === 1 ? found[0]! : null;
}

/** 시간대 이름을 그 순간의 시차(분)로. `UTC+9`, `UTC-03:30`, `UTC` 같은 고정 시차와 IANA 이름을 받는다. 모르면 `null`. */
export function zoneOffsetAt(zone: string, instantMs: number): number | null {
  const fixed = /^(?:UTC|GMT)(?:([+-])(\d{1,2})(?::?(\d{2}))?)?$/.exec(zone);
  if (fixed !== null) {
    const minutes = fixed[1] === undefined ? 0 : (Number(fixed[2]) * 60 + Number(fixed[3] ?? 0)) * (fixed[1] === "-" ? -1 : 1);
    return minutes >= MIN_OFFSET && minutes <= MAX_OFFSET ? minutes : null;
  }
  let name: string | undefined;
  try {
    name = new Intl.DateTimeFormat("en-US", { timeZone: zone, timeZoneName: "longOffset" })
      .formatToParts(new Date(instantMs))
      .find((part) => part.type === "timeZoneName")?.value;
  } catch {
    return null;
  }
  if (name === undefined) return null;
  return name === "GMT" ? 0 : offsetText(name.replace(/^GMT/, ""));
}

/** 그 시간대의 벽시계 값이 가리키는 순간. 서머타임이 바뀌는 시각은 두 번 맞춰 본다. */
function wallInZone(wall: Wall, zone: string): { instantMs: number; offset: number } | null {
  const asUtc = wallMs(wall);
  const first = zoneOffsetAt(zone, asUtc);
  if (first === null) return null;
  const second = zoneOffsetAt(zone, asUtc - first * 60_000);
  if (second === null) return null;
  return { instantMs: asUtc - second * 60_000, offset: second };
}

const iso = (instantMs: number) => new Date(Math.floor(instantMs / 1000) * 1000).toISOString().replace(/\.\d{3}Z$/, "Z");

export function chooseTakenAt(input: DateInputs): TakenAt {
  const plausible = (instantMs: number) => {
    const year = new Date(instantMs).getUTCFullYear();
    return year >= 1900 && instantMs <= input.nowMs + DAY_MS;
  };
  /** 파일의 시간대, 없으면 PC 시간대로 벽시계 값을 읽는다. */
  const fromWall = (wall: Wall, takenAtSource: TakenAtSource): TakenAt | null => {
    const file = input.fileZone === null ? null : wallInZone(wall, input.fileZone.zone);
    const resolved = file ?? wallInZone(wall, input.pcZone);
    if (resolved === null || !plausible(resolved.instantMs)) return null;
    return { takenAtOriginal: iso(resolved.instantMs), tzOffset: resolved.offset, takenAtSource, tzSource: file !== null ? input.fileZone!.source : "pc" };
  };
  /** 순간을 아는 값. 시차만 파일의 시간대나 PC 시간대에서 고른다. */
  const fromInstant = (instantMs: number, takenAtSource: TakenAtSource): TakenAt | null => {
    if (!Number.isFinite(instantMs) || !plausible(instantMs)) return null;
    const file = input.fileZone === null ? null : zoneOffsetAt(input.fileZone.zone, instantMs);
    const offset = file ?? zoneOffsetAt(input.pcZone, instantMs) ?? 0;
    return { takenAtOriginal: iso(instantMs), tzOffset: offset, takenAtSource, tzSource: file !== null ? input.fileZone!.source : "pc" };
  };
  /** 날짜에 시차가 붙어 있으면 그대로, 없으면 벽시계 값으로. */
  const fromTag = (raw: string | null, takenAtSource: TakenAtSource): TakenAt | null => {
    const parsed = parseTagDate(raw);
    if (parsed === null) return null;
    if (parsed.offset === null) return fromWall(parsed.wall, takenAtSource);
    const instantMs = wallMs(parsed.wall) - parsed.offset * 60_000;
    return plausible(instantMs) ? { takenAtOriginal: iso(instantMs), tzOffset: parsed.offset, takenAtSource, tzSource: "date" } : null;
  };

  const candidates: (() => TakenAt | null)[] = input.isVideo
    ? [
        () => fromTag(input.quicktimeLocal, "quicktime"),
        () => fromTag(input.exifOriginal, "exif"),
        () => {
          const parsed = parseTagDate(input.quicktimeUtc);
          if (parsed === null) return null;
          if (parsed.offset !== null) return fromTag(input.quicktimeUtc, "quicktime_utc");
          const named = fileNameDate(input.fileName);
          const sameAsName = named !== null && wallMs(named) === wallMs(parsed.wall);
          // 파일이 시간대를 알려 주고 이름이 같은 벽시계 값이면 카메라가 현지 시각을 적은 것이다.
          // 시간대를 모르면 그러지 않는다. 날짜가 든 이름은 대개 폰이고, 이름과 CreateDate가 같아지는 것은 시차 0인 곳에서
          // UTC가 맞는 폰 영상일 때가 많다. 그 영상을 PC 시간대로 읽으면 시차만큼 틀리고 보고에도 안 보인다.
          if (sameAsName && input.fileZone !== null) return fromWall(parsed.wall, "quicktime_wall");
          return fromInstant(wallMs(parsed.wall), input.appleDevice && !sameAsName ? "quicktime_utc" : "quicktime_camera");
        },
      ]
    : [() => fromTag(input.exifOriginal, "exif")];
  candidates.push(
    () => (input.takeoutSeconds === null ? null : fromInstant(input.takeoutSeconds * 1000, "takeout")),
    () => {
      const wall = fileNameDate(input.fileName);
      return wall === null ? null : fromWall(wall, "file_name");
    },
  );
  for (const candidate of candidates) {
    const found = candidate();
    if (found !== null) return found;
  }
  // 마지막 순서라 틀릴 수 있어도 쓴다. 서버는 찍은 때가 없는 사진을 받지 않는다.
  const offset = zoneOffsetAt(input.pcZone, input.mtimeMs) ?? 0;
  return { takenAtOriginal: iso(input.mtimeMs), tzOffset: offset, takenAtSource: "modified", tzSource: "pc" };
}
