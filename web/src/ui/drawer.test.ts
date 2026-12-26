import { describe, expect, it } from "vitest";
import { type DrawerParts, drawer } from "./drawer.ts";

type Fake = { name: string; focus: () => void };

/**
 * 초점과 부모만 흉내 낸다. 브라우저의 모달 창처럼 `close()`가 `close` 이벤트를 낸다.
 * 브라우저는 이 이벤트를 나중에 보내므로, 그 사이에 다른 요소가 초점을 가져가는 길은 `closeLater`로 흉내 낸다.
 */
function setup(isNarrow = true, hasCurrent = true) {
  let focused: Fake | null = null;
  const focusable = (name: string): Fake => ({
    name,
    focus: () => {
      focused = focusable(name);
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
    /** 닫고, 이벤트가 오기 전에 `between`을 부른다. */
    closeLater(between: () => void) {
      this.open = false;
      between();
      this.dispatchEvent(new Event("close"));
    }
    contains(element: Fake | null) {
      return parent === "dialog" && (element?.name === current.name || element?.name === title.name);
    }
  }
  const dialog = new FakeDialog();
  const narrow = Object.assign(new EventTarget(), { matches: isNarrow });
  const lifetime = new AbortController();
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
    signal: lifetime.signal,
    focused: () => focused,
  } as unknown as DrawerParts;
  const resize = (toNarrow: boolean) => {
    narrow.matches = toNarrow;
    narrow.dispatchEvent(new Event("change"));
  };
  return {
    control: drawer(parts),
    dialog,
    attrs,
    resize,
    lifetime,
    focusOn: (name: string) => focusable(name).focus(),
    focused: () => (focused as Fake | null)?.name ?? null,
    parent: () => parent,
  };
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

  it("닫히는 사이에 다른 요소가 초점을 가져가면 그대로 둬야 한다", () => {
    const { control, dialog, focusOn, focused, parent } = setup();
    control.open();

    // 서랍의 "검색"이 검색 화면을 그리며 검색칸에 초점을 둔 뒤에 close 이벤트가 온다.
    dialog.closeLater(() => focusOn("검색칸"));

    expect(parent()).toBe("shell");
    expect(focused()).toBe("검색칸");
  });

  it("닫은 뒤에 할 일은 초점이 여는 단추로 돌아온 다음에 해야 한다", () => {
    const { control, focused } = setup();
    control.open();
    let seen: string | null = "아직";

    control.close(() => {
      seen = focused();
    });

    expect(seen).toBe("여는 단추");
  });

  it("닫혀 있으면 할 일을 바로 해야 한다", () => {
    const { control } = setup();
    let ran = false;

    control.close(() => {
      ran = true;
    });

    expect(ran).toBe(true);
  });

  it("열린 채 창이 넓어지면 숨은 여는 단추 대신 사이드바의 보던 폴더 줄에 초점을 둬야 한다", () => {
    const { control, resize, focused } = setup();
    control.open();

    resize(false);

    expect(focused()).toBe("보던 폴더");
  });

  it("화면을 다시 그려 버린 서랍은 창 폭이 바뀌어도 아무것도 하지 않아야 한다", () => {
    const { control, resize, lifetime } = setup();
    control.open();
    lifetime.abort();

    resize(false);

    expect(control.isOpen()).toBe(true);
  });
});
