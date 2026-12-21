import { describe, expect, it } from "vitest";
import { readExifDate, takenAt } from "./takenAt.ts";

/** 테스트에서 만드는 JPEG 머리. EXIF의 날짜 칸만 넣는다. 실제 사진은 쓰지 않는다. */
function jpegWithExif(fields: { date?: string; offset?: string }, little = true): Uint8Array {
  const tags = [
    ...(fields.date === undefined ? [] : [{ tag: 0x9003, text: `${fields.date}\0` }]),
    ...(fields.offset === undefined ? [] : [{ tag: 0x9011, text: `${fields.offset}\0` }]),
  ];
  const exifIfd = 26;
  const dataStart = exifIfd + 2 + tags.length * 12 + 4;
  const data = tags.map(({ text }) => text).join("");
  const tiff = new DataView(new ArrayBuffer(dataStart + data.length));
  tiff.setUint16(0, little ? 0x4949 : 0x4d4d);
  tiff.setUint16(2, 42, little);
  tiff.setUint32(4, 8, little);
  tiff.setUint16(8, 1, little);
  tiff.setUint16(10, 0x8769, little);
  tiff.setUint16(12, 4, little);
  tiff.setUint32(14, 1, little);
  tiff.setUint32(18, exifIfd, little);
  tiff.setUint16(exifIfd, tags.length, little);
  let at = dataStart;
  tags.forEach(({ tag, text }, index) => {
    const entry = exifIfd + 2 + index * 12;
    tiff.setUint16(entry, tag, little);
    tiff.setUint16(entry + 2, 2, little);
    tiff.setUint32(entry + 4, text.length, little);
    tiff.setUint32(entry + 8, at, little);
    at += text.length;
  });
  const body = new Uint8Array(tiff.buffer);
  body.set(
    [...data].map((char) => char.charCodeAt(0)),
    dataStart,
  );

  const app1Length = 2 + 6 + body.length;
  const app0 = [0xff, 0xe0, 0x00, 0x04, 0x00, 0x00];
  return new Uint8Array([
    0xff,
    0xd8,
    ...app0,
    0xff,
    0xe1,
    app1Length >> 8,
    app1Length & 0xff,
    ..."Exif\0\0".split("").map((char) => char.charCodeAt(0)),
    ...body,
    0xff,
    0xda,
  ]);
}

/** 서울(UTC+9). 브라우저의 시간대와 상관없이 같은 결과를 보려고 정해서 넘긴다. */
const seoul = { timezoneOffset: () => -540 };

