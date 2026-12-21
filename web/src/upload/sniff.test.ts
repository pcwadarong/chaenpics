import { describe, expect, it } from "vitest";
import { sniff, uploadName } from "./sniff.ts";

const bytes = (...parts: (number[] | string)[]) =>
  new Uint8Array(parts.flatMap((part) => (typeof part === "string" ? [...part].map((char) => char.charCodeAt(0)) : part)));
/** ISO BMFF 머리: 상자 크기 4바이트, `ftyp`, 브랜드. */
const ftyp = (brand: string) => bytes([0, 0, 0, 24], "ftyp", brand, [0, 0, 0, 0]);

describe("sniff", () => {
  it.each([
    ["a.jpg", bytes([0xff, 0xd8, 0xff, 0xe1]), "image/jpeg", "jpg", "photo"],
    ["a.png", bytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), "image/png", "png", "photo"],
    ["a.gif", bytes("GIF89a"), "image/gif", "gif", "photo"],
    ["a.webp", bytes("RIFF", [0, 0, 0, 0], "WEBP"), "image/webp", "webp", "photo"],
    ["a.avif", ftyp("avif"), "image/avif", "avif", "photo"],
    ["a.mov", ftyp("qt  "), "video/quicktime", "mov", "video"],
    ["a.mp4", ftyp("isom"), "video/mp4", "mp4", "video"],
  ])("%s는 내용으로 형식을 정한다", (name, head, mime, extension, kind) => {
    expect(sniff(head, name)).toEqual({ ok: true, mime, extension, kind });
  });

  it("확장자와 브라우저의 형식을 믿지 않는다: .jpg라고 붙은 HEIC는 거절한다", () => {
    const result = sniff(ftyp("heic"), "IMG_0001.jpg");
    expect(result.ok).toBe(false);
    expect(!result.ok && result.reason).toContain("폰에서 올려 주세요");
    expect(!result.ok && result.reason).toContain("HEIC");
  });

  it.each(["mif1", "heix", "msf1"])("HEIF 계열 브랜드 %s도 거절한다", (brand) => {
    expect(sniff(ftyp(brand), "a.heif").ok).toBe(false);
  });

  it.each([
    ["a.dng", bytes([0x49, 0x49, 0x2a, 0x00])],
    ["a.NEF", bytes([0x4d, 0x4d, 0x00, 0x2a])],
    ["a.cr3", ftyp("crx ")],
    ["a.raf", bytes("FUJIFILMCCD-RAW")],
    ["a.orf", bytes([0x49, 0x49, 0x52, 0x4f])],
  ])("RAW %s는 이유와 함께 거절한다", (name, head) => {
    const result = sniff(head, name);
    expect(result).toEqual({ ok: false, reason: expect.stringContaining("RAW") });
    expect(!result.ok && result.reason).toContain("폰에서 올려 주세요");
  });

  it("RAW 확장자가 아닌 TIFF도 거절한다", () => {
    expect(sniff(bytes([0x49, 0x49, 0x2a, 0x00]), "scan.tif")).toEqual({ ok: false, reason: expect.stringContaining("TIFF") });
  });

  it("앱이 재생하지 못하는 WebM, 빈 파일, 모르는 파일은 거절한다", () => {
    expect(sniff(bytes([0x1a, 0x45, 0xdf, 0xa3]), "a.webm").ok).toBe(false);
    expect(sniff(new Uint8Array(), "a.jpg")).toEqual({ ok: false, reason: "빈 파일이에요" });
    expect(sniff(bytes("hello world"), "a.jpg").ok).toBe(false);
    expect(sniff(ftyp("zzzz"), "a.mp4").ok).toBe(false);
  });
});

describe("uploadName", () => {
  it.each([
    ["IMG_1.JPG", "jpg", "IMG_1.JPG"],
    ["IMG_1.jpeg", "jpg", "IMG_1.jpeg"],
    ["clip.m4v", "mp4", "clip.m4v"],
    ["사진.png", "jpg", "사진.jpg"],
    ["noext", "png", "noext.png"],
    [".hidden", "png", ".hidden.png"],
    ["a.b.c", "gif", "a.b.gif"],
  ])("%s → %s 형식이면 %s로 올린다", (name, extension, expected) => {
    expect(uploadName(name, extension)).toBe(expected);
  });
});
