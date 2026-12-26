import { describe, expect, it } from "vitest";
import { copyText, openableUrl, showPage } from "./viewer.ts";

describe("메모 복사", () => {
  it("메모의 글을 줄바꿈까지 그대로 클립보드에 넣어야 한다", async () => {
    const written: string[] = [];
    const body = "애월 카페 2층 창가.\n→ 제주 글 2편에 쓰기";

    await expect(copyText(body, { writeText: async (text) => void written.push(text) })).resolves.toBe(true);
    expect(written).toEqual([body]);
  });

  it("브라우저가 클립보드를 막으면 복사했다고 하지 않아야 한다", async () => {
    await expect(copyText("메모", { writeText: () => Promise.reject(new DOMException("거절", "NotAllowedError")) })).resolves.toBe(false);
    await expect(copyText("메모", undefined)).resolves.toBe(false);
  });
});

describe("링크", () => {
  it("http와 https만, 아이디나 비밀번호가 없는 주소만 열어야 한다", () => {
    expect(openableUrl("https://stockroll.example/rolls/07")).toBe("https://stockroll.example/rolls/07");
    expect(openableUrl("javascript:alert(1)")).toBeNull();
    expect(openableUrl("https://user:pass@example.com/")).toBeNull();
    expect(openableUrl("ftp://example.com/")).toBeNull();
    expect(openableUrl("주소 아님")).toBeNull();
  });
});

describe("앞뒤 사진", () => {
  it("정보까지 내려 본 뒤 다른 사진으로 넘기면 맨 위의 사진부터 보여야 한다", () => {
    const shown: unknown[] = [];
    const body = { scrollTop: 640, replaceChildren: (...nodes: unknown[]) => void shown.splice(0, Infinity, ...nodes) };
    const picture = {} as Node;
    const info = {} as Node;

    showPage(body, picture, info);

    expect(body.scrollTop).toBe(0);
    expect(shown).toEqual([picture, info]);
  });
});
