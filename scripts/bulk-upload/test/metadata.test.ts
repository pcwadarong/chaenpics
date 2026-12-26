/**
 * 계획 → 사진 기록. exiftool과 ffprobe 대신 읽은 값을 돌려주는 가짜로, 짝과 같은 사진, 못 읽은 파일이 어디로 가는지 본다.
 * 실제 exiftool, ffprobe로 읽는 것은 `exiftool.test.ts`.
 */
import path from "node:path";
import { describe, expect, it } from "vitest";
import type { ExifReader, Tags } from "../src/exiftool.ts";
import { bundleIdOf, describePlan, exifJson, MAX_EXIF_JSON_BYTES, photoSize } from "../src/metadata.ts";
import { makePlan, type Outcome, type Plan } from "../src/plan.ts";
import { filesCsv, summarize } from "../src/report.ts";
import { fakeSource, type FakeNode, heic, jpeg, ROOT } from "./fakeSource.ts";

const p = path.win32;
const mov = (tag: string) => new Uint8Array([0, 0, 0, 0x18, ...new TextEncoder().encode(`ftypqt  ${tag}`)]);
const cr2 = (tag: string) => new Uint8Array([0x49, 0x49, 0x2a, 0x00, ...new TextEncoder().encode(tag)]);

/** 파일 이름(마지막 칸)이나 맨 위 폴더부터의 경로 → 읽은 태그. `"fail"`이면 못 읽음. */
type TagTable = Record<string, Record<string, unknown> | "fail">;

function fakeExif(table: TagTable): ExifReader & { asked: string[] } {
  const asked: string[] = [];
  return {
    asked,
    async read(file) {
      asked.push(file);
      // 폴더까지 적은 이름이 있으면 그것을 먼저 본다. 같은 이름의 파일 하나만 못 읽게 할 때 쓴다.
      const tags = table[p.relative(ROOT, file)] ?? table[p.basename(file)];
      if (tags === undefined) return { ImageWidth: 40, ImageHeight: 30 } as Tags;
      if (tags === "fail") throw new Error("멈췄어요");
      return tags as Tags;
    },
    // 사진 정보 읽기는 썸네일 재료를 쓰지 않는다.
    parts: async () => ({}),
    version: async () => "13.69",
    close: async () => {},
    pids: () => [],
  };
}

async function described(tree: Record<string, FakeNode>, table: TagTable, probe = async () => ({ width: 1920, height: 1080, durationMs: 2500 })) {
  const source = fakeSource(tree);
  const plan = await makePlan(ROOT, { path: p, source });
  const exif = fakeExif(table);
  const result = await describePlan(plan, { path: p, source, exif, probe, pcZone: "Asia/Seoul", now: () => Date.UTC(2026, 11, 26) });
  return { plan: result, exif };
}
const at = (plan: Plan, relative: string): Outcome => {
  const found = plan.outcomes.find((o) => o.path === p.join(ROOT, relative));
  if (found === undefined) throw new Error(`결과 없음: ${relative}`);
  return found;
};
const uploadOf = (plan: Plan, relative: string) => {
  const outcome = at(plan, relative);
  if (outcome.status !== "upload" || outcome.meta === undefined) throw new Error(`올림이 아님: ${relative} ${outcome.status}`);
  return outcome;
};

const live = (id: string) => ({ ImageWidth: 4032, ImageHeight: 3024, ContentIdentifier: id, DateTimeOriginal: "2024:10:02 14:30:00+09:00" });
const liveVideo = (id: string) => ({ ContentIdentifier: id, CreationDate: "2024:10:02 14:30:00+09:00" });