describe("takenAt", () => {
  it("EXIF의 찍은 시각과 시차로 UTC와 시차를 정한다", () => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset: "+09:00" });
    expect(takenAt(head, 0, { timezoneOffset: () => 0 })).toEqual({ taken_at_original: "2026-12-18T03:10:00Z", tz_offset: 540 });
  });

  it("빅 엔디언 EXIF와 음수 시차도 읽는다", () => {
    const head = jpegWithExif({ date: "2026:01:01 00:30:00", offset: "-05:00" }, false);
    expect(takenAt(head, 0, seoul)).toEqual({ taken_at_original: "2026-01-01T05:30:00Z", tz_offset: -300 });
  });

  it("날짜가 UTC로 바뀌며 하루를 넘어가도 맞다", () => {
    const head = jpegWithExif({ date: "2026:12:01 08:00:00", offset: "+09:00" });
    expect(takenAt(head, 0, seoul).taken_at_original).toBe("2026-11-30T23:00:00Z");
  });

  it("시차가 없으면 EXIF 시각을 이 맥의 시간대로 읽는다", () => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00" });
    expect(takenAt(head, 0, seoul)).toEqual({ taken_at_original: "2026-12-18T03:10:00Z", tz_offset: 540 });
  });

  it("카메라가 비워 둔 날짜나 없는 날짜는 쓰지 않고 파일 시각으로 간다", () => {
    const lastModified = Date.UTC(2026, 11, 20, 1, 2, 3, 999);
    for (const date of ["0000:00:00 00:00:00", "2026:02:30 10:00:00", "2026:12:18 25:00:00"]) {
      expect(takenAt(jpegWithExif({ date, offset: "+09:00" }), lastModified, seoul)).toEqual({
        taken_at_original: "2026-12-20T01:02:03Z",
        tz_offset: 540,
      });
    }
  });

  it("EXIF가 없으면 파일의 수정 시각을 초까지 쓴다", () => {
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47]);
    expect(takenAt(png, Date.UTC(2026, 6, 1, 12, 0, 0, 500), seoul)).toEqual({ taken_at_original: "2026-07-01T12:00:00Z", tz_offset: 540 });
  });

  it("범위를 벗어난 시차는 버리고 이 맥의 시차를 쓴다", () => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset: "+15:00" });
    expect(takenAt(head, 0, seoul).tz_offset).toBe(540);
  });

  it.each(["+09:99", "-05:60"])("분이 60 이상인 시차(%s)는 합산하지 않고 버린다", (offset) => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset });
    expect(takenAt(head, 0, seoul).tz_offset).toBe(540);
  });

  it.each([
    ["타입이 ASCII", 2, 1, 26],
    ["타입이 BYTE", 1, 1, 26],
    // 4바이트를 넘는 ASCII는 값 자리를 위치로 읽는다. 고치기 전에는 파일 밖을 읽어 RangeError로 업로드가 멈췄다.
    ["타입이 ASCII이고 5바이트", 2, 5, 0xfffffff0],
    ["위치가 파일 밖", 4, 1, 0xfffffff0],
    ["개수가 둘", 4, 2, 26],
  ])("ExifIFD 위치가 깨졌으면(%s) 멈추지 않고 파일 시각으로 간다", (_, type, count, pointer) => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset: "+09:00" });
    // TIFF 머리는 SOI(2) + APP0(6) + APP1 머리(4) + "Exif\0\0"(6) 뒤인 18에서 시작한다. ExifIFD 항목의 타입은 +12, 값은 +18.
    const view = new DataView(head.buffer);
    view.setUint16(18 + 12, type, true);
    view.setUint32(18 + 14, count, true);
    view.setUint32(18 + 18, pointer, true);
    const lastModified = Date.UTC(2026, 11, 20, 1, 2, 3);
    expect(takenAt(head, lastModified, seoul)).toEqual({ taken_at_original: "2026-12-20T01:02:03Z", tz_offset: 540 });
  });

  it("잘린 EXIF에서 멈추지 않는다", () => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset: "+09:00" });
    for (let length = 0; length < head.length; length += 7) expect(() => readExifDate(head.subarray(0, length))).not.toThrow();
  });
});

describe("takenAt 경계", () => {
  const lastModified = Date.UTC(2026, 11, 20, 1, 2, 3);
  const fileTime = { taken_at_original: "2026-12-20T01:02:03Z", tz_offset: 540 };

  it.each(["2026:12:18 12:60:00", "2026:12:18 12:10:60", "2026:12:18 24:00:00", "1899:12:31 23:59:59"])(
    "찍은 시각의 칸이 범위를 하나 넘으면(%s) 파일 시각으로 간다",
    (date) => {
      expect(takenAt(jpegWithExif({ date, offset: "+09:00" }), lastModified, seoul)).toEqual(fileTime);
    },
  );

  it.each([
    ["2026:12:18 12:59:59", "2026-12-18T03:59:59Z"],
    ["1900:01:01 00:00:00", "1899-12-31T15:00:00Z"],
  ])("범위 안의 끝 값(%s)은 그대로 읽는다", (date, utc) => {
    expect(takenAt(jpegWithExif({ date, offset: "+09:00" }), lastModified, seoul).taken_at_original).toBe(utc);
  });

  it.each([
    ["+14:00", 840],
    ["-12:00", -720],
    ["+09:59", 599],
    ["+14:01", 540],
    ["-12:01", 540],
  ])("시차 %s → %i분 (범위 밖이면 이 맥의 시차)", (offset, minutes) => {
    expect(takenAt(jpegWithExif({ date: "2026:12:18 12:10:00", offset }), lastModified, seoul).tz_offset).toBe(minutes);
  });

  it("글이 EXIF 조각의 끝에 딱 맞으면 읽고, 한 바이트 모자라면 그 칸만 버린다", () => {
    const head = jpegWithExif({ date: "2026:12:18 12:10:00", offset: "+09:00" });
    // 맨 끝 두 바이트는 SOS 표시라 빼도 EXIF 조각은 그대로다. 시차 글이 조각의 마지막 바이트까지 닿는다.
    expect(readExifDate(head.subarray(0, head.length - 2))?.offset).toBe(540);
    expect(readExifDate(head.subarray(0, head.length - 3))).toEqual({ local: [2026, 12, 18, 12, 10, 0], offset: null });
  });
});
