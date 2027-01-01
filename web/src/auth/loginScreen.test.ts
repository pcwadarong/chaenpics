import { describe, expect, it } from "vitest";
import { appleButtonPainter } from "./loginScreen.ts";

/**
 * `#appleid-signin`과 Apple JS의 init만 흉내 낸다. init은 그때의 data-color로 안의 버튼을 새것으로 갈아 끼운다.
 * `focused`는 document.activeElement 자리다. 버튼이 갈리면 브라우저처럼 초점이 사라진다.
 */
function setup(color: string) {
  type Inner = { color: string | null };
  const attrs = new Map([["data-color", color]]);
  let inner: Inner | null = null;
  let focused: Inner | null = null;
  const box = {
    getAttribute: (name: string) => attrs.get(name) ?? null,
    setAttribute: (name: string, value: string) => void attrs.set(name, value),
    hasAttribute: (name: string) => attrs.has(name),
    contains: (other: unknown) => other !== null && other === inner,
    querySelector: (selector: string) => {
      const found = inner;
      if (selector !== '[role="button"]' || found === null) return null;
      return {
        focus: () => {
          focused = found;
        },
      };
    },
  };
  let inits = 0;
  const init = () => {
    inits++;
    if (focused === inner) focused = null;
    inner = { color: box.getAttribute("data-color") };
  };
  const painter = appleButtonPainter(box, () => focused as Element | null);
  return {
    painter,
    init,
    inits: () => inits,
    drawnColor: () => inner?.color ?? null,
    tabToButton: () => {
      focused = inner;
    },
    hasFocus: () => focused !== null && focused === inner,
    setBusy: (busy: boolean) => void (busy ? attrs.set("inert", "") : attrs.delete("inert")),
  };
}

describe("테마가 바뀔 때 Apple 버튼", () => {
  it("보이는 색이 같으면 다시 init하지 않아 초점이 그대로다", () => {
    const { painter, init, inits, tabToButton, hasFocus } = setup("black");
    painter.paint(init);
    tabToButton();
    // "라이트"를 고른 채 시스템 설정만 바뀌었다.
    painter.recolor("black", init);
    painter.recolor("black", init);
    expect(inits()).toBe(1);
    expect(hasFocus()).toBe(true);
  });

  it("색이 바뀌면 새 색으로 다시 그리고, 버튼에 있던 초점을 새 버튼에 돌려준다", () => {
    const { painter, init, inits, drawnColor, tabToButton, hasFocus } = setup("black");
    painter.paint(init);
    tabToButton();
    painter.recolor("white", init);
    expect(inits()).toBe(2);
    expect(drawnColor()).toBe("white");
    expect(hasFocus()).toBe(true);
  });

  it("초점이 버튼 밖에 있었으면 가져오지 않는다", () => {
    const { painter, init, drawnColor, hasFocus } = setup("black");
    painter.paint(init);
    painter.recolor("white", init);
    expect(drawnColor()).toBe("white");
    expect(hasFocus()).toBe(false);
  });

  it("창이 열렸거나 보내는 동안은 색만 적어 두고, 끝난 뒤의 init이 그 색으로 그린다", () => {
    const { painter, init, inits, drawnColor, setBusy } = setup("black");
    painter.paint(init);
    setBusy(true);
    painter.recolor("white", init);
    expect(inits()).toBe(1);
    expect(drawnColor()).toBe("black");
    setBusy(false);
    painter.paint(init);
    expect(drawnColor()).toBe("white");
    // 이미 흰색으로 그렸으니 같은 알림에는 다시 그리지 않는다.
    painter.recolor("white", init);
    expect(inits()).toBe(2);
  });

  it("보내는 동안 바뀐 색으로 아직 못 그렸으면 다음 알림에 그린다", () => {
    const { painter, init, inits, drawnColor, setBusy } = setup("black");
    painter.paint(init);
    setBusy(true);
    painter.recolor("white", init);
    setBusy(false);
    painter.recolor("white", init);
    expect(inits()).toBe(2);
    expect(drawnColor()).toBe("white");
  });

  it("Apple JS를 아직 못 받았으면 색만 적어 둔다", () => {
    const { painter, init, inits, drawnColor } = setup("black");
    painter.recolor("white", null);
    expect(inits()).toBe(0);
    painter.paint(init);
    expect(drawnColor()).toBe("white");
  });
});