describe("한 장의 기록", () => {
  it("앱의 newPhoto와 같은 칸을 채운다", async () => {
    const { plan } = await described(
      { "여행\\IMG_1.JPG": jpeg("1") },
      {
        "IMG_1.JPG": {
          SourceFile: "D:/사진/여행/IMG_1.JPG",
          Directory: "D:/사진/여행",
          ImageWidth: 4000,
          ImageHeight: 3000,
          Orientation: 6,
          DateTimeOriginal: "2024:07:02 14:30:00",
          GPSLatitude: -33.86,
          GPSLongitude: 151.21,
          tz: "Australia/Sydney",
          tzSource: "GPSLatitude/GPSLongitude",
          Make: "Apple",
        },
      },
    );
    const { meta } = uploadOf(plan, "여행\\IMG_1.JPG");
    expect(meta!.fields).toMatchObject({
      file_name: "IMG_1.JPG",
      mime: "image/jpeg",
      width: 3000,
      height: 4000,
      duration_ms: null,
      kind: "photo",
      taken_at_original: "2024-07-02T04:30:00Z",
      tz_offset: 600,
      lat: -33.86,
      lng: 151.21,
      source: "photo_library",
      source_asset_id: null,
    });
    expect(meta).toMatchObject({ takenAtSource: "exif", tzSource: "gps", locationSource: "file" });
    // PC의 경로는 서버에 보내지 않는다.
    expect(meta!.fields.exif_json).not.toContain("사진");
    expect(JSON.parse(meta!.fields.exif_json!)).toMatchObject({ Make: "Apple", Orientation: 6 });
  });

  it("영상은 ffprobe의 돌린 뒤 크기와 길이, 이름으로 화면 기록과 스크린샷", async () => {
    const { plan } = await described(
      { "RPReplay_Final1.MOV": mov("r"), "a.MOV": mov("a"), "Screenshot_2024-10-02-14-30-00.png": jpeg("s"), "b.jpg": jpeg("b") },
      { "b.jpg": { ImageWidth: 10, ImageHeight: 10, UserComment: "Screenshot" } },
      async () => ({ width: 1080, height: 1920, durationMs: 1234 }),
    );
    expect(uploadOf(plan, "a.MOV").meta!.fields).toMatchObject({ kind: "video", width: 1080, height: 1920, duration_ms: 1234 });
    expect(uploadOf(plan, "RPReplay_Final1.MOV").meta!.fields.kind).toBe("screen_recording");
    expect(uploadOf(plan, "Screenshot_2024-10-02-14-30-00.png").meta!.fields).toMatchObject({
      kind: "screenshot",
      taken_at_original: "2024-10-02T05:30:00Z",
    });
    expect(uploadOf(plan, "Screenshot_2024-10-02-14-30-00.png").meta!.takenAtSource).toBe("file_name");
    expect(uploadOf(plan, "b.jpg").meta!.fields.kind).toBe("screenshot");
  });

  it("애플 기기가 아닌 영상의 CreateDate는 카메라 영상으로 따로 세고 목록을 남긴다", async () => {
    const { plan } = await described(
      { "MVI_0001.MOV": mov("c"), "IMG_0002.MOV": mov("i"), "VID_20241002_143000.MOV": mov("n") },
      {
        "MVI_0001.MOV": { CreateDate: "2024:10:02 14:30:00", Make: "Canon" },
        "IMG_0002.MOV": { CreateDate: "2024:10:02 05:30:00", Make: "Apple" },
        "VID_20241002_143000.MOV": { CreateDate: "2024:10:02 14:30:00", tz: "Asia/Seoul", tzSource: "GPSLatitude/GPSLongitude" },
      },
    );
    expect(uploadOf(plan, "MVI_0001.MOV").meta!.takenAtSource).toBe("quicktime_camera");
    expect(uploadOf(plan, "IMG_0002.MOV").meta!.takenAtSource).toBe("quicktime_utc");
    expect(uploadOf(plan, "VID_20241002_143000.MOV").meta).toMatchObject({ takenAtSource: "quicktime_wall", fields: { taken_at_original: "2024-10-02T05:30:00Z" } });
    expect(plan.metadata!.cameraVideos).toEqual([p.join(ROOT, "MVI_0001.MOV")]);
    expect(summarize(plan)).toContain("!! 카메라 영상, 시각이 몇 시간 틀릴 수 있어요 1개");
    expect(filesCsv(plan)).toContain("카메라 영상 QuickTime(UTC로 봄)");
  });

  it("테이크아웃 JSON은 파일에 날짜, 위치가 없을 때만 쓴다", async () => {
    const takeout = (title: string) =>
      new TextEncoder().encode(JSON.stringify({ title, photoTakenTime: { timestamp: "1700000000" }, geoData: { latitude: 35.1, longitude: 129 } }));
    const { plan } = await described(
      { "a.jpg": jpeg("a"), "a.jpg.json": takeout("a.jpg"), "b.jpg": jpeg("b"), "b.jpg.json": takeout("b.jpg") },
      { "b.jpg": { ImageWidth: 1, ImageHeight: 1, DateTimeOriginal: "2020:01:01 00:00:00+09:00", GPSLatitude: 37.5, GPSLongitude: 127 } },
    );
    expect(uploadOf(plan, "a.jpg").meta).toMatchObject({
      fields: { taken_at_original: "2023-11-14T22:13:20Z", lat: 35.1, lng: 129 },
      takenAtSource: "takeout",
      locationSource: "takeout",
    });
    expect(uploadOf(plan, "b.jpg").meta).toMatchObject({ fields: { lat: 37.5 }, takenAtSource: "exif", locationSource: "file" });
    expect(plan.metadata!.takeoutFiles).toBe(2);
  });

  it("확장자가 없거나 형식과 맞지 않으면 형식의 확장자로 바꾸고 보고에 남긴다(서버가 저장 키를 확장자로 정함)", async () => {
    const { plan } = await described(
      { "사진": jpeg("x"), "IMG_1.jpg_original": jpeg("o"), "photo.사진": jpeg("k"), "a.png": jpeg("p"), "b.JPEG": jpeg("b"), "c.MOV": mov("c") },
      {},
    );
    const name = (relative: string) => uploadOf(plan, relative).meta!.fields.file_name;
    expect(name("사진")).toBe("사진.jpg");
    // 웹 올리기와 같이 마지막 점 뒤를 바꾼다.
    expect(name("IMG_1.jpg_original")).toBe("IMG_1.jpg");
    expect(name("photo.사진")).toBe("photo.jpg");
    expect(name("a.png")).toBe("a.jpg");
    // 같은 형식의 다른 이름이나 대문자는 그대로 둔다.
    expect(name("b.JPEG")).toBe("b.JPEG");
    expect(name("c.MOV")).toBe("c.MOV");
    expect([...plan.metadata!.renamed].sort()).toEqual(["사진", "IMG_1.jpg_original", "photo.사진", "a.png"].map((n) => p.join(ROOT, n)).sort());
    expect(summarize(plan)).toContain("확장자를 형식에 맞게 바꿔 올림 (파일 CSV의 \"올릴 이름\" 칸) 4개");
    expect(filesCsv(plan)).toContain(`${p.join(ROOT, "IMG_1.jpg_original")},`);
    expect(filesCsv(plan)).toMatch(/,IMG_1\.jpg\r\n/);
  });
});

