/**
 * 공용 고정값(docs/fixtures/photo-edit-v1.json, docs/PHOTO_EDIT.md 4-3)의 web 줄. api, iOS 시험이 같은 파일을 읽는다.
 * WebGL 길과 브라우저의 색 공간 바꾸기는 Node에서 돌릴 수 없어 `src/testing/photoEditCheck.html`로 브라우저에서 본다.
 */
import { readFileSync } from "node:fs";
import { describe, expect, test } from "vitest";
import { applyColor, buildLut, LUT_SIZE, sampleLut, toByte } from "./color.ts";
import { angleScale, type ColorValues, corners, drawnEdit, type PhotoEdit, readEdit, shownDurationMs, turnedSize } from "./photoEdit.ts";
import { renderPixels } from "./pixels.ts";

type Rgb = [number, number, number];
type Fixtures = {
  normalize: { name: string; input: unknown; output: string | null }[];
  invalid: { name: string; input: unknown }[];
  geometry: { name: string; size: [number, number]; edit: unknown; scale: number; turned: [number, number]; corners: [number, number][] }[];
  color: { name: string; rgb: Rgb; color: ColorValues; output: Rgb }[];
  lut: { name: string; color: ColorValues; cells: { cell: Rgb; offset: number; rgba: [number, number, number, number] }[] }[];
  applied: { name: string; color: ColorValues; size: [number, number]; pixels: Rgb[]; output: Rgb[] }[];
};

const fixtures = JSON.parse(readFileSync(new URL("../../../docs/fixtures/photo-edit-v1.json", import.meta.url), "utf8")) as Fixtures;

function edited(json: string): PhotoEdit {
  const reading = readEdit(json);
  if (reading.kind !== "edited") throw new Error(`풀리지 않음: ${json}`);
  return reading.edit;
}

describe("편집 글자 읽기(1-6)", () => {
  test("서버가 정규화해 주는 글자는 모두 푼다", () => {
    for (const fixture of fixtures.normalize) {
      if (fixture.output === null) continue;
      expect(readEdit(fixture.output).kind, fixture.name).toBe("edited");
    }
    expect(readEdit(null)).toEqual({ kind: "original" });
    expect(readEdit(undefined)).toEqual({ kind: "original" });
  });

  test("서버가 거절하는 값과 모르는 버전은 그 사진만 원본으로 보인다", () => {
    // 범위 안의 값이 서버의 반올림으로 0이 되는 경우라, 서버가 저장하지 않을 뿐 그대로 받으면 그릴 수 있다(앱과 같다).
    const roundedToZero = "crop 너비가 반올림으로 0";
    for (const fixture of fixtures.invalid.filter(({ name }) => name !== roundedToZero)) {
      expect(readEdit(JSON.stringify(fixture.input)).kind, fixture.name).toBe("unreadable");
      expect(drawnEdit(JSON.stringify(fixture.input)), fixture.name).toBeNull();
    }
    for (const broken of ["", "{", "null", '"v"', '{"v":"1"}', '{"v":1.5}', '{"v":1,"flip":1}', '{"v":1,"crop":{"x":0,"y":0,"w":1}}']) {
      expect(readEdit(broken).kind, broken).toBe("unreadable");
    }
  });

  test("길이만 바꾼 편집과 모두 0인 색은 그리지 않는다", () => {
    expect(drawnEdit('{"v":1,"trim":{"start_ms":0,"end_ms":1000}}')).toBeNull();
    expect(drawnEdit('{"v":1,"color":{"brightness":0}}')).toBeNull();
    expect(drawnEdit('{"v":1,"color":{"saturation":-20}}')).not.toBeNull();
    expect(drawnEdit('{"v":1,"angle":0.1}')).not.toBeNull();
  });
});

describe("길이 표시", () => {
  test("길이를 줄인 동영상은 줄인 길이, 편집이 없거나 읽을 수 없으면 원본 길이다", () => {
    const video = { duration_ms: 754_000 };
    expect(shownDurationMs({ ...video, edit_json: '{"v":1,"trim":{"start_ms":4000,"end_ms":64000}}' })).toBe(60_000);
    expect(shownDurationMs({ ...video, edit_json: '{"v":1,"turns":1}' })).toBe(754_000);
    expect(shownDurationMs({ ...video, edit_json: null })).toBe(754_000);
    expect(shownDurationMs(video)).toBe(754_000);
    expect(shownDurationMs({ ...video, edit_json: '{"v":2,"trim":{"start_ms":0,"end_ms":5000}}' })).toBe(754_000);
    expect(shownDurationMs({ ...video, edit_json: '{"v":1,"trim":{"start_ms":0,"end_ms":500}}' })).toBe(754_000);
    expect(shownDurationMs({ duration_ms: null, edit_json: null })).toBeNull();
  });
});

