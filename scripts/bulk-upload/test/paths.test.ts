import path from "node:path";
import { describe, expect, it } from "vitest";
import { isInside, normalizeRoot } from "../src/paths.ts";

const w = path.win32;

describe("normalizeRoot (윈도우)", () => {
  it.each([
    ["D:\\사진\\", "D:\\사진"],
    ["  D:\\사진  ", "D:\\사진"],
    ["D:/사진/여행", "D:\\사진\\여행"],
    ["\\\\?\\D:\\사진", "D:\\사진"],
    ["\\\\?\\UNC\\nas\\공유\\사진", "\\\\nas\\공유\\사진"],
    ["\\\\nas\\공유\\사진", "\\\\nas\\공유\\사진"],
  ])("%s → %s", (given, expected) => {
    expect(normalizeRoot(w, given)).toBe(expected);
  });

  it("맥·리눅스 경로는 그대로 둔다", () => {
    expect(normalizeRoot(path.posix, "/Users/me/사진/")).toBe("/Users/me/사진");
  });
});

describe("isInside", () => {
  it("윈도우는 드라이브 글자와 폴더 이름의 대소문자를 가리지 않는다", () => {
    expect(isInside(w, "D:\\Photos", "d:\\photos\\보고서")).toBe(true);
    expect(isInside(w, "D:\\Photos", "D:\\PHOTOS")).toBe(true);
  });

  it("옆 폴더, 다른 드라이브, 이름이 앞부분만 같은 폴더는 밖이다", () => {
    expect(isInside(w, "D:\\사진", "D:\\사진보고서")).toBe(false);
    expect(isInside(w, "D:\\사진", "C:\\사진\\보고서")).toBe(false);
    expect(isInside(w, "D:\\사진", "D:\\")).toBe(false);
    expect(isInside(w, "D:\\사진", "C:\\Users\\me\\AppData\\Local\\chaenpics-bulk\\보고서")).toBe(false);
  });

  it("맥·리눅스는 대소문자를 가린다", () => {
    expect(isInside(path.posix, "/a/Photos", "/a/Photos/r")).toBe(true);
    expect(isInside(path.posix, "/a/Photos", "/a/photos/r")).toBe(false);
  });
});
