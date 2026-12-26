import { describe, expect, it } from "vitest";
import type { Photo } from "../api/types.ts";
import type { ExportResult } from "./exporter.ts";
import { failureText, liveResultText, progressText, resultHeadline } from "./exportPanel.ts";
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

describe("라이브 영상을 세는 문구", () => {
  const photo = { id: "p" } as Photo;
  const result = (change: Partial<ExportResult> = {}): ExportResult => ({
    total: 3,
    added: 0,
    included: [1, 2, 3].map(() => ({ photo, path: "a.heic", part: 1 })),
    excluded: [],
    live: { total: 2, included: [{ photoId: "p", path: "a.mov", sha256: "0", bytes: 1, part: 1 }], excluded: [] },
    parts: 1,
    ...change,
  });

  it("진행 중에는 사진과 영상을 따로 센다", () => {
    expect(progressText({ done: 12, total: 100, videos: 3, videoTotal: 20, bytes: 0, totalBytes: 0, part: 1 }, 12)).toBe(
      "12/100장 · 라이브 영상 3/20개 · 12%",
    );
    expect(progressText({ done: 1, total: 2, videos: 0, videoTotal: 0, bytes: 0, totalBytes: 0, part: 1 }, 50)).toBe("1/2장 · 50%");
  });

  it("사진을 다 담았어도 영상이 빠졌으면 모두 담았다고 하지 않는다", () => {
    const missing = { photoId: "p", fileName: "IMG_0001.HEIC", reason: "failed" as const };
    expect(resultHeadline(result({ live: { total: 2, included: [], excluded: [missing] } }))).toBe(
      "3장을 담고 라이브 영상 1개를 넣지 못했어요",
    );
    expect(resultHeadline(result())).toBe("3장을 모두 담았어요");
    expect(liveResultText(20, 20)).toBe("라이브 영상 20개도 함께 담았어요.");
    expect(liveResultText(20, 18)).toBe("라이브 영상 20개 중 18개를 담았어요.");
  });
});
