/**
 * 짝 찾기. 실제 아이폰 HEIC의 ContentIdentifier는 이 맥에서 만들 수 없어서(애플 제조사 정보 칸은 없으면 쓸 수 없다)
 * 읽은 값을 그대로 넣어 규칙만 본다. 실제 파일에서 읽히는지는 윈도우에서 소유자 사진으로 확인한다.
 */
import { describe, expect, it } from "vitest";
import { detectFormat, type DetectedFormat } from "../../../web/src/upload/format.ts";
import { findPairs, type PairCandidate } from "../src/pairs.ts";

const FORMAT: Record<string, DetectedFormat> = {
  heic: detectFormat(new Uint8Array([0, 0, 0, 0x18, ...new TextEncoder().encode("ftypheic")]), "a.heic")!,
  jpg: detectFormat(new Uint8Array([0xff, 0xd8, 0xff, 0xe0]), "a.jpg")!,
  mov: detectFormat(new Uint8Array([0, 0, 0, 0x18, ...new TextEncoder().encode("ftypqt  ")]), "a.mov")!,
  mp4: detectFormat(new Uint8Array([0, 0, 0, 0x18, ...new TextEncoder().encode("ftypisom")]), "a.mp4")!,
  cr2: detectFormat(new Uint8Array([0x49, 0x49, 0x2a, 0x00]), "a.cr2")!,
  dng: detectFormat(new Uint8Array([0x49, 0x49, 0x2a, 0x00]), "a.dng")!,
};

/** `여행/IMG_1.HEIC` 모양의 경로와 읽은 값. 내용(sha256)은 따로 주지 않으면 경로로 정한다. */
const file = (relative: string, extra: Partial<PairCandidate> = {}): PairCandidate => {
  const segments = relative.split("/");
  const extension = segments.at(-1)!.split(".").pop()!.toLowerCase();
  return {
    path: `D:\\사진\\${segments.join("\\")}`,
    segments,
    sha256: relative,
    format: FORMAT[extension]!,
    contentId: null,
    originalDate: null,
    make: null,
    model: null,
    aspect: null,
    software: null,
    ...extra,
  };
};

describe("라이브 포토", () => {
  it("같은 폴더, 같은 이름, 같은 ContentIdentifier면 묶는다. 대소문자는 가리지 않는다", () => {
    const pairs = findPairs([file("여행/IMG_1.HEIC", { contentId: "A" }), file("여행/img_1.mov", { contentId: "A" })]);
    expect([...pairs.live]).toEqual([["여행/IMG_1.HEIC", "여행/img_1.mov"]]);
    expect(pairs.liveNameOnly).toEqual([]);
  });

  it("표지가 없거나 다르면, 영상이 MP4면 이름만 같은 짝으로 따로 둔다", () => {
    const pairs = findPairs([
      file("a/IMG_1.HEIC", { contentId: "A" }),
      file("a/IMG_1.MOV"),
      file("b/IMG_2.HEIC", { contentId: "A" }),
      file("b/IMG_2.MOV", { contentId: "B" }),
      file("c/IMG_3.JPG", { contentId: "C" }),
      file("c/IMG_3.MP4", { contentId: "C" }),
      file("d/IMG_4.HEIC"),
      file("d/IMG_4.MOV"),
    ]);
    expect(pairs.live.size).toBe(0);
    expect(pairs.liveNameOnly.map((path) => path.split("\\").pop())).toEqual(["IMG_1.MOV", "IMG_2.MOV", "IMG_3.MP4", "IMG_4.MOV"]);
  });

  it("다른 폴더나 다른 이름이면 표지가 같아도 묶지 않는다", () => {
    const pairs = findPairs([file("a/IMG_1.HEIC", { contentId: "A" }), file("b/IMG_1.MOV", { contentId: "A" }), file("a/IMG_2.MOV", { contentId: "A" })]);
    expect(pairs.live.size).toBe(0);
    expect(pairs.liveNameOnly).toEqual([]);
  });

  it("같은 이름의 HEIC와 JPG가 같은 표지면 어느 것에 붙일지 몰라 묶지 않는다", () => {
    const pairs = findPairs([file("a/IMG_1.HEIC", { contentId: "A" }), file("a/IMG_1.JPG", { contentId: "A" }), file("a/IMG_1.MOV", { contentId: "A" })]);
    expect(pairs.live.size).toBe(0);
    expect(pairs.liveUnclear).toEqual(["D:\\사진\\a\\IMG_1.MOV"]);
  });

  it("같은 짝이 여러 폴더에 있으면 한 번만 센다", () => {
    const pairs = findPairs([
      file("a/IMG_1.HEIC", { sha256: "h", contentId: "A" }),
      file("a/IMG_1.MOV", { sha256: "m", contentId: "A" }),
      file("b/IMG_1.HEIC", { sha256: "h", contentId: "A" }),
      file("b/IMG_1.MOV", { sha256: "m", contentId: "A" }),
    ]);
    expect([...pairs.live]).toEqual([["h", "m"]]);
    expect(pairs.liveUnclear).toEqual([]);
  });

  it("같은 사진에 다른 영상이 붙으면 폴더 이름순 첫 짝만 묶는다", () => {
    const pairs = findPairs([
      file("b/IMG_1.HEIC", { sha256: "h", contentId: "A" }),
      file("b/IMG_1.MOV", { sha256: "m2", contentId: "A" }),
      file("a/IMG_1.HEIC", { sha256: "h", contentId: "A" }),
      file("a/IMG_1.MOV", { sha256: "m1", contentId: "A" }),
    ]);
    expect([...pairs.live]).toEqual([["h", "m1"]]);
    expect(pairs.liveUnclear).toEqual(["D:\\사진\\b\\IMG_1.MOV"]);
  });
});

