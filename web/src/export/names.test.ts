import { describe, expect, it } from "vitest";
import type { Photo } from "../api/types.ts";
import { folder, mockLists } from "../testing/mockLibrary.ts";
import { stampText } from "./exportPanel.ts";
import { ExportNames, fileExtension, safeName, shotFileName } from "./names.ts";

const photo = (change: Partial<Photo>): Photo => ({ ...(mockLists().photos[0] as Photo), ...change });

describe("safeName", () => {
  it.each([
    ["여행/제주", "여행_제주"],
    ["..", "이름 없음"],
    ["  .숨김.jpg. ", "숨김.jpg"],
    ["a\u0000b\u202ec", "a_b_c"],
    ["👨\u200d👩\u200d👧", "👨\u200d👩\u200d👧"],
    ["", "이름 없음"],
  ])("%j → %j", (name, safe) => {
    expect(safeName(name)).toBe(safe);
  });

  it("NFD로 온 한글을 NFC로 맞춘다", () => {
    expect(safeName("제주".normalize("NFD"))).toBe("제주");
  });

  it("240바이트를 넘으면 확장자를 남기고 줄인다", () => {
    const name = safeName(`${"가".repeat(100)}.jpg`);
    expect(new TextEncoder().encode(name).length).toBeLessThanOrEqual(240);
    expect(name.endsWith(".jpg")).toBe(true);
  });
});

describe("ExportNames", () => {
  it("같은 폴더에서 겹치면 _2를 붙이고, 대소문자만 다른 이름도 겹친 것으로 본다", () => {
    const names = new ExportNames();
    expect(names.file("a.JPG", "제주")).toBe("제주/a.JPG");
    expect(names.file("A.jpg", "제주")).toBe("제주/A_2.jpg");
    expect(names.file("a.jpg", "")).toBe("a.jpg");
  });

  it("옆에 둘 JSON 이름까지 함께 비어 있는 번호를 고른다", () => {
    const names = new ExportNames();
    names.reserve("a.jpg.json");
    expect(names.file("a.jpg", "", [".json"])).toBe("a_2.jpg");
    expect(names.file("a_2.jpg.json")).toBe("a_2.jpg_2.json");
  });

  it("이름이 같아진 다른 폴더는 섞이지 않는다", () => {
    const names = new ExportNames();
    const travel = folder("여행", "f-1");
    const a = folder("제주/애월", "f-2", "f-1");
    const b = folder("제주_애월", "f-3", "f-1");
    expect(names.directory([travel, a])).toBe("여행/제주_애월");
    expect(names.directory([travel, b])).toBe("여행/제주_애월_2");
    expect(names.directory([travel, a])).toBe("여행/제주_애월");
  });

  it("맡아 둔 목록 이름과 같은 폴더는 번호를 붙인다", () => {
    const names = new ExportNames();
    names.reserve("chaenpics.json");
    expect(names.directory([folder("chaenpics.json", "f-1")])).toBe("chaenpics.json_2");
  });
});

describe("shotFileName", () => {
  it("찍은 곳의 시각으로 이름을 짓고, 바꾼 날짜가 먼저다", () => {
    expect(shotFileName(photo({ taken_at_original: "2026-10-02T05:37:00Z", tz_offset: 540, r2_key: "originals/x.jpg" }))).toBe(
      "20261002_1437.jpg",
    );
    expect(
      shotFileName(
        photo({
          taken_at_original: "2026-10-02T05:37:00Z",
          taken_at_override: "2026-12-31T20:00:00Z",
          tz_offset: 540,
          r2_key: "originals/x.HEIC",
        }),
      ),
    ).toBe("20270101_0500.heic");
  });

  it("음수 시차로 날짜가 앞으로 넘어간다", () => {
    expect(shotFileName(photo({ taken_at_original: "2026-01-01T03:00:00Z", tz_offset: -300, r2_key: "originals/x.mov" }))).toBe(
      "20251231_2200.mov",
    );
  });

  it("확장자는 저장 키의 것을 쓴다", () => {
    expect(fileExtension(photo({ r2_key: "originals/abc.MOV", file_name: "IMG_1.jpg" }))).toBe("mov");
  });
});

describe("stampText", () => {
  it("기본 파일 이름에 이 맥의 날짜와 시각을 분까지 넣는다", () => {
    expect(stampText(new Date(2026, 11, 22, 9, 5, 59))).toBe("2026-12-22 0905");
  });
});
