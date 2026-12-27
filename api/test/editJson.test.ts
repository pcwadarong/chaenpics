import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { normalizeEdit } from "../src/edit.ts";
import { ApiError } from "../src/errors.ts";

/** api, iOS, web 시험이 같이 읽는 고정값(docs/PHOTO_EDIT.md 4-3). 이 시험은 정규화 묶음만 읽는다. */
type Fixtures = {
  normalize: { name: string; input: unknown; output: string | null }[];
  invalid: { name: string; input: unknown }[];
};
const fixtures: Fixtures = JSON.parse(readFileSync(join(import.meta.dirname, "../../docs/fixtures/photo-edit-v1.json"), "utf8"));

describe("편집 정규화", () => {
  it.each(fixtures.normalize.map((fixture) => [fixture.name, fixture] as const))("%s", (_, { input, output }) => {
    expect(normalizeEdit(JSON.stringify(input), "photo-01").json).toBe(output);
  });

  it.each(fixtures.invalid.map((fixture) => [fixture.name, fixture] as const))("%s일 때, 400 edit_invalid여야 한다", (_, { input }) => {
    expect(() => normalizeEdit(JSON.stringify(input), "photo-01")).toThrow(expect.objectContaining({ status: 400, code: "edit_invalid" }));
  });

  it("정규화한 글자를 다시 정규화했을 때, 같은 글자여야 한다", () => {
    for (const { output } of fixtures.normalize) {
      if (output !== null) expect(normalizeEdit(output, "photo-01").json).toBe(output);
    }
  });

  it("JSON이 아닌 글자일 때, 어느 사진인지와 함께 400이어야 한다", () => {
    const error = (() => {
      try {
        normalizeEdit("{v:1", "photo-01");
      } catch (thrown) {
        return thrown;
      }
    })() as ApiError;
    expect([error.status, error.code, error.detail.photo_ids]).toEqual([400, "edit_invalid", ["photo-01"]]);
  });

  it("각도나 색이 있으면 사진에만 쓰는 편집이고, 0으로 반올림되는 각도는 아니어야 한다", () => {
    expect(normalizeEdit('{"v":1,"angle":3}', "p").photoOnly).toBe(true);
    expect(normalizeEdit('{"v":1,"color":{"warmth":1}}', "p").photoOnly).toBe(true);
    expect(normalizeEdit('{"v":1,"angle":0.04,"turns":1,"crop":{"x":0,"y":0,"w":0.5,"h":0.5}}', "p").photoOnly).toBe(false);
  });
});