describe("라이브 포토", () => {
  it("영상은 사진에 붙어 한 장이 되고, 영상 줄은 라이브 영상으로 따로 남는다", async () => {
    const { plan } = await described(
      { "여행\\IMG_1.HEIC": heic("h"), "여행\\IMG_1.MOV": mov("m") },
      { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("A") },
    );
    const photo = uploadOf(plan, "여행\\IMG_1.HEIC");
    const video = at(plan, "여행\\IMG_1.MOV");
    expect(photo.meta!.fields.kind).toBe("live");
    expect(video).toMatchObject({ status: "live_video", photoPath: p.join(ROOT, "여행\\IMG_1.HEIC") });
    if (video.status !== "live_video") throw new Error("라이브 영상이 아님");
    expect(photo.meta!.fields.live_video).toEqual({ sha256: video.sha256, bytes: video.size, md5: video.md5 });
    expect(summarize(plan)).toContain("합계: 훑은 항목 2개 = 올림 1 + 라이브 영상 1 + 같은 사진 0");
    // 크기에는 함께 올라가는 영상도 넣는다.
    expect(photo.size + video.size).toBeGreaterThan(photo.size);
    expect(summarize(plan)).toContain(`올릴 것        1개  ${((photo.size + video.size) / 1024 ** 2).toFixed(1)}MB   (사진 1 · 영상 0, 크기는 라이브 영상 1개 포함)`);
    expect(filesCsv(plan)).toContain(`라이브 영상: ${p.join(ROOT, "여행\\IMG_1.MOV")}`);
  });

  it("HEIC만 있는 첫 폴더와 HEIC+MOV가 있는 둘째 폴더: 영상이 사진을 따라 첫 폴더로 간다", async () => {
    const { plan } = await described(
      { "가\\IMG_1.HEIC": heic("h"), "나\\IMG_1.HEIC": heic("h"), "나\\IMG_1.MOV": mov("m") },
      { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("A") },
    );
    const photo = uploadOf(plan, "가\\IMG_1.HEIC");
    expect(photo.folder).toEqual(["가"]);
    expect(photo.meta!.fields.kind).toBe("live");
    expect(at(plan, "나\\IMG_1.HEIC")).toMatchObject({ status: "duplicate", keptPath: p.join(ROOT, "가\\IMG_1.HEIC") });
    expect(at(plan, "나\\IMG_1.MOV")).toMatchObject({ status: "live_video", photoPath: p.join(ROOT, "가\\IMG_1.HEIC") });
    // 영상 하나만 "나" 폴더로 가는 일이 없다.
    expect(plan.outcomes.filter((o) => o.status === "upload").map((o) => o.path)).toEqual([p.join(ROOT, "가\\IMG_1.HEIC")]);
    expect(plan.folders.map((f) => f.names)).not.toContainEqual(["나"]);
  });

  it("이름만 같은 짝은 따로 올리고 수를 남긴다", async () => {
    const { plan } = await described({ "IMG_1.HEIC": heic("h"), "IMG_1.MOV": mov("m") }, { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("B") });
    expect(uploadOf(plan, "IMG_1.HEIC").meta!.fields.kind).toBe("photo");
    expect(uploadOf(plan, "IMG_1.MOV").meta!.fields.kind).toBe("video");
    expect(plan.metadata!.liveNameOnly).toEqual([p.join(ROOT, "IMG_1.MOV")]);
    expect(summarize(plan)).toContain("이름만 같은 사진+영상 (라이브로 묶지 않고 따로 올림) 1개");
  });

  it("짝 사진을 못 읽으면 영상이 조용히 빠지지 않고 함께 못 올림으로 남는다", async () => {
    const { plan } = await described(
      { "IMG_1.HEIC": heic("h"), "IMG_1.MOV": mov("m") },
      { "IMG_1.HEIC": { ContentIdentifier: "A" }, "IMG_1.MOV": liveVideo("A") },
    );
    expect(at(plan, "IMG_1.HEIC")).toMatchObject({ status: "rejected", reason: "사진의 크기를 읽지 못했어요" });
    expect(at(plan, "IMG_1.MOV")).toMatchObject({ status: "rejected", reason: expect.stringContaining("함께 미뤘어요") });
  });
});

