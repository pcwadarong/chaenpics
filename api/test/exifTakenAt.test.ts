import { describe, expect, it } from "vitest";
import { chooseTakenAt, type DateInputs } from "../../scripts/bulk-upload/src/takenAt.ts";
import { takenAtFromExif } from "../src/exifTakenAt.ts";
import { useServer } from "./server.ts";

/** 서울(+9시간)에서 2024-10-02 14:30:00에 찍어 2026-12-29에 올린 사진. */
const seoul = { taken_at_original: "2024-10-02T05:30:00Z", tz_offset: 540, mime: "image/jpeg", imported_at: "2026-12-29T00:00:00Z" };
const exif = (tags: Record<string, unknown>, row: Partial<typeof seoul> = {}) => ({ ...seoul, ...row, exif_json: JSON.stringify(tags) });
const video = (tags: Record<string, unknown>, row: Partial<typeof seoul> = {}) => exif(tags, { mime: "video/quicktime", ...row });

describe("takenAtFromExif", () => {
  it("시차가 없는 DateTimeOriginal을 찍은 곳의 시각으로 읽어 taken_at_original과 같을 때, 값은 참이어야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00" }))).toBe(true);
  });

  it("tz_offset이 0, 음수, 30분 단위일 때도, 그 시차로 읽어 견줘야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 05:30:00" }, { tz_offset: 0 }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 01:30:00" }, { tz_offset: -240 }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 11:00:00" }, { tz_offset: 330 }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 11:00:00" }, { tz_offset: 300 }))).toBe(false);
  });

  it("DateTimeOriginal에 시차가 붙어 있을 때, tz_offset이 아니라 그 시차로 읽고 Z와 +0900 모양도 받아야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 06:30:00+01:00" }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00+0900" }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 05:30:00Z" }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00+01:00" }))).toBe(false);
  });

  it("시차가 -12~+14시간 밖이거나 tz_offset이 범위 밖일 때, 값은 거짓이어야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 20:30:00+15:00" }))).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00" }, { tz_offset: 900 }))).toBe(false);
  });

  it("1970년과 1904년의 시작점일 때, taken_at_original과 같아도 거짓이어야 한다", () => {
    const epoch = { taken_at_original: "1970-01-01T00:00:00Z", tz_offset: 0 };
    expect(takenAtFromExif(exif({ DateTimeOriginal: "1970:01:01 00:00:00" }, epoch))).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "1970:01:01 09:00:00+09:00" }, { taken_at_original: "1970-01-01T00:00:00Z" }))).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "1904:01:01 00:00:00" }, { ...epoch, taken_at_original: "1904-01-01T00:00:00Z" }))).toBe(false);
  });

  it("시차 없는 글자가 시작점인지 볼 때, 스크립트처럼 tz_offset이 아니라 UTC로 읽어야 한다", () => {
    // UTC로는 시작점이 아니라 스크립트가 받은 글자다. 서울 시각으로 읽으면 시작점과 같아진다.
    const seoulMorning = { taken_at_original: "1970-01-01T00:00:00Z", tz_offset: 540 };
    expect(takenAtFromExif(exif({ DateTimeOriginal: "1970:01:01 09:00:00" }, seoulMorning))).toBe(true);
    // UTC로 시작점이라 스크립트가 버린 글자다. 서울 시각으로 읽은 순간과 같아도 참이 아니다.
    const seoulEpoch = { taken_at_original: "1969-12-31T15:00:00Z", tz_offset: 540 };
    expect(takenAtFromExif(exif({ DateTimeOriginal: "1970:01:01 00:00:00" }, seoulEpoch))).toBe(false);
  });

  it("올린 때보다 뒤이거나 1900년 전일 때, EXIF와 같아도 스크립트가 버렸을 수 있는 시각이라 거짓이어야 한다", () => {
    const at = (taken: string, wall: string, tz_offset = 0) => takenAtFromExif(exif({ DateTimeOriginal: wall }, { taken_at_original: taken, tz_offset }));
    expect(at("2026-12-29T00:00:00Z", "2026:12:29 00:00:00")).toBe(true);
    expect(at("2026-12-29T00:00:01Z", "2026:12:29 00:00:01")).toBe(false);
    expect(at("1900-01-01T00:00:00Z", "1900:01:01 00:00:00")).toBe(true);
    expect(at("1899-12-31T23:59:59Z", "1899:12:31 23:59:59")).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00" }, { imported_at: "올린 때 모름" }))).toBe(false);
  });

  it("소수 초가 붙은 DateTimeOriginal일 때, 초까지만 견줘야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00.512" }))).toBe(true);
  });

  it("EXIF에 시각이 있어도 taken_at_original과 다를 때(파일 수정 시각을 썼을 때), 값은 거짓이어야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:31:00" }))).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2031:01:01 00:00:00" }))).toBe(false);
  });

  it("자정 근처의 사진일 때, 날짜가 넘어가는 시차도 맞게 읽어야 한다", () => {
    const night = { taken_at_original: "2024-10-01T15:30:00Z" };
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 00:30:00" }, night))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:01 00:30:00" }, night))).toBe(false);
  });

  it("EXIF가 없거나 시각 칸이 없을 때, 값은 거짓이어야 한다", () => {
    expect(takenAtFromExif({ ...seoul, exif_json: null })).toBe(false);
    expect(takenAtFromExif(exif({ Make: "Apple" }))).toBe(false);
  });

  it("깨진 JSON이나 예상과 다른 모양일 때, 던지지 않고 거짓이어야 한다", () => {
    const deep = `${"[".repeat(20_000)}${"]".repeat(20_000)}`;
    for (const broken of ["{", "", "[1,2]", '"2024:10:02 14:30:00"', "null", "42", "1e999", deep]) {
      expect(takenAtFromExif({ ...seoul, exif_json: broken }), broken.slice(0, 20)).toBe(false);
    }
    for (const value of [5, null, ["2024:10:02 14:30:00"], { a: 1 }, "0000:00:00 00:00:00", "2024:02:30 14:30:00", "어제"]) {
      expect(takenAtFromExif(exif({ DateTimeOriginal: value })), JSON.stringify(value)).toBe(false);
    }
    expect(takenAtFromExif({ ...seoul, exif_json: '{"DateTimeOriginal": 1e999}' })).toBe(false);
    expect(takenAtFromExif({ ...seoul, exif_json: 7 })).toBe(false);
    expect(takenAtFromExif({ exif_json: JSON.stringify({ DateTimeOriginal: "2024:10:02 14:30:00" }) })).toBe(false);
  });

  it("EXIF를 읽지 않은 행일 때, 값은 모름(undefined)이어야 한다", () => {
    expect(takenAtFromExif({ ...seoul })).toBeUndefined();
  });

  it("사진의 CreationDate, CreateDate만 맞을 때, 스크립트가 보지 않은 칸이라 거짓이어야 한다", () => {
    expect(takenAtFromExif(exif({ CreationDate: "2024:10:02 14:30:00+09:00", CreateDate: "2024:10:02 05:30:00Z" }))).toBe(false);
  });

  describe("영상", () => {
    it("QuickTime CreationDate가 맞을 때, 값은 참이어야 한다", () => {
      expect(takenAtFromExif(video({ CreationDate: "2024:10:02 14:30:00+09:00" }))).toBe(true);
      expect(takenAtFromExif(video({ CreationDate: "2024:10:02 14:30:00" }))).toBe(true);
    });

    it("시차가 붙은 CreateDate가 맞을 때, 값은 참이어야 한다", () => {
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 05:30:00Z" }))).toBe(true);
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 14:30:00+09:00" }))).toBe(true);
    });

    it("시차 없는 CreateDate일 때, UTC로 읽든 현지 시각으로 읽든 애플이든 아니든 거짓이어야 한다", () => {
      // 애플이 아닌 카메라, tz_offset 0. 스크립트는 quicktime_camera로 남겼다.
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 05:30:00", Make: "Sony" }, { tz_offset: 0 }))).toBe(false);
      // 애플 영상인데 이름과 CreateDate가 같고 파일의 시간대를 몰랐다. 스크립트는 quicktime_camera로 남겼다.
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 05:30:00", Make: "Apple" }))).toBe(false);
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 14:30:00", Make: "Sony" }))).toBe(false);
    });
  });
});