describe("기하(1-4), 허용 오차 0.5픽셀", () => {
  for (const fixture of fixtures.geometry) {
    test(fixture.name, () => {
      const edit = edited(JSON.stringify(fixture.edit));
      const size = { width: fixture.size[0], height: fixture.size[1] };
      const turned = turnedSize(edit, size);
      expect([turned.width, turned.height]).toEqual(fixture.turned);
      expect(Math.abs(angleScale(edit, turned) - fixture.scale)).toBeLessThan(0.00001);
      const got = corners(edit, size);
      fixture.corners.forEach(([x, y], i) => {
        const point = got[i];
        expect(point !== undefined && Math.abs(point.x - x) <= 0.5 && Math.abs(point.y - y) <= 0.5, `${i}: ${JSON.stringify(point)}`).toBe(
          true,
        );
      });
    });
  }
});

describe("색 식(4-1), 허용 오차 0.0005", () => {
  for (const fixture of fixtures.color) {
    test(fixture.name, () => {
      applyColor(fixture.color, fixture.rgb).forEach((value, i) => {
        expect(Math.abs(value - (fixture.output[i] as number))).toBeLessThanOrEqual(0.0005);
      });
    });
  }
});

describe("표(4-1-1), 허용 오차 0.001", () => {
  for (const fixture of fixtures.lut) {
    test(fixture.name, () => {
      const lut = buildLut(fixture.color);
      expect(lut.length).toBe(LUT_SIZE ** 3 * 4);
      for (const { cell, offset, rgba } of fixture.cells) {
        const [i, j, k] = cell;
        expect(((k * LUT_SIZE + j) * LUT_SIZE + i) * 4).toBe(offset);
        rgba.forEach((value, c) => {
          expect(Math.abs((lut[offset + c] as number) - value), `${cell} ${c}`).toBeLessThanOrEqual(0.001);
        });
      }
    });
  }

  test("8비트로 바꿀 때 .5는 위로", () => {
    expect(toByte(0.5695)).toBe(145);
    expect(toByte(0.5 / 255)).toBe(1);
    expect(toByte(1)).toBe(255);
    expect(toByte(-0.1)).toBe(0);
  });
});

describe("입힌 결과(자바스크립트 길), 허용 오차 8비트로 2", () => {
  for (const fixture of fixtures.applied) {
    test(fixture.name, () => {
      const [width, height] = fixture.size;
      const data = new Uint8ClampedArray(fixture.pixels.flatMap(([r, g, b]) => [r, g, b, 255]));
      const edit: PhotoEdit = { turns: 0, flip: false, angle: 0, crop: { x: 0, y: 0, w: 1, h: 1 }, color: fixture.color };
      const result = renderPixels({ width, height, data }, edit, buildLut(fixture.color));
      expect([result.width, result.height]).toEqual([width, height]);
      fixture.output.forEach((want, p) => {
        want.forEach((value, c) => {
          expect(Math.abs((result.data[p * 4 + c] as number) - value), `${p} ${c}`).toBeLessThanOrEqual(2);
        });
      });
    });
  }

  test("표의 끝 칸은 그대로 읽는다", () => {
    const out = new Float64Array(3);
    const lut = buildLut({});
    sampleLut(lut, 1, 0, 0.5, out);
    expect([...out].map((value) => Math.round(value * 1e6) / 1e6)).toEqual([1, 0, 0.5]);
  });
});

describe("자바스크립트 길의 기하", () => {
  // 3×2 그림. 픽셀마다 다른 빨강 값이라 어디로 갔는지 보인다.
  const reds = [10, 20, 30, 40, 50, 60];
  const source = { width: 3, height: 2, data: new Uint8ClampedArray(reds.flatMap((r) => [r, 0, 0, 255])) };
  const plain = { turns: 0, flip: false, angle: 0, crop: { x: 0, y: 0, w: 1, h: 1 }, color: {} };
  const redsOf = (pixels: { data: Uint8ClampedArray }) => [...pixels.data].filter((_, i) => i % 4 === 0);

  test("90도 한 번은 화면 시계 방향이다", () => {
    const result = renderPixels(source, { ...plain, turns: 1 }, null);
    expect([result.width, result.height]).toEqual([2, 3]);
    // 원본의 왼쪽 아래(40)가 왼쪽 위로 온다.
    expect(redsOf(result)).toEqual([40, 10, 50, 20, 60, 30]);
  });

  test("좌우 반전", () => {
    expect(redsOf(renderPixels(source, { ...plain, flip: true }, null))).toEqual([30, 20, 10, 60, 50, 40]);
  });

  test("자르기는 그 칸만", () => {
    const result = renderPixels(source, { ...plain, crop: { x: 1 / 3, y: 0.5, w: 2 / 3, h: 0.5 } }, null);
    expect([result.width, result.height]).toEqual([2, 1]);
    expect(redsOf(result)).toEqual([50, 60]);
  });
});
