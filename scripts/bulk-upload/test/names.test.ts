import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { BLANK, folderName, MAX_NAME_LENGTH, MAX_RAW_NAME_LENGTH } from "../src/names.ts";

const server = readFileSync(new URL("../../../api/src/validate.ts", import.meta.url), "utf8");

describe("서버와 같은 규칙", () => {
  it("공백 글자와 길이 한도가 api/src/validate.ts와 같다", () => {
    expect(server).toContain(`const BLANK = ${JSON.stringify(BLANK)};`);
    const constant = (name: string) => Number(new RegExp(`const ${name} = ([\\d_]+);`).exec(server)?.[1]?.replaceAll("_", ""));
    expect(constant("MAX_NAME_LENGTH")).toBe(MAX_NAME_LENGTH);
    expect(constant("MAX_RAW_NAME_LENGTH")).toBe(MAX_RAW_NAME_LENGTH);
  });
});

describe("folderName", () => {
  it.each([
    ["  제주  ", "제주"],
    ["\u3000제주\u200b", "제주"],
    ["제주".normalize("NFD"), "제주"],
    ["2024.10 제주", "2024.10 제주"],
  ])("%j → %j", (raw, name) => {
    expect(folderName(raw)).toEqual({ ok: true, name });
  });

  it("공백만 있으면 비었다고 한다", () => {
    expect(folderName("\u3000 \t")).toEqual({ ok: false, reason: "공백을 빼면 이름이 비어요" });
  });

  it("길이는 NFC로 맞춘 뒤 코드 포인트로 센다", () => {
    expect(folderName("가".repeat(100).normalize("NFD")).ok).toBe(true);
    expect(folderName("😀".repeat(100)).ok).toBe(true);
    expect(folderName("가".repeat(101)).ok).toBe(false);
    expect(folderName(" ".repeat(MAX_RAW_NAME_LENGTH + 1)).ok).toBe(false);
  });
});