/**
 * 올리기 스크립트(`chooseTakenAt`)가 고른 찍은 때를 서버 판정에 그대로 넣는다. 두 규칙이 어긋나면 여기서 잡힌다.
 * 마지막 값은 서버가 내야 할 값이다. 참은 EXIF, QuickTime 시각이 근거일 때만이고, 그 밖의 출처는 모두 거짓이어야 한다.
 */
describe("스크립트와 같은 입력 표", () => {
  const base: DateInputs = {
    isVideo: false, exifOriginal: null, quicktimeLocal: null, quicktimeUtc: null, appleDevice: true, takeoutSeconds: null,
    fileName: "IMG_0001.JPG", mtimeMs: Date.UTC(2025, 0, 5, 3, 0, 0), fileZone: null, pcZone: "Asia/Seoul", nowMs: Date.UTC(2026, 11, 29),
  };
  const seoulZone = { zone: "Asia/Seoul", source: "file" as const };
  /** 마지막 칸을 주면 올린 때(`imported_at`)가 훑은 때(`nowMs`)보다 그만큼(시간) 늦다. */
  const cases: [string, Partial<DateInputs>, boolean, number?][] = [
    ["EXIF, 파일의 시간대", { exifOriginal: "2024:10:02 14:30:00", fileZone: seoulZone }, true],
    ["EXIF, PC 시간대", { exifOriginal: "2024:10:02 14:30:00" }, true],
    ["EXIF, 음수 시차 PC", { exifOriginal: "2024:10:02 14:30:00", pcZone: "America/New_York" }, true],
    ["EXIF, 30분 단위 시간대", { exifOriginal: "2024:10:02 14:30:00", fileZone: { zone: "Asia/Kolkata", source: "gps" } }, true],
    ["EXIF, 시차 0", { exifOriginal: "2024:10:02 14:30:00", pcZone: "UTC" }, true],
    ["EXIF, +0900 모양", { exifOriginal: "2024:10:02 14:30:00+0900" }, true],
    ["EXIF, Z 모양", { exifOriginal: "2024:10:02 05:30:00Z" }, true],
    ["EXIF가 범위 밖 시차라 수정 시각", { exifOriginal: "2024:10:02 14:30:00+15:00" }, false],
    ["EXIF가 미래라 수정 시각", { exifOriginal: "2031:01:01 00:00:00" }, false],
    ["EXIF가 시작점이라 수정 시각(1970)", { exifOriginal: "1970:01:01 00:00:00", mtimeMs: 0, pcZone: "UTC" }, false],
    ["EXIF가 시작점이라 수정 시각(1904)", { exifOriginal: "1904:01:01 00:00:00", mtimeMs: Date.UTC(1904, 0, 1), pcZone: "UTC" }, false],
    ["EXIF가 미래라 수정 시각, 둘이 같음", { exifOriginal: "2031:01:01 09:00:00", mtimeMs: Date.UTC(2031, 0, 1) }, false],
    ["EXIF가 훑은 때와 올린 때 사이", { exifOriginal: "2026:12:29 12:00:00" }, true, 5],
    ["EXIF가 훑은 때 + 하루 안이지만 올린 때보다 뒤", { exifOriginal: "2026:12:29 19:00:00" }, false, 5],
    ["EXIF가 서울 시각으로 1970 시작점이라 수정 시각, 둘이 같음", { exifOriginal: "1970:01:01 00:00:00", mtimeMs: Date.UTC(1969, 11, 31, 15) }, false],
    ["EXIF가 1900년 전이라 수정 시각, 둘이 같음", { exifOriginal: "1899:12:31 00:00:00", mtimeMs: Date.UTC(1899, 11, 31), pcZone: "UTC" }, false],
    ["파일 이름", { fileName: "IMG_20241002_143000.jpg" }, false],
    ["파일 이름과 같은 EXIF", { fileName: "IMG_20241002_143000.jpg", exifOriginal: "2024:10:02 14:30:00" }, true],
    ["테이크아웃", { takeoutSeconds: Date.UTC(2024, 9, 2, 5, 30) / 1000 }, false],
    ["수정 시각", {}, false],
    ["영상 CreationDate, 시차 붙음", { isVideo: true, quicktimeLocal: "2024:10:02 14:30:00+09:00" }, true],
    ["영상 CreationDate, 시차 없음", { isVideo: true, quicktimeLocal: "2024:10:02 14:30:00", fileZone: seoulZone }, true],
    ["영상 애플 CreateDate, 시차 없음(UTC로 읽음)", { isVideo: true, quicktimeUtc: "2024:10:02 05:30:00", fileName: "IMG_0001.MOV" }, false],
    ["영상 다른 카메라 CreateDate, 시차 0", { isVideo: true, quicktimeUtc: "2024:10:02 05:30:00", appleDevice: false, pcZone: "UTC" }, false],
    ["영상 다른 카메라 CreateDate, 시차 있음", { isVideo: true, quicktimeUtc: "2024:10:02 05:30:00", appleDevice: false }, false],
    ["영상 파일 이름", { isVideo: true, fileName: "VID_20241002_143000.mp4" }, false],
    ["영상 수정 시각", { isVideo: true, fileName: "IMG_0001.MOV" }, false],
    [
      "영상 애플, 이름과 CreateDate가 같고 시간대 모름",
      { isVideo: true, quicktimeUtc: "2024:10:02 14:30:00", fileName: "VID_20241002_143000.mp4" },
      false,
    ],
    [
      "영상 카메라, 이름과 같고 시간대 앎(현지 시각으로 읽음)",
      { isVideo: true, quicktimeUtc: "2024:10:02 14:30:00", appleDevice: false, fileName: "VID_20241002_143000.mp4", fileZone: seoulZone },
      false,
    ],
    ["영상 CreateDate, Z 모양", { isVideo: true, quicktimeUtc: "2024:10:02 05:30:00Z" }, true],
  ];

  it.each(cases)("%s", (_, overrides, expected, importedLaterHours = 0) => {
    const input = { ...base, ...overrides };
    const taken = chooseTakenAt(input);
    const row = {
      taken_at_original: taken.takenAtOriginal,
      tz_offset: taken.tzOffset,
      mime: input.isVideo ? "video/quicktime" : "image/jpeg",
      imported_at: new Date(input.nowMs + importedLaterHours * 3_600_000).toISOString(),
      exif_json: JSON.stringify({
        DateTimeOriginal: input.exifOriginal ?? undefined,
        CreationDate: input.quicktimeLocal ?? undefined,
        CreateDate: input.quicktimeUtc ?? undefined,
        Make: input.appleDevice ? "Apple" : "Sony",
      }),
    };
    const actual = takenAtFromExif(row);
    expect(actual, `스크립트의 출처 ${taken.takenAtSource}`).toBe(expected);
    if (actual) expect(["exif", "quicktime", "quicktime_utc"]).toContain(taken.takenAtSource);
  });
});

