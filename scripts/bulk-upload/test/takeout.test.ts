import path from "node:path";
import { describe, expect, it } from "vitest";
import { indexTakeout, parseTakeout } from "../src/takeout.ts";
import { fakeSource, jpeg, ROOT } from "./fakeSource.ts";

const p = path.win32;
const json = (value: unknown) => new TextEncoder().encode(JSON.stringify(value));
const takeout = (title: string, seconds: string, geo = { latitude: 0, longitude: 0 }) =>
  json({ title, photoTakenTime: { timestamp: seconds, formatted: "무시" }, geoData: { ...geo, altitude: 0 } });
const at = (relative: string) => p.join(ROOT, relative);

describe("테이크아웃 JSON 한 개", () => {
  it("title, 찍은 때, 위치를 읽고 0,0은 위치 없음이다", () => {
    expect(parseTakeout(JSON.stringify({ title: "IMG.jpg", photoTakenTime: { timestamp: "1700000000" }, geoData: { latitude: 0, longitude: 0 } }))).toEqual({
      title: "IMG.jpg",
      value: { takenSeconds: 1700000000, location: null },
    });
    expect(
      parseTakeout(JSON.stringify({ title: "IMG.jpg", geoData: { latitude: 0, longitude: 0 }, geoDataExif: { latitude: -33.9, longitude: 151.2 } }))?.value,
    ).toEqual({ takenSeconds: null, location: { lat: -33.9, lng: 151.2 } });
  });

  it("테이크아웃 모양이 아니면 쓰지 않는다", () => {
    expect(parseTakeout("{")).toBeNull();
    expect(parseTakeout(JSON.stringify({ title: "IMG.jpg" }))).toBeNull();
    expect(parseTakeout(JSON.stringify({ photoTakenTime: { timestamp: "1" } }))).toBeNull();
    expect(parseTakeout(JSON.stringify({ title: "a.jpg", geoData: { latitude: 91, longitude: 0 } }))).toBeNull();
  });
});

describe("같은 폴더의 사진과 맞추기", () => {
  it("JSON 파일 이름이 아니라 안의 title로 맞춘다. 대소문자와 자모 풀림은 가리지 않는다", async () => {
    const tree = {
      "앨범\\IMG_0001.HEIC": jpeg("1"),
      "앨범\\IMG_0001.HEIC.supplemental-metad.json": takeout("IMG_0001.HEIC", "1700000000", { latitude: 37.5, longitude: 127 }),
      "앨범\\제주.jpg": jpeg("2"),
      "앨범\\아무 이름.json": takeout("제주.JPG".normalize("NFD"), "1600000000"),
      "다른 폴더\\IMG_0001.HEIC": jpeg("3"),
    };
    const index = await indexTakeout(
      p,
      fakeSource(tree),
      [at("앨범\\IMG_0001.HEIC.supplemental-metad.json"), at("앨범\\아무 이름.json")],
      [at("앨범\\IMG_0001.HEIC"), at("앨범\\제주.jpg"), at("다른 폴더\\IMG_0001.HEIC")],
    );
    expect(index.takeoutFiles).toBe(2);
    expect(index.matched.get(at("앨범\\IMG_0001.HEIC"))).toEqual({ takenSeconds: 1700000000, location: { lat: 37.5, lng: 127 } });
    expect(index.matched.get(at("앨범\\제주.jpg"))?.takenSeconds).toBe(1600000000);
    // 다른 폴더의 같은 이름에는 붙지 않는다.
    expect(index.matched.has(at("다른 폴더\\IMG_0001.HEIC"))).toBe(false);
    expect(index.ambiguous).toEqual([]);
  });

  it("IMG(1).jpg ↔ IMG.jpg(1).json처럼 같은 title이 여럿이고 값이 다르면 쓰지 않고 남긴다", async () => {
    const tree = {
      "IMG.jpg": jpeg("a"),
      "IMG(1).jpg": jpeg("b"),
      "IMG.jpg.json": takeout("IMG.jpg", "1700000000"),
      "IMG.jpg(1).json": takeout("IMG.jpg", "1700009999"),
    };
    const index = await indexTakeout(p, fakeSource(tree), [at("IMG.jpg.json"), at("IMG.jpg(1).json")], [at("IMG.jpg"), at("IMG(1).jpg")]);
    expect(index.matched.size).toBe(0);
    expect(index.ambiguous).toEqual([at("IMG.jpg")]);
  });

  it("같은 title이 여럿이어도 값이 같으면 분명하다(ZIP 여러 개에 같은 JSON)", async () => {
    const tree = { "a.jpg": jpeg("a"), "a.jpg.json": takeout("a.jpg", "1700000000"), "a.jpg(1).json": takeout("a.jpg", "1700000000") };
    const index = await indexTakeout(p, fakeSource(tree), [at("a.jpg.json"), at("a.jpg(1).json")], [at("a.jpg")]);
    expect(index.matched.get(at("a.jpg"))?.takenSeconds).toBe(1700000000);
  });

  it("한 title에 맞는 사진이 둘(자모가 풀린 이름과 붙은 이름)이면 분명하지 않다", async () => {
    const nfc = "제주.jpg";
    const nfd = nfc.normalize("NFD");
    const tree = { [nfc]: jpeg("a"), [nfd]: jpeg("b"), "x.json": takeout(nfc, "1700000000") };
    const index = await indexTakeout(p, fakeSource(tree), [at("x.json")], [at(nfc), at(nfd)]);
    expect(index.matched.size).toBe(0);
    expect(index.ambiguous.sort()).toEqual([at(nfc), at(nfd)].sort());
  });

  it("읽지 못하거나 깨진 JSON, 너무 큰 JSON은 없는 것처럼 넘어간다", async () => {
    const tree = { "a.jpg": jpeg("a"), "깨짐.json": new TextEncoder().encode("{"), "큼.json": { size: 2 * 1024 * 1024 } };
    const index = await indexTakeout(p, fakeSource(tree), [at("깨짐.json"), at("큼.json"), at("없음.json")], [at("a.jpg")]);
    expect(index).toEqual({ matched: new Map(), ambiguous: [], takeoutFiles: 0 });
  });
});
