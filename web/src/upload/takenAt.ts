/**
 * 찍은 시각과 찍은 곳의 시차. 서버의 `taken_at_original`(초까지의 UTC)과 `tz_offset`(분)이 된다.
 *
 * | 파일 | 시각 | 시차 |
 * | --- | --- | --- |
 * | JPEG, EXIF에 `DateTimeOriginal`과 `OffsetTimeOriginal`이 있음 | EXIF | EXIF |
 * | JPEG, `DateTimeOriginal`만 있음 | EXIF를 이 맥의 시간대로 읽음 | 이 맥의 그날 시차 |
 * | 그 밖(PNG, WebP, GIF, AVIF, 영상, EXIF 없는 JPEG) | 파일의 수정 시각 | 이 맥의 그때 시차 |
 *
 * 날짜를 고쳐야 하면 앱에서 `taken_at_override`로 고친다. 원본 파일은 건드리지 않는다(AGENTS.md 0-4).
 */

/** EXIF를 찾는 앞부분. APP1은 JPEG 머리 가까이에 있고 64KB를 넘지 못한다. */
export const EXIF_SCAN_BYTES = 128 * 1024;

export type TakenAt = { taken_at_original: string; tz_offset: number };

/** `timezoneOffset`은 `Date.prototype.getTimezoneOffset`과 같다(UTC − 현지, 분). 테스트가 시간대를 정하려고 받는다. */
export type LocalZone = { timezoneOffset: (date: Date) => number };
const browserZone: LocalZone = { timezoneOffset: (date) => date.getTimezoneOffset() };

export function takenAt(head: Uint8Array, lastModified: number, zone: LocalZone = browserZone): TakenAt {
  const exif = safely(() => readExifDate(head));
  if (exif !== null) {
    const [y, mo, d, h, mi, s] = exif.local;
    const wallClock = Date.UTC(y, mo - 1, d, h, mi, s);
    const offset = exif.offset ?? -zone.timezoneOffset(new Date(y, mo - 1, d, h, mi, s));
    return { taken_at_original: utcSeconds(wallClock - offset * 60_000), tz_offset: offset };
  }
  const when = Math.floor(lastModified / 1000) * 1000;
  return { taken_at_original: utcSeconds(when), tz_offset: -zone.timezoneOffset(new Date(when)) };
}

/** 위에서 막지 못한 깨진 EXIF도 업로드를 멈추지 않고 파일 시각으로 넘어가게 한다. */
function safely(read: () => ExifDate | null): ExifDate | null {
  try {
    return read();
  } catch {
    return null;
  }
}

const utcSeconds = (milliseconds: number) => new Date(milliseconds).toISOString().replace(/\.\d{3}Z$/, "Z");

/** EXIF에 적힌 그대로의 연, 월, 일, 시, 분, 초. 시간대가 없는 벽시계 값이다. */
type WallClock = [number, number, number, number, number, number];
type ExifDate = { local: WallClock; offset: number | null };

/** JPEG의 APP1 EXIF에서 `DateTimeOriginal`(0x9003)과 `OffsetTimeOriginal`(0x9011)을 읽는다. 없거나 깨졌으면 `null`. */
export function readExifDate(bytes: Uint8Array): ExifDate | null {
  if (bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let at = 2;
  while (at + 4 <= bytes.length && bytes[at] === 0xff) {
    const marker = view.getUint8(at + 1);
    const length = view.getUint16(at + 2);
    if (marker === 0xda || marker === 0xd9) return null;
    if (marker === 0xe1 && String.fromCharCode(...bytes.subarray(at + 4, at + 10)) === "Exif\0\0") {
      return readTiff(view, at + 10, Math.min(bytes.length, at + 2 + length));
    }
    at += 2 + length;
  }
  return null;
}

function readTiff(view: DataView, tiff: number, end: number): ExifDate | null {
  if (tiff + 8 > end) return null;
  const little = view.getUint16(tiff) === 0x4949;
  const u16 = (at: number) => view.getUint16(at, little);
  const u32 = (at: number) => view.getUint32(at, little);

  const entries = (ifd: number) => {
    const found = new Map<number, { type: number; count: number; valueAt: number }>();
    if (ifd + 2 > end) return found;
    const count = u16(ifd);
    for (let index = 0; index < count; index++) {
      const entry = ifd + 2 + index * 12;
      if (entry + 12 > end) break;
      const type = u16(entry + 2);
      const n = u32(entry + 4);
      // ASCII(2)는 4바이트 넘으면 값 자리에 위치가 들어 있다.
      const valueAt = type === 2 && n > 4 ? tiff + u32(entry + 8) : entry + 8;
      found.set(u16(entry), { type, count: n, valueAt });
    }
    return found;
  };
  const text = (entry: { type: number; count: number; valueAt: number } | undefined) => {
    if (entry === undefined || entry.type !== 2 || entry.valueAt + entry.count > end) return null;
    const raw = new Uint8Array(view.buffer, view.byteOffset + entry.valueAt, entry.count);
    return String.fromCharCode(...raw).replace(/\0.*$/s, "");
  };

  // ExifIFD 위치는 SHORT(3)나 LONG(4) 하나여야 한다. 다른 타입이면 값 자리가 위치가 아니라서 읽지 않는다.
  const exifPointer = entries(tiff + u32(tiff + 4)).get(0x8769);
  if (exifPointer === undefined || exifPointer.count !== 1 || (exifPointer.type !== 3 && exifPointer.type !== 4)) return null;
  const exifAt = tiff + (exifPointer.type === 3 ? u16(exifPointer.valueAt) : u32(exifPointer.valueAt));
  if (exifAt + 2 > end) return null;
  const exif = entries(exifAt);
  const match = /^(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})$/.exec(text(exif.get(0x9003)) ?? "");
  const local = match === null ? null : (match.slice(1).map(Number) as WallClock);
  if (local === null || !isRealTime(local)) return null;
  const offsetMatch = /^([+-])(\d{2}):(\d{2})$/.exec(text(exif.get(0x9011)) ?? "");
  // 분이 60 이상이면 "+09:99"가 +10:39로 합산되므로 시차로 보지 않는다.
  const offset =
    offsetMatch === null || Number(offsetMatch[3]) >= 60
      ? null
      : (offsetMatch[1] === "-" ? -1 : 1) * (Number(offsetMatch[2]) * 60 + Number(offsetMatch[3]));
  return { local, offset: offset !== null && offset >= -12 * 60 && offset <= 14 * 60 ? offset : null };
}

/** `0000:00:00 00:00:00`처럼 카메라가 시계를 몰라 채운 값과 없는 날짜는 버린다. */
function isRealTime([y, mo, d, h, mi, s]: WallClock) {
  const date = new Date(Date.UTC(y, mo - 1, d, h, mi, s));
  return y >= 1900 && date.getUTCMonth() === mo - 1 && date.getUTCDate() === d && h < 24 && mi < 60 && s < 60;
}