describe("RAW 묶음", () => {
  const shot = { ImageWidth: 6000, ImageHeight: 4000, DateTimeOriginal: "2024:10:02 14:30:00", Make: "Canon", Model: "EOS R6", tz: "UTC+9", tzSource: "OffsetTimeOriginal" };

  it("두 장에 같은 묶음 번호와 pc: 사진 앱 id, RAW는 JPEG의 날짜, 크기, 위치를 쓴다", async () => {
    const { plan } = await described(
      { "IMG_1.CR2": cr2("r"), "IMG_1.JPG": jpeg("j") },
      { "IMG_1.JPG": { ...shot, Orientation: 8, GPSLatitude: 1.5, GPSLongitude: 2.5 }, "IMG_1.CR2": { ...shot, ImageSize: "6024x4020" } },
    );
    const picture = uploadOf(plan, "IMG_1.JPG");
    const raw = uploadOf(plan, "IMG_1.CR2");
    const id = bundleIdOf(picture.sha256, raw.sha256);
    expect(picture.meta!.fields).toMatchObject({ bundle_id: id, source_asset_id: `pc:${id}` });
    expect(raw.meta!.fields).toMatchObject({
      file_name: "IMG_1.CR2",
      mime: "image/x-canon-cr2",
      width: 4000,
      height: 6000,
      kind: "photo",
      lat: 1.5,
      lng: 2.5,
      taken_at_original: picture.meta!.fields.taken_at_original,
      tz_offset: 540,
      bundle_id: id,
      source_asset_id: `pc:${id}`,
    });
    expect(raw.meta!.fields).not.toHaveProperty("live_video");
    expect(summarize(plan)).toContain("RAW 묶음 1쌍은 RAW와 JPEG를 두 장으로 셈");
    // 다시 계획을 만들어도 같은 번호다.
    expect(bundleIdOf(picture.sha256, raw.sha256)).toBe(id);
  });

  it("JPEG가 다른 폴더의 같은 사진으로 가면 RAW도 그 폴더로 간다", async () => {
    const { plan } = await described(
      { "가\\IMG_1.JPG": jpeg("j"), "나\\IMG_1.JPG": jpeg("j"), "나\\IMG_1.CR2": cr2("r") },
      { "IMG_1.JPG": shot, "IMG_1.CR2": shot },
    );
    expect(uploadOf(plan, "가\\IMG_1.JPG").folder).toEqual(["가"]);
    expect(uploadOf(plan, "나\\IMG_1.CR2").folder).toEqual(["가"]);
    expect(plan.folders.map((f) => f.names)).toEqual([["가"]]);
  });

  it("짝 JPEG를 못 읽으면 RAW도 미룬다", async () => {
    const { plan } = await described({ "IMG_1.CR2": cr2("r"), "IMG_1.JPG": jpeg("j") }, { "IMG_1.JPG": { ...shot, ImageWidth: undefined }, "IMG_1.CR2": shot });
    expect(at(plan, "IMG_1.JPG").status).toBe("rejected");
    expect(at(plan, "IMG_1.CR2")).toMatchObject({ status: "rejected", reason: expect.stringContaining("함께 미뤘어요") });
  });
});

