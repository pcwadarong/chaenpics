import { describe, expect, it } from "vitest";
import { fitInside, THUMB_EDGES } from "./media.ts";

describe("fitInside", () => {
  it("앱과 같은 긴 변 512, 1600으로 줄인다", () => {
    expect(THUMB_EDGES).toEqual({ thumb_sm: 512, thumb_lg: 1600 });
    expect(fitInside(4032, 3024, 512)).toEqual({ width: 512, height: 384 });
    expect(fitInside(3024, 4032, 1600)).toEqual({ width: 1200, height: 1600 });
    expect(fitInside(12000, 3200, 512)).toEqual({ width: 512, height: 137 });
  });

  it("더 작은 사진은 키우지 않는다", () => {
    expect(fitInside(400, 300, 512)).toEqual({ width: 400, height: 300 });
    expect(fitInside(1600, 900, 1600)).toEqual({ width: 1600, height: 900 });
  });

  it("아주 긴 사진도 짧은 변이 0이 되지 않는다", () => {
    expect(fitInside(100000, 10, 512)).toEqual({ width: 512, height: 1 });
  });
});
