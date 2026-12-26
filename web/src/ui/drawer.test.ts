import { describe, expect, it } from "vitest";
import { type DrawerParts, drawer } from "./drawer.ts";

/** 초점과 부모만 흉내 낸다. 브라우저의 모달 창처럼 `close()`가 `close` 이벤트를 낸다. */
function setup(isNarrow = true, hasCurrent = true) {
  let focused: string | null = null;
  const focusable = (name: string) => ({
    name,
    focus: () => {
      focused = name;
    },
  });
  const current = focusable("보던 폴더");
  const title = focusable("folders");
  let parent = "shell";
  const sidebar = {
    querySelector: (selector: string) =>
      selector === '[aria-current="page"]' ? (hasCurrent ? current : null) : selector === ".tab-title" ? title : null,
  };
  const attrs = new Map<string, string>();
  const opener = { ...focusable("여는 단추"), setAttribute: (name: string, value: string) => void attrs.set(name, value) };

  class FakeDialog extends EventTarget {
    open = false;
    append() {
      parent = "dialog";
    }
    showModal() {
      this.open = true;
    }
    close() {
      if (!this.open) return;
      this.open = false;
      this.dispatchEvent(new Event("close"));
    }
  }
  const dialog = new FakeDialog();
  const narrow = Object.assign(new EventTarget(), { matches: isNarrow });
  const parts = {
    dialog,
    sidebar,
    home: {
      prepend: () => {
        parent = "shell";
      },
    },
    opener,
    narrow,
  } as unknown as DrawerParts;
  const resize = (toNarrow: boolean) => {
    narrow.matches = toNarrow;
    narrow.dispatchEvent(new Event("change"));
  };
  return { control: drawer(parts), dialog, attrs, resize, focused: () => focused, parent: () => parent };
}

describe("폴더 서랍", () => {
  it("열면 사이드바를 창에 담고, 보던 폴더 줄에 초점을 둬야 한다", () => {
    const { control, attrs, focused, parent } = setup();

    control.open();

    expect(control.isOpen()).toBe(true);
    expect(parent()).toBe("dialog");
    expect(attrs.get("aria-expanded")).toBe("true");
    expect(focused()).toBe("보던 폴더");
  });

  it("보던 폴더가 없으면 맨 위 folders에 초점을 둬야 한다", () => {
    const { control, focused } = setup(true, false);

    control.open();

    expect(focused()).toBe("folders");
  });

  it("닫으면 사이드바를 제자리에 돌려 놓고 초점을 여는 단추로 돌려야 한다", () => {
    const { control, attrs, focused, parent } = setup();
    control.open();

    control.close();

    expect(control.isOpen()).toBe(false);
    expect(parent()).toBe("shell");
    expect(attrs.get("aria-expanded")).toBe("false");
    expect(focused()).toBe("여는 단추");
  });

  it("Esc처럼 창이 스스로 닫혀도 같은 자리로 돌아와야 한다", () => {
    const { control, dialog, focused, parent } = setup();
    control.open();

    dialog.close();

    expect(parent()).toBe("shell");
    expect(focused()).toBe("여는 단추");
  });

  it("바깥(뒤판)을 누르면 닫혀야 한다", () => {
    const { control, dialog, focused } = setup();
    control.open();

    dialog.dispatchEvent(new Event("click"));

    expect(control.isOpen()).toBe(false);
    expect(focused()).toBe("여는 단추");
  });

  it("넓은 창에서는 열지 않아야 한다", () => {
    const { control, parent } = setup(false);

    control.open();

    expect(control.isOpen()).toBe(false);
    expect(parent()).toBe("shell");
  });

  it("열린 채 창이 넓어지면 닫고 사이드바를 제자리에 둬야 한다", () => {
    const { control, resize, parent } = setup();
    control.open();

    resize(false);

    expect(control.isOpen()).toBe(false);
    expect(parent()).toBe("shell");
  });
});
