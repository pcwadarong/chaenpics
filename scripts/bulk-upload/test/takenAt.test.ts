/**
 * 찍은 때와 시차. PC 시간대는 늘 넘겨서 정하므로 이 맥(Asia/Seoul)과 CI(UTC)에서 결과가 같아야 한다. `TZ=UTC`로도 돌린다.
 */
import { describe, expect, it } from "vitest";
import { chooseTakenAt, type DateInputs, fileNameDate, parseTagDate, zoneOffsetAt } from "../src/takenAt.ts";

const NOW = Date.UTC(2026, 11, 26, 0, 0, 0);
const base: DateInputs = {
  isVideo: false,
  exifOriginal: null,
  quicktimeLocal: null,
  quicktimeUtc: null,
  appleDevice: false,
  takeoutSeconds: null,
  fileName: "IMG_0001.JPG",
  mtimeMs: Date.UTC(2025, 0, 2, 3, 4, 5, 678),
  fileZone: null,
  pcZone: "Asia/Seoul",
  nowMs: NOW,
};
const taken = (input: Partial<DateInputs>) => chooseTakenAt({ ...base, ...input });

describe("날짜 글자 읽기", () => {
  it("시차가 붙은 것, 없는 것, 비워 둔 값", () => {
    expect(parseTagDate("2024:10:02 14:30:00+09:00")).toEqual({ wall: { year: 2024, month: 10, day: 2, hour: 14, minute: 30, second: 0 }, offset: 540 });
    expect(parseTagDate("2024:10:02 14:30:00.123-0330")?.offset).toBe(-210);
    expect(parseTagDate("2024:10:02 14:30:00Z")?.offset).toBe(0);
    expect(parseTagDate("2024:10:02 14:30:00")?.offset).toBeNull();
    expect(parseTagDate("0000:00:00 00:00:00")).toBeNull();
    expect(parseTagDate("2023:02:29 10:00:00")).toBeNull();
    expect(parseTagDate("2024:10:02 14:30:00+15:00")).toBeNull();
    expect(parseTagDate("어제")).toBeNull();
  });

  it("시간대 이름을 그 순간의 시차로. 서머타임을 따른다", () => {
    expect(zoneOffsetAt("UTC+9", 0)).toBe(540);
    expect(zoneOffsetAt("UTC-03:30", 0)).toBe(-210);
    expect(zoneOffsetAt("UTC", 0)).toBe(0);
    expect(zoneOffsetAt("Europe/Paris", Date.UTC(2024, 6, 1))).toBe(120);
    expect(zoneOffsetAt("Europe/Paris", Date.UTC(2024, 0, 1))).toBe(60);
    expect(zoneOffsetAt("없는/시간대", 0)).toBeNull();
  });
});

describe("파일 이름의 날짜", () => {
  it.each([
    ["IMG_20241002_143000.jpg", [2024, 10, 2, 14, 30, 0]],
    ["VID_20241002_143000.mp4", [2024, 10, 2, 14, 30, 0]],
    ["PXL_20241002_143000123.jpg", [2024, 10, 2, 14, 30, 0]],
    ["KakaoTalk_20241002_143000123.jpg", [2024, 10, 2, 14, 30, 0]],
    ["20241002_143000.jpg", [2024, 10, 2, 14, 30, 0]],
    ["Screenshot_20241002-143000.png", [2024, 10, 2, 14, 30, 0]],
    ["Screenshot_2024-10-02-14-30-00.png", [2024, 10, 2, 14, 30, 0]],
    ["2024-10-02 14.30.00.jpg", [2024, 10, 2, 14, 30, 0]],
    ["스크린샷 2024-10-02 오후 2.30.00.png", [2024, 10, 2, 14, 30, 0]],
    ["스크린샷 2024-10-02 오전 12.05.00.png", [2024, 10, 2, 0, 5, 0]],
    ["Screen Shot 2024-10-02 at 2.30.00 PM.png", [2024, 10, 2, 14, 30, 0]],
    ["IMG_20241002_143000(1).jpg", [2024, 10, 2, 14, 30, 0]],
  ])("%s", (name, [year, month, day, hour, minute, second]) => {
    expect(fileNameDate(name)).toEqual({ year, month, day, hour, minute, second });
  });

  it.each([
    ["IMG_0001.JPG", "번호만"],
    ["IMG-20241002-WA0001.jpg", "날짜만, 시각 없음"],
    ["20241332_143000.jpg", "없는 달"],
    ["20240230_143000.jpg", "없는 날"],
    ["20241002_253000.jpg", "없는 시"],
    ["1234520241002_143000.jpg", "더 긴 숫자의 일부"],
    ["17000102_143000.jpg", "1900년 전 모양"],
    ["IMG_20241002_143000 IMG_20241003_090000.jpg", "서로 다른 날짜 둘"],
  ])("%s는 쓰지 않는다 (%s)", (name) => {
    expect(fileNameDate(name)).toBeNull();
  });

  it("자모가 풀린 이름도 읽는다", () => {
    expect(fileNameDate("스크린샷 2024-10-02 오후 2.30.00.png".normalize("NFD"))?.hour).toBe(14);
  });
});