describe("목록의 taken_at_from_exif", () => {
  const server = useServer();
  const setExif = async (id: string, text: string) =>
    (await server.env()).DB.prepare("UPDATE photos SET exif_json = ? WHERE id = ?").bind(text, id).run();

  it("EXIF가 깨졌거나 모양이 다르거나 아주 깊을 때, 목록은 실패하지 않고 그 사진만 거짓이어야 한다", async () => {
    const broken = {
      "photo-02": "{",
      "photo-03": "[1]",
      "photo-06": '{"DateTimeOriginal": 5}',
      "photo-07": '{"DateTimeOriginal": "2026:12:14 15:31:00"}',
      "photo-09": `${'{"a":'.repeat(3_000)}1${"}".repeat(3_000)}`,
      "photo-10": '{"DateTimeOriginal": 1e999, "CreationDate": 1e999}',
    };
    for (const [id, text] of Object.entries(broken)) await setExif(id, text);

    const pages = await server.readAll("/photos");
    const byId = new Map(pages.pages.flat().map((photo) => [photo.id, photo]));

    expect(pages.status).toBe(200);
    for (const id of Object.keys(broken)) expect(byId.get(id)!.taken_at_from_exif, id).toBe(false);
    expect(byId.get("photo-08")!.taken_at_from_exif).toBe(true);
    expect(byId.get("photo-05")!.taken_at_from_exif).toBe(false);
    expect([...byId.values()].every((photo) => !("exif_dates" in photo) && !("exif_json" in photo))).toBe(true);
    // 한 장 읽기는 원문을 JS에서 풀어도 던지지 않는다.
    for (const id of Object.keys(broken)) {
      const { status, body } = await server.request("GET", `/photos/${id}`);
      expect([status, body.taken_at_from_exif], id).toEqual([200, false]);
    }
  });

  it("폴더 목록과 휴지통 목록을 읽을 때, 사진마다 같은 규칙의 값이 있어야 한다", async () => {
    const { body: photo } = await server.request("GET", "/photos/photo-08");
    const { body: folder } = await server.request("GET", `/folders/${photo.folder_id}/photos`);
    const inFolder = folder.items as Record<string, unknown>[];
    expect(inFolder.every((item) => typeof item.taken_at_from_exif === "boolean")).toBe(true);
    expect(inFolder.find((item) => item.id === "photo-08")?.taken_at_from_exif).toBe(true);

    await server.request("POST", "/photos/trash", { photo_ids: ["photo-08"] });
    const { body: trash } = await server.request("GET", "/photos/trash");
    expect((trash.items as Record<string, unknown>[]).find((item) => item.id === "photo-08")?.taken_at_from_exif).toBe(true);
  });

  it("사진을 바꾼 응답과 바뀐 사진을 받을 때(GET /sync), 사진마다 값이 있어야 한다", async () => {
    const { body: first } = await server.request("GET", "/sync");
    const patched = await server.request("PATCH", "/photos", {
      change_id: crypto.randomUUID(),
      confirmed_count: 2,
      photos: [{ id: "photo-08", set: { favorite: true } }, { id: "photo-05", set: { favorite: true } }],
    });
    expect(patched.status, JSON.stringify(patched.body)).toBe(200);
    const fromPatch = Object.fromEntries((patched.body.photos as Record<string, unknown>[]).map((item) => [item.id, item.taken_at_from_exif]));
    expect(fromPatch).toEqual({ "photo-05": false, "photo-08": true });

    const { status, body } = await server.request("GET", `/sync?${new URLSearchParams({ since: first.token })}`);
    expect(status).toBe(200);
    const fromSync = Object.fromEntries((body.photos as Record<string, unknown>[]).map((item) => [item.id, item.taken_at_from_exif]));
    expect(fromSync).toEqual({ "photo-05": false, "photo-08": true });
  });

  it("소유자가 날짜를 고친 사진일 때, 값은 taken_at_original만 말해 고친 뒤에도 그대로여야 한다", async () => {
    const patched = await server.request("PATCH", "/photos", {
      change_id: crypto.randomUUID(),
      photos: [{ id: "photo-08", set: { taken_at_override: "2020-01-01T00:00:00Z" } }],
    });
    expect(patched.status, JSON.stringify(patched.body)).toBe(200);
    const { body } = await server.request("GET", "/photos/photo-08");
    expect([body.taken_at_override, body.taken_at_from_exif]).toEqual(["2020-01-01T00:00:00Z", true]);
  });

  it("사진 한 장을 읽을 때, EXIF 원문과 함께 같은 규칙의 값이 있어야 한다", async () => {
    const { body } = await server.request("GET", "/photos/photo-08");

    expect(body.taken_at_from_exif).toBe(true);
    expect(typeof body.exif_json).toBe("string");
  });
});
