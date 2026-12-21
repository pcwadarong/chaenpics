import { describe, expect, it } from "vitest";
import type { Photo } from "../api/types.ts";
import { mockLists } from "../testing/mockLibrary.ts";
import { byteText, withWeekday } from "./format.ts";
import { buildLibrary, folderIdsUnder, folderPath, localDay, localTimeText } from "./library.ts";

const base = mockLists().photos[0] as Photo;
const at = (taken: string, offset: number, override: string | null = null): Photo => ({
  ...base,
  taken_at_original: taken,
  taken_at_override: override,
  tz_offset: offset,
});

describe("찍은 곳의 날짜", () => {
  it("브라우저의 시간대가 아니라 찍은 곳의 시차로 날짜와 시각을 정해야 한다", () => {
    // UTC로는 5월 1일이고 파리(+120분)에서는 이미 5월 2일이다.
    expect(localDay(at("2026-05-01T22:30:00Z", 120))).toBe("2026-05-02");
    expect(localTimeText(at("2026-05-01T22:30:00Z", 120))).toBe("2026.05.02 00:30");
    expect(localDay(at("2026-05-01T22:30:00Z", -300))).toBe("2026-05-01");
    expect(withWeekday("2026-05-02")).toBe("2026.05.02 토");
  });

  it("바꾼 날짜가 있으면 그 값으로, 없으면 파일 날짜로 정해야 한다", () => {
    expect(localDay(at("2026-11-20T05:00:00Z", 540, "2026-10-02T06:00:00Z"))).toBe("2026-10-02");
    expect(localDay(at("2026-11-20T05:00:00Z", 540))).toBe("2026-11-20");
  });
});

describe("폴더", () => {
  const library = buildLibrary(mockLists());

  it("하위 폴더와 경로는 부모를 따라 정해야 한다", () => {
    expect(folderIdsUnder(library, "folder-travel")).toEqual(
      new Set(["folder-travel", "folder-jeju", "folder-jeju-day1", "folder-jeju-day2"]),
    );
    expect(folderIdsUnder(library, "folder-unknown")).toEqual(new Set(["folder-unknown"]));
    expect(folderPath(library, "folder-jeju-day1").map((folder) => folder.name)).toEqual(["여행", "2026.10 제주", "1일차"]);
  });

  it("부모가 서로를 가리켜도 경로를 구할 때 멈추지 않아야 한다", () => {
    const lists = mockLists();
    lists.folders.push(
      { ...(lists.folders[0] as (typeof lists.folders)[number]), id: "loop-a", parent_id: "loop-b" },
      { ...(lists.folders[0] as (typeof lists.folders)[number]), id: "loop-b", parent_id: "loop-a" },
    );
    expect(folderPath(buildLibrary(lists), "loop-a")).toHaveLength(2);
  });
});

describe("용량", () => {
  it("1,000 단위로 나누고 소수 한 자리로 적어야 한다", () => {
    expect(byteText(2_801_237)).toBe("2.8MB");
    expect(byteText(999_950)).toBe("1.0MB");
    expect(byteText(186_400_000_000)).toBe("186.4GB");
  });
});