describe("RAW와 JPEG", () => {
  const shot = { originalDate: "2024:10:02 14:30:00", make: "Canon", model: "EOS R6" };

  it("같은 이름, 같은 순간, 같은 기종이면 묶는다", () => {
    const pairs = findPairs([file("a/IMG_1.CR2", shot), file("a/IMG_1.JPG", shot)]);
    expect([...pairs.raw]).toEqual([["a/IMG_1.JPG", "a/IMG_1.CR2"]]);
  });

  it("날짜나 기종이 다르면 이름만 같은 RAW로 따로 둔다", () => {
    const pairs = findPairs([
      file("a/IMG_1.CR2", shot),
      file("a/IMG_1.JPG", { ...shot, originalDate: "2024:10:02 14:30:01" }),
      file("b/IMG_1.CR2", shot),
      file("b/IMG_1.JPG", { ...shot, model: "EOS R5" }),
      file("c/IMG_1.CR2", { ...shot, model: null }),
      file("c/IMG_1.JPG", { ...shot, model: null }),
    ]);
    expect(pairs.raw.size).toBe(0);
    expect(pairs.rawNameOnly).toHaveLength(3);
  });

  it("비워 둔 날짜나 시작점끼리는 같아도 묶지 않는다", () => {
    const empty = ["0000:00:00 00:00:00", "1970:01:01 00:00:00", "1904:01:01 00:00:00", "1970:01:01 09:00:00+09:00", null];
    const pairs = findPairs(empty.flatMap((originalDate, i) => [file(`a/IMG_${i}.CR2`, { ...shot, originalDate }), file(`a/IMG_${i}.JPG`, { ...shot, originalDate })]));
    expect(pairs.raw.size).toBe(0);
    expect(pairs.rawNameOnly).toHaveLength(empty.length);
  });

  it("시차는 빼고 벽시계 값만 견준다", () => {
    const pairs = findPairs([file("a/IMG_1.CR2", { ...shot, originalDate: "2024:10:02 14:30:00" }), file("a/IMG_1.JPG", { ...shot, originalDate: "2024:10:02 14:30:00.12+09:00" })]);
    expect(pairs.raw.size).toBe(1);
  });

  it("같은 이름의 RAW가 둘(CR2와 변환한 DNG)이면 묶지 않는다", () => {
    const pairs = findPairs([file("a/IMG_1.CR2", shot), file("a/IMG_1.DNG", shot), file("a/IMG_1.JPG", shot)]);
    expect(pairs.raw.size).toBe(0);
    expect(pairs.rawUnclear).toHaveLength(2);
  });

  it("가로세로비가 3% 넘게 다르면 잘라 낸 JPEG로 보고 묶지 않는다", () => {
    const pairs = findPairs([
      file("a/IMG_1.CR2", { ...shot, aspect: 1.5 }),
      file("a/IMG_1.JPG", { ...shot, aspect: 1 }),
      // 몇 픽셀 차이(6000x4000과 6000x3984)는 같은 사진이다.
      file("b/IMG_2.CR2", { ...shot, aspect: 6000 / 4000 }),
      file("b/IMG_2.JPG", { ...shot, aspect: 6000 / 3984 }),
    ]);
    expect([...pairs.raw]).toEqual([["b/IMG_2.JPG", "b/IMG_2.CR2"]]);
    expect(pairs.rawEdited).toEqual(["D:\\사진\\a\\IMG_1.CR2"]);
  });

  it("JPEG의 Software가 편집 프로그램이면 묶지 않고, 카메라 펌웨어 이름은 편집본으로 보지 않는다", () => {
    const edited = ["Adobe Photoshop Lightroom Classic 13.0 (Windows)", "Capture One 23 Windows", "darktable 4.6.0", "Snapseed 2.0"];
    const firmware = ["Ver.1.00", "Firmware Version 1.0.2", "ILCE-7M3 v2.00", "17.1", "Canon EOS R6"];
    const pairs = findPairs(
      [...edited, ...firmware].flatMap((software, i) => [file(`a/IMG_${i}.CR2`, { ...shot, software: "Ver.1.00" }), file(`a/IMG_${i}.JPG`, { ...shot, software })]),
    );
    expect(pairs.rawEdited.map((path) => path.split("\\").pop())).toEqual(edited.map((_, i) => `IMG_${i}.CR2`));
    expect(pairs.raw.size).toBe(firmware.length);
  });

  it("라이브와 RAW가 같은 사진에 함께 붙을 수 있다", () => {
    const pairs = findPairs([file("a/IMG_1.HEIC", { ...shot, contentId: "A" }), file("a/IMG_1.MOV", { contentId: "A" }), file("a/IMG_1.DNG", shot)]);
    expect(pairs.live.get("a/IMG_1.HEIC")).toBe("a/IMG_1.MOV");
    expect(pairs.raw.get("a/IMG_1.HEIC")).toBe("a/IMG_1.DNG");
  });
});