describe("못 읽은 파일", () => {
  it("한 파일이 멈춰도 그 파일만 못 올림이고, 같은 사진의 사본도 같이 남는다", async () => {
    const { plan, exif } = await described(
      { "가\\a.jpg": jpeg("a"), "나\\a.jpg": jpeg("a"), "b.jpg": jpeg("b") },
      { "a.jpg": "fail" },
    );
    expect(at(plan, "가\\a.jpg")).toMatchObject({ status: "rejected", reason: "사진 정보를 읽지 못했어요: 멈췄어요" });
    expect(at(plan, "나\\a.jpg")).toMatchObject({ status: "rejected", reason: expect.stringContaining("같은 사진") });
    expect(at(plan, "b.jpg").status).toBe("upload");
    // 같은 내용은 한 번만 읽는다.
    expect(exif.asked.filter((file) => file.endsWith("a.jpg"))).toHaveLength(1);
  });

  const PAIR_BLOCKED = "짝 파일을 못 읽어 함께 미뤘어요";
  const shot = { ImageWidth: 6000, ImageHeight: 4000, DateTimeOriginal: "2024:10:02 14:30:00", Make: "Canon", Model: "EOS R6" };

  it.each([
    ["JPEG", "IMG_1.JPG", "IMG_1.CR2"],
    ["CR2", "IMG_1.CR2", "IMG_1.JPG"],
  ])("RAW 짝 후보의 %s를 못 읽으면 나머지도 짝 파일을 못 읽어 미룬다", async (_, failed, other) => {
    const { plan } = await described({ "IMG_1.CR2": cr2("r"), "IMG_1.JPG": jpeg("j") }, { "IMG_1.JPG": shot, "IMG_1.CR2": shot, [failed]: "fail" });
    expect(at(plan, failed)).toMatchObject({ status: "rejected", reason: "사진 정보를 읽지 못했어요: 멈췄어요" });
    expect(at(plan, other)).toMatchObject({ status: "rejected", reason: PAIR_BLOCKED });
    expect(plan.metadata!.pairBlocked).toEqual([p.join(ROOT, other)]);
    expect(summarize(plan)).toContain("짝 파일을 못 읽어 함께 미룸 (못 올림에도 있음) 1개");
  });

  it.each([
    ["HEIC", "IMG_1.HEIC", "IMG_1.MOV"],
    ["MOV", "IMG_1.MOV", "IMG_1.HEIC"],
  ])("라이브 짝 후보의 %s를 못 읽으면 나머지도 미룬다", async (_, failed, other) => {
    const { plan } = await described({ "IMG_1.HEIC": heic("h"), "IMG_1.MOV": mov("m") }, { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("A"), [failed]: "fail" });
    expect(at(plan, failed).status).toBe("rejected");
    expect(at(plan, other)).toMatchObject({ status: "rejected", reason: PAIR_BLOCKED });
  });

  it("같은 내용의 사본이 다른 폴더에 있어도 함께 미루고, 그 사본과 짝인 다른 파일도 미룬다", async () => {
    const { plan } = await described(
      {
        "가\\IMG_1.HEIC": heic("h"),
        "나\\IMG_1.HEIC": heic("h"),
        "나\\IMG_1.MOV": mov("bad"),
        "다\\IMG_1.HEIC": heic("h"),
        "다\\IMG_1.MOV": mov("m2"),
        "다\\other.jpg": jpeg("o"),
      },
      { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("A"), "나\\IMG_1.MOV": "fail" },
    );
    // "가"의 HEIC는 혼자 있어도, 같은 내용이 "나"에서 못 읽은 MOV와 짝 후보라 함께 미룬다.
    expect(at(plan, "가\\IMG_1.HEIC")).toMatchObject({ status: "rejected", reason: PAIR_BLOCKED });
    expect(at(plan, "나\\IMG_1.MOV")).toMatchObject({ status: "rejected", reason: "사진 정보를 읽지 못했어요: 멈췄어요" });
    // 그 HEIC와 "다"에서 짝인 MOV도 HEIC 없이 영상만 올라가지 않게 미룬다.
    expect(at(plan, "다\\IMG_1.MOV")).toMatchObject({ status: "rejected", reason: PAIR_BLOCKED });
    expect(at(plan, "다\\other.jpg").status).toBe("upload");
    expect(plan.metadata!.pairBlocked).toHaveLength(4);
  });

  it("짝이 될 수 없는 같은 이름의 파일(PNG)을 못 읽으면 그 파일만 못 올림이고 라이브 짝은 그대로 묶는다", async () => {
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1]);
    const { plan } = await described(
      { "IMG_1.HEIC": heic("h"), "IMG_1.MOV": mov("m"), "IMG_1.PNG": png },
      { "IMG_1.HEIC": live("A"), "IMG_1.MOV": liveVideo("A"), "IMG_1.PNG": "fail" },
    );
    expect(at(plan, "IMG_1.PNG").status).toBe("rejected");
    expect(uploadOf(plan, "IMG_1.HEIC").meta!.fields.kind).toBe("live");
    expect(at(plan, "IMG_1.MOV").status).toBe("live_video");
    expect(plan.metadata!.pairBlocked).toEqual([]);
  });

  it("ffprobe가 실패한 영상은 못 올림", async () => {
    const { plan } = await described({ "a.mov": mov("a") }, {}, async () => {
      throw new Error("영상 정보를 읽다 멈췄어요(시간 초과)");
    });
    expect(at(plan, "a.mov")).toMatchObject({ status: "rejected", reason: "영상 정보를 읽다 멈췄어요(시간 초과)" });
  });
});

