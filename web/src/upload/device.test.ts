import { describe, expect, it } from "vitest";
import { isIosDevice } from "./device.ts";

const SAFARI_MAC = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";

describe("웹 올리기를 숨길 기기", () => {
  it("아이폰과 아이패드(옛 표기)는 숨긴다", () => {
    expect(
      isIosDevice({ userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", platform: "iPhone", maxTouchPoints: 5 }),
    ).toBe(true);
    expect(isIosDevice({ userAgent: "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X)", platform: "iPad", maxTouchPoints: 5 })).toBe(true);
  });

  it("맥으로 자기를 알리는 아이패드는 터치 점으로 알아본다", () => {
    expect(isIosDevice({ userAgent: SAFARI_MAC, platform: "MacIntel", maxTouchPoints: 5 })).toBe(true);
  });

  it("맥은 보인다", () => {
    expect(isIosDevice({ userAgent: SAFARI_MAC, platform: "MacIntel", maxTouchPoints: 0 })).toBe(false);
    expect(isIosDevice({ userAgent: SAFARI_MAC, platform: "MacIntel" })).toBe(false);
  });

  it("터치 화면 윈도우 노트북과 안드로이드는 보인다", () => {
    expect(
      isIosDevice({ userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/130.0", platform: "Win32", maxTouchPoints: 10 }),
    ).toBe(false);
    expect(
      isIosDevice({
        userAgent: "Mozilla/5.0 (Linux; Android 14; Pixel 8) Chrome/130.0 Mobile",
        platform: "Linux armv8l",
        maxTouchPoints: 5,
      }),
    ).toBe(false);
  });
});
