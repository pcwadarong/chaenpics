import { describe, expect, it } from "vitest";
import { failureText } from "./exportPanel.ts";
import { SessionError } from "./originals.ts";

describe("내보내기가 멈췄을 때 문구", () => {
  const diskFull = new DOMException("disk full", "QuotaExceededError");

  it("사파리에서 묶음을 받은 뒤 어떤 오류로 멈춰도 받은 묶음이 전체가 아님을 알린다", () => {
    for (const error of [diskFull, new Error("알 수 없음"), new SessionError()]) {
      expect(failureText(error, false, false, 2)).toContain("이미 받은 묶음 2개에는 일부 사진만 있어요.");
    }
  });

  it("받은 묶음이 없으면 묶음 이야기를 하지 않는다", () => {
    expect(failureText(diskFull, false, false, 0)).toBe("저장 공간이 모자라요. 만들던 파일은 쓰지 마세요.");
  });

  it("그만두기는 지금처럼 받은 묶음 수를 알린다", () => {
    expect(failureText(new DOMException("그만둠", "AbortError"), true, false, 1)).toBe(
      "그만뒀어요. 이미 받은 묶음 1개에는 일부 사진만 있어요.",
    );
    expect(failureText(new DOMException("그만둠", "AbortError"), true, false, 0)).toBe("그만뒀어요.");
  });

  it("로그인이 풀려 멈추면 다시 로그인하라고 알린다", () => {
    expect(failureText(new SessionError(), false, true, 0)).toBe(
      "로그인이 풀려 멈췄어요. 다시 로그인한 뒤 처음부터 내보내 주세요. 고른 파일은 비어 있을 수 있어요.",
    );
  });
});