describe("사진 크기", () => {
  const heif = { format: "heif", mime: "image/heic", extension: "heic", kind: "photo" } as const;
  const jpg = { format: "jpeg", mime: "image/jpeg", extension: "jpg", kind: "photo" } as const;

  it("HEIC는 파일 안의 회전만 보고 EXIF 방향은 한 번 더 적용하지 않는다", () => {
    expect(photoSize({ ImageWidth: 4032, ImageHeight: 3024, Rotation: "Rotate 90 CW", Orientation: 6 }, heif)).toEqual({ width: 3024, height: 4032 });
    expect(photoSize({ ImageWidth: 4032, ImageHeight: 3024, Orientation: 6 }, heif)).toEqual({ width: 4032, height: 3024 });
  });

  it("JPEG는 EXIF 방향 5~8이면 가로세로를 바꾼다", () => {
    expect(photoSize({ ImageWidth: 40, ImageHeight: 30, Orientation: 5 }, jpg)).toEqual({ width: 30, height: 40 });
    expect(photoSize({ ImageWidth: 40, ImageHeight: 30, Orientation: 3 }, jpg)).toEqual({ width: 40, height: 30 });
    expect(photoSize({ ImageHeight: 30 }, jpg)).toBeNull();
  });
});

describe("exif_json", () => {
  it("8KB를 넘으면 긴 값부터 빼고, 바이너리와 PC 경로는 넣지 않는다", () => {
    const tags = {
      SourceFile: "C:/Users/나/사진/a.jpg",
      Directory: "C:/Users/나/사진",
      FileName: "a.jpg",
      Make: "Apple",
      ThumbnailImage: "(Binary data 5120 bytes, use -b option to extract)",
      Long: "가".repeat(5000),
      Medium: "x".repeat(4000),
      errors: [],
      zone: "Asia/Seoul",
      zoneSource: "GPSLatitude/GPSLongitude",
    } as unknown as Tags;
    const json = exifJson(tags)!;
    expect(Buffer.byteLength(json, "utf8")).toBeLessThanOrEqual(MAX_EXIF_JSON_BYTES);
    expect(JSON.parse(json)).toEqual({ Make: "Apple", Medium: "x".repeat(4000) });
    expect(exifJson({ SourceFile: "x" } as unknown as Tags)).toBeNull();
  });
});
