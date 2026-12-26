import { describe, expect, it } from "vitest";
import { detectFormat } from "./format.ts";

const bytes = (...parts: (number[] | string)[]) =>
  new Uint8Array(parts.flatMap((part) => (typeof part === "string" ? [...part].map((char) => char.charCodeAt(0)) : part)));
const ftyp = (brand: string) => bytes([0, 0, 0, 24], "ftyp", brand, [0, 0, 0, 0]);
const TIFF = bytes([0x49, 0x49, 0x2a, 0x00]);

describe("detectFormat", () => {
  it.each([
    ["IMG_0001.HEIC", ftyp("heic"), "heif", "image/heic", "heic"],
    ["a.heif", ftyp("mif1"), "heif", "image/heif", "heif"],
    ["a.dng", TIFF, "raw", "image/x-adobe-dng", "dng"],
    ["A.NEF", bytes([0x4d, 0x4d, 0x00, 0x2a]), "raw", "image/x-nikon-nef", "nef"],
    ["a.cr3", ftyp("crx "), "raw", "image/x-canon-cr3", "cr3"],
    ["이름.jpg", bytes("FUJIFILMCCD-RAW"), "raw", "image/x-fuji-raf", "raf"],
    ["scan.tif", TIFF, "tiff", "image/tiff", "tif"],
    // 확장자 표에서 물려받은 이름(constructor)은 RAW로 보지 않는다.
    ["scan.constructor", TIFF, "tiff", "image/tiff", "tif"],
    ["a.webm", bytes([0x1a, 0x45, 0xdf, 0xa3]), "webm", "video/webm", "webm"],
  ])("%s는 %s(%s)로 알아본다", (name, head, format, mime, extension) => {
    expect(detectFormat(head, name)).toMatchObject({ format, mime, extension });
  });

  it("빈 파일과 모르는 브랜드는 알아보지 못한다", () => {
    expect(detectFormat(new Uint8Array(), "a.jpg")).toBeNull();
    expect(detectFormat(ftyp("zzzz"), "a.mp4")).toBeNull();
  });
});
