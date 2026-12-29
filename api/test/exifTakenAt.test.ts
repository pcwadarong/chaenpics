import { describe, expect, it } from "vitest";
import { takenAtFromExif } from "../src/exifTakenAt.ts";
import { useServer } from "./server.ts";

/** 서울(+9시간)에서 2024-10-02 14:30:00에 찍은 사진. */
const seoul = { taken_at_original: "2024-10-02T05:30:00Z", tz_offset: 540, mime: "image/jpeg" };
const exif = (tags: Record<string, unknown>) => ({ ...seoul, exif_json: JSON.stringify(tags) });

describe("takenAtFromExif", () => {
  it("시차가 없는 DateTimeOriginal을 찍은 곳의 시각으로 읽어 taken_at_original과 같을 때, 값은 참이어야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00" }))).toBe(true);
  });

  it("DateTimeOriginal에 시차가 붙어 있을 때, tz_offset이 아니라 그 시차로 읽어 견줘야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 06:30:00+01:00" }))).toBe(true);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00+01:00" }))).toBe(false);
  });

  it("소수 초가 붙은 DateTimeOriginal일 때, 초까지만 견줘야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:30:00.512" }))).toBe(true);
  });

  it("EXIF에 시각이 있어도 taken_at_original과 다를 때(파일 수정 시각을 썼을 때), 값은 거짓이어야 한다", () => {
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2024:10:02 14:31:00" }))).toBe(false);
    expect(takenAtFromExif(exif({ DateTimeOriginal: "2031:01:01 00:00:00" }))).toBe(false);
  });

  it("자정 근처의 사진일 때, 날짜가 넘어가는 시차도 맞게 읽어야 한다", () => {
    const night = { taken_at_original: "2024-10-01T15:30:00Z", tz_offset: 540, mime: "image/heic" };
    expect(takenAtFromExif({ ...night, exif_json: JSON.stringify({ DateTimeOriginal: "2024:10:02 00:30:00" }) })).toBe(true);
    expect(takenAtFromExif({ ...night, exif_json: JSON.stringify({ DateTimeOriginal: "2024:10:01 00:30:00" }) })).toBe(false);
  });

  it("EXIF가 없거나 시각 칸이 없을 때, 값은 거짓이어야 한다", () => {
    expect(takenAtFromExif({ ...seoul, exif_json: null })).toBe(false);
    expect(takenAtFromExif(exif({ Make: "Apple" }))).toBe(false);
  });

  it("깨진 JSON이나 예상과 다른 모양일 때, 던지지 않고 거짓이어야 한다", () => {
    for (const broken of ["{", "", "[1,2]", '"2024:10:02 14:30:00"', "null", "42"]) {
      expect(takenAtFromExif({ ...seoul, exif_json: broken }), broken).toBe(false);
    }
    for (const value of [5, null, ["2024:10:02 14:30:00"], { a: 1 }, "0000:00:00 00:00:00", "2024:02:30 14:30:00", "어제"]) {
      expect(takenAtFromExif(exif({ DateTimeOriginal: value })), JSON.stringify(value)).toBe(false);
    }
    expect(takenAtFromExif({ ...seoul, exif_json: 7 })).toBe(false);
    expect(takenAtFromExif({ exif_json: JSON.stringify({ DateTimeOriginal: "2024:10:02 14:30:00" }) })).toBe(false);
  });

  it("EXIF를 읽지 않은 행일 때, 값은 모름(undefined)이어야 한다", () => {
    expect(takenAtFromExif({ ...seoul })).toBeUndefined();
  });

  it("사진의 CreationDate, CreateDate만 맞을 때, 스크립트가 보지 않은 칸이라 거짓이어야 한다", () => {
    expect(takenAtFromExif(exif({ CreationDate: "2024:10:02 14:30:00+09:00", CreateDate: "2024:10:02 05:30:00", Make: "Apple" }))).toBe(false);
  });

  describe("영상", () => {
    const video = (tags: Record<string, unknown>) => ({ ...exif(tags), mime: "video/quicktime" });

    it("시차가 붙은 QuickTime CreationDate가 맞을 때, 값은 참이어야 한다", () => {
      expect(takenAtFromExif(video({ CreationDate: "2024:10:02 14:30:00+09:00" }))).toBe(true);
    });

    it("애플 기기의 시차 없는 CreateDate를 UTC로 읽어 맞을 때, 값은 참이어야 한다", () => {
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 05:30:00", Make: "Apple" }))).toBe(true);
    });

    it("애플이 아닌 카메라의 CreateDate를 UTC로 읽어야만 맞을 때, 몇 시간 틀릴 수 있어 거짓이어야 한다", () => {
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 05:30:00", Make: "Sony" }))).toBe(false);
    });

    it("카메라가 CreateDate에 현지 시각을 적었고 스크립트가 그렇게 읽었을 때, 값은 참이어야 한다", () => {
      expect(takenAtFromExif(video({ CreateDate: "2024:10:02 14:30:00", Make: "Sony" }))).toBe(true);
    });
  });
});

describe("목록의 taken_at_from_exif", () => {
  const server = useServer();

  it("EXIF가 깨졌거나 모양이 다른 사진이 섞여 있을 때, 목록은 실패하지 않고 그 사진만 거짓이어야 한다", async () => {
    const { DB } = await server.env();
    const broken = { "photo-02": "{", "photo-03": "[1]", "photo-06": '{"DateTimeOriginal": 5}', "photo-07": '{"DateTimeOriginal": "2026:12:14 15:31:00"}' };
    for (const [id, text] of Object.entries(broken)) await DB.prepare("UPDATE photos SET exif_json = ? WHERE id = ?").bind(text, id).run();

    const pages = await server.readAll("/photos");
    const byId = new Map(pages.pages.flat().map((photo) => [photo.id, photo]));

    expect(pages.status).toBe(200);
    for (const id of Object.keys(broken)) expect(byId.get(id)!.taken_at_from_exif, id).toBe(false);
    expect(byId.get("photo-08")!.taken_at_from_exif).toBe(true);
    expect(byId.get("photo-05")!.taken_at_from_exif).toBe(false);
    expect([...byId.values()].every((photo) => !("exif_dates" in photo) && !("exif_json" in photo))).toBe(true);
  });

  it("바뀐 사진을 받을 때(GET /sync), 사진마다 taken_at_from_exif가 있어야 한다", async () => {
    const { body: first } = await server.request("GET", "/sync");
    const patched = await server.request("PATCH", "/photos", { change_id: crypto.randomUUID(), confirmed_count: 2, photos: [{ id: "photo-08", set: { favorite: true } }, { id: "photo-05", set: { favorite: true } }] });
    expect(patched.status, JSON.stringify(patched.body)).toBe(200);
    const { status, body } = await server.request("GET", `/sync?${new URLSearchParams({ since: first.token })}`);

    expect(status).toBe(200);
    const fromExif = Object.fromEntries((body.photos as Record<string, unknown>[]).map((photo) => [photo.id, photo.taken_at_from_exif]));
    expect(fromExif).toEqual({ "photo-05": false, "photo-08": true });
  });

  it("사진 한 장을 읽을 때, EXIF 원문과 함께 같은 규칙의 값이 있어야 한다", async () => {
    const { body } = await server.request("GET", "/photos/photo-08");

    expect(body.taken_at_from_exif).toBe(true);
    expect(typeof body.exif_json).toBe("string");
  });
});