describe("찍은 때 고르는 순서", () => {
  it("사진: EXIF에 시차가 붙어 있으면 그대로", () => {
    expect(taken({ exifOriginal: "2024:10:02 14:30:00+09:00", fileZone: { zone: "Europe/Paris", source: "gps" } })).toEqual({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      tzOffset: 540,
      takenAtSource: "exif",
      tzSource: "date",
    });
  });

  it("사진: 시차가 없으면 GPS 자리의 시간대로 읽는다. 해외 사진이 PC 시간대로 밀리지 않는다", () => {
    expect(taken({ exifOriginal: "2024:07:02 14:30:00", fileZone: { zone: "Europe/Paris", source: "gps" } })).toEqual({
      takenAtOriginal: "2024-07-02T12:30:00Z",
      tzOffset: 120,
      takenAtSource: "exif",
      tzSource: "gps",
    });
  });

  it("사진: 시차도 GPS도 없으면 이 PC의 시간대", () => {
    expect(taken({ exifOriginal: "2024:07:02 14:30:00" })).toMatchObject({ takenAtOriginal: "2024-07-02T05:30:00Z", tzOffset: 540, tzSource: "pc" });
    expect(taken({ exifOriginal: "2024:07:02 14:30:00", pcZone: "America/New_York" })).toMatchObject({
      takenAtOriginal: "2024-07-02T18:30:00Z",
      tzOffset: -240,
    });
  });

  it("사진: 파일 시차 칸(UTC+9 모양)", () => {
    expect(taken({ exifOriginal: "2024:07:02 14:30:00", fileZone: { zone: "UTC+9", source: "file" }, pcZone: "UTC" })).toMatchObject({
      takenAtOriginal: "2024-07-02T05:30:00Z",
      tzSource: "file",
    });
  });

  it("영상: QuickTime creationdate(시차 포함)가 CreateDate보다 먼저", () => {
    expect(
      taken({ isVideo: true, quicktimeLocal: "2024:10:02 14:30:00+09:00", quicktimeUtc: "2024:10:02 06:00:00", exifOriginal: "2020:01:01 00:00:00" }),
    ).toEqual({ takenAtOriginal: "2024-10-02T05:30:00Z", tzOffset: 540, takenAtSource: "quicktime", tzSource: "date" });
  });

  it("영상: 애플 기기의 CreateDate는 UTC로 읽고 시차만 GPS나 PC에서", () => {
    expect(taken({ isVideo: true, appleDevice: true, quicktimeUtc: "2024:10:02 05:30:00", pcZone: "UTC" })).toEqual({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      tzOffset: 0,
      takenAtSource: "quicktime_utc",
      tzSource: "pc",
    });
    expect(taken({ isVideo: true, quicktimeUtc: "2024:10:02 05:30:00", fileZone: { zone: "Asia/Seoul", source: "gps" }, pcZone: "UTC" })).toMatchObject({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      tzOffset: 540,
      tzSource: "gps",
    });
  });

  it("영상: creationdate가 없으면 DateTimeOriginal(시차 포함)이 CreateDate보다 먼저", () => {
    expect(taken({ isVideo: true, exifOriginal: "2024:10:02 14:30:00+09:00", quicktimeUtc: "2024:10:02 14:30:00" })).toEqual({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      tzOffset: 540,
      takenAtSource: "exif",
      tzSource: "date",
    });
  });

  it("영상: 애플 기기가 아닌 CreateDate는 UTC로 읽되 카메라 영상으로 따로 남긴다", () => {
    expect(taken({ isVideo: true, quicktimeUtc: "2024:10:02 05:30:00", pcZone: "UTC" })).toMatchObject({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      takenAtSource: "quicktime_camera",
    });
  });

  it("영상: 파일이 시간대를 알려 주고 이름의 날짜, 시각이 CreateDate와 같으면 현지 시각으로 읽는다", () => {
    const input = { isVideo: true, quicktimeUtc: "2024:10:02 14:30:00", pcZone: "Asia/Seoul", fileZone: { zone: "Asia/Seoul", source: "gps" as const } };
    expect(taken({ ...input, fileName: "VID_20241002_143000.mp4" })).toEqual({
      takenAtOriginal: "2024-10-02T05:30:00Z",
      tzOffset: 540,
      takenAtSource: "quicktime_wall",
      tzSource: "gps",
    });
    // 이름이 1초라도 다르면 UTC로 읽는다.
    expect(taken({ ...input, fileName: "VID_20241002_143001.mp4" })).toMatchObject({ takenAtOriginal: "2024-10-02T14:30:00Z", takenAtSource: "quicktime_camera" });
  });

  it("영상: 시간대를 모르면 이름이 같아도 UTC로 읽고 틀릴 수 있는 영상으로 센다(런던 겨울, 위치 끔)", () => {
    const london = { isVideo: true, fileName: "VID_20240115_143000.mp4", quicktimeUtc: "2024:01:15 14:30:00", pcZone: "Asia/Seoul" };
    expect(taken(london)).toMatchObject({ takenAtOriginal: "2024-01-15T14:30:00Z", takenAtSource: "quicktime_camera" });
    expect(taken({ ...london, appleDevice: true })).toMatchObject({ takenAtOriginal: "2024-01-15T14:30:00Z", takenAtSource: "quicktime_camera" });
    // GPS 시간대가 있으면 현지 시각으로 읽어도 같은 순간이다.
    expect(taken({ ...london, fileZone: { zone: "Europe/London", source: "gps" } })).toMatchObject({ takenAtOriginal: "2024-01-15T14:30:00Z", tzOffset: 0 });
  });

  it("영상: 비워 둔 QuickTime 날짜와 1970, 1904년 시작점은 건너뛴다", () => {
    expect(taken({ isVideo: true, quicktimeUtc: "0000:00:00 00:00:00" }).takenAtSource).toBe("modified");
    expect(taken({ isVideo: true, quicktimeUtc: "1904:01:01 00:00:00" }).takenAtSource).toBe("modified");
    expect(taken({ isVideo: true, quicktimeLocal: "1970:01:01 00:00:00Z", quicktimeUtc: "2024:10:02 05:30:00", appleDevice: true }).takenAtSource).toBe("quicktime_utc");
  });

  it("사진: 1970-01-01T00:00:00Z는 빈 값", () => {
    expect(parseTagDate("1970:01:01 00:00:00Z")).toBeNull();
    expect(parseTagDate("1970:01:01 00:00:00")).toBeNull();
    expect(parseTagDate("1904:01:01 00:00:00")).toBeNull();
    // 시차가 붙어도 같은 순간이면 시작점이다.
    expect(parseTagDate("1970:01:01 09:00:00+09:00")).toBeNull();
    expect(parseTagDate("1970:01:01 00:00:00+09:00")).not.toBeNull();
    expect(parseTagDate("1970:01:01 00:00:01")).not.toBeNull();
    expect(taken({ exifOriginal: "1970:01:01 00:00:00", fileName: "IMG_20241002_143000.jpg" }).takenAtSource).toBe("file_name");
  });

  it("파일에 날짜가 없으면 테이크아웃 JSON → 파일 이름 → 수정 시각", () => {
    const takeout = Date.UTC(2023, 4, 6, 7, 8, 9) / 1000;
    expect(taken({ takeoutSeconds: takeout, fileName: "IMG_20241002_143000.jpg" })).toMatchObject({
      takenAtOriginal: "2023-05-06T07:08:09Z",
      tzOffset: 540,
      takenAtSource: "takeout",
    });
    expect(taken({ fileName: "IMG_20241002_143000.jpg" })).toMatchObject({ takenAtOriginal: "2024-10-02T05:30:00Z", takenAtSource: "file_name" });
    expect(taken({})).toEqual({ takenAtOriginal: "2025-01-02T03:04:05Z", tzOffset: 540, takenAtSource: "modified", tzSource: "pc" });
  });

  it("말이 안 되는 날짜(1900년 전, 지금보다 하루 넘게 뒤)는 다음 순서로 넘어간다", () => {
    expect(taken({ exifOriginal: "1899:12:31 23:00:00" }).takenAtSource).toBe("modified");
    expect(taken({ exifOriginal: "2027:01:01 00:00:00" }).takenAtSource).toBe("modified");
    expect(taken({ exifOriginal: "2026:12:26 20:00:00" }).takenAtSource).toBe("exif");
  });

  it("서머타임이 바뀌는 날의 벽시계 값", () => {
    // 2024-03-31 02:30은 파리에서 없는 시각이다. 그래도 하나의 순간으로 정한다.
    const result = taken({ exifOriginal: "2024:03:31 03:30:00", fileZone: { zone: "Europe/Paris", source: "gps" } });
    expect(result).toMatchObject({ takenAtOriginal: "2024-03-31T01:30:00Z", tzOffset: 120 });
  });

  it("초 아래는 버린다(앱의 rounded(.down)과 같음)", () => {
    expect(taken({ mtimeMs: Date.UTC(2025, 0, 2, 3, 4, 5, 999) }).takenAtOriginal).toBe("2025-01-02T03:04:05Z");
  });
});
