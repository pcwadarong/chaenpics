import { afterEach, describe, expect, it, vi } from "vitest";
import { NO_FILTER } from "../folders/folderDetail.ts";
import { createNav, type HistoryLike, WRITE_MS } from "./history.ts";
import { type Place, placeUrl, type View } from "./route.ts";

/**
 * 브라우저 히스토리 흉내. 새 칸을 넣으면 앞쪽 칸을 버리고, `go`는 나중에 popstate를 보낸다(브라우저도 비동기다).
 * 뒤로가기, 앞으로가기 버튼은 `press`로 누른다.
 */
class FakeHistory extends EventTarget implements HistoryLike {
  entries: { state: unknown; url: string }[] = [];
  index = 0;
  /** 사파리처럼 너무 잦은 호출을 거절한다. */
  refuse: "none" | "push" | "all" = "none";
  goCalls: number[] = [];
  constructor(url: string, state: unknown = null) {
    super();
    this.entries = [{ state, url }];
  }
  get state() {
    return this.entries[this.index]?.state ?? null;
  }
  get url() {
    return this.entries[this.index]?.url ?? "";
  }
  pushState(state: unknown, _: string, url = this.url) {
    if (this.refuse !== "none") throw new DOMException("too many calls", "SecurityError");
    this.entries.splice(this.index + 1, Infinity, { state: structuredClone(state), url });
    this.index += 1;
  }
  replaceState(state: unknown, _: string, url = this.url) {
    if (this.refuse === "all") throw new DOMException("too many calls", "SecurityError");
    this.entries[this.index] = { state: structuredClone(state), url };
  }
  go(delta: number) {
    this.goCalls.push(delta);
    setTimeout(() => this.press(delta), 0);
  }
  press(delta: number) {
    const next = this.index + delta;
    if (next < 0 || next >= this.entries.length || delta === 0) return;
    this.index = next;
    this.dispatchEvent(Object.assign(new Event("popstate"), { state: this.state }));
  }
  /** 브라우저의 뒤로가기 목록(현재 칸까지). */
  urls() {
    return this.entries.slice(0, this.index + 1).map((entry) => entry.url);
  }
}

const home: Place = { view: { kind: "home" }, photo: null };
const folder = (folderId: string): View => ({ kind: "folder", folderId, filter: NO_FILTER });
const at = (folderId: string): Place => ({ view: folder(folderId), photo: null });
const photo = (folderId: string, id: string): Place => ({ view: folder(folderId), photo: id });

const controllers: AbortController[] = [];
afterEach(() => {
  for (const controller of controllers.splice(0)) controller.abort();
});

/** 한 번 돌고 나면 기다리던 popstate가 모두 온다. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 5));

function setup(url = "/", state: unknown = null, fresh: Place = home) {
  const history = new FakeHistory(url, state);
  const rendered: { url: string; scroll: number }[] = [];
  let scrollY = 0;
  const controller = new AbortController();
  controllers.push(controller);
  const nav = createNav({
    history,
    events: history,
    pathname: () => history.url,
    scrollY: () => scrollY,
    fresh: () => fresh,
    render: (place, scroll) => {
      rendered.push({ url: placeUrl(place), scroll });
      scrollY = scroll;
    },
    signal: controller.signal,
  });
  nav.start();
  return {
    history,
    nav,
    rendered,
    controller,
    scrollTo: (y: number) => {
      scrollY = y;
    },
    last: () => rendered.at(-1),
  };
}

/** 뒤로가기로 닫히는 창. `locked`면 보내는 중이라 닫히지 않는다. */
function fakeDialog(nav: ReturnType<typeof setup>["nav"]) {
  const dialog = { open: true, locked: false, layer: null as ReturnType<typeof nav.layer> | null };
  dialog.layer = nav.layer(() => {
    if (dialog.locked) return false;
    dialog.open = false;
    return true;
  });
  return {
    dialog,
    /** 닫기 버튼, Esc. */
    closeByUi: () => {
      dialog.open = false;
      dialog.layer?.done();
    },
  };
}

describe("화면을 옮기면 히스토리에 쌓인다", () => {
  it("폴더 → 하위 폴더 → 사진 → 세 장 넘기기 → 뒤로가기 한 번이면 하위 폴더 목록", async () => {
    const { history, nav, last, scrollTo } = setup("/");
    nav.push(at("trip"));
    scrollTo(300);
    nav.push(at("jeju"));
    scrollTo(1200);
    nav.push(photo("jeju", "p1"));
    for (const id of ["p2", "p3", "p4"]) nav.replace(photo("jeju", id));
    await new Promise((resolve) => setTimeout(resolve, WRITE_MS + 20));
    expect(history.urls()).toEqual(["/", "/folders/trip", "/folders/jeju", "/photos/p4"]);

    history.press(-1);
    expect(last()).toEqual({ url: "/folders/jeju", scroll: 1200 });
    history.press(-1);
    expect(last()).toEqual({ url: "/folders/trip", scroll: 300 });
    history.press(1);
    expect(last()).toEqual({ url: "/folders/jeju", scroll: 1200 });
    history.press(1);
    // 마지막으로 넘긴 사진으로 다시 연다.
    expect(last()?.url).toBe("/photos/p4");
  });

  it("넘긴 사진을 히스토리에 다 적기 전에 뒤로 갔다 와도 마지막에 본 사진이다", () => {
    const { history, nav, last } = setup("/folders/jeju", null, at("jeju"));
    nav.push(photo("jeju", "p1"));
    for (const id of ["p2", "p3", "p4"]) nav.replace(photo("jeju", id));
    history.press(-1);
    expect(last()?.url).toBe("/folders/jeju");
    history.press(1);
    expect(last()?.url).toBe("/photos/p4");
    expect(history.url).toBe("/photos/p4");
  });

  it("같은 화면의 바뀜(거르기, 검색어)은 쌓지 않고 state에만 적는다", () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    nav.replace({ view: { kind: "folder", folderId: "trip", filter: { favoritesOnly: true, tagIds: new Set(["t1"]) } }, photo: null });
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
    expect(nav.place().view).toMatchObject({ kind: "folder", filter: { favoritesOnly: true, tagIds: new Set(["t1"]) } });
  });

  it("주소에는 id만 있고 검색어는 state에만 있다", () => {
    const { history, nav } = setup("/");
    nav.push({
      view: { kind: "search", text: "애월 강아지", off: new Set(), scopeId: null, openedIn: null, back: { kind: "home" } },
      photo: null,
    });
    expect(history.url).toBe("/search");
    expect(JSON.stringify(history.state)).toContain("애월 강아지");
  });
});

describe("닫기와 취소", () => {
  it("사진의 닫기는 앞 화면이 있으면 뒤로가기와 같다", async () => {
    const { history, nav, last } = setup("/folders/jeju", null, at("jeju"));
    nav.push(photo("jeju", "p1"));
    nav.back(at("jeju"));
    await settle();
    expect(history.urls()).toEqual(["/folders/jeju"]);
    expect(last()?.url).toBe("/folders/jeju");
  });

  it("주소로 바로 들어와 앞 화면이 없으면 사이트 밖이 아니라 그 목록으로 간다", () => {
    const { history, nav, last } = setup("/photos/p1", null, photo("jeju", "p1"));
    nav.back(at("jeju"));
    expect(history.urls()).toEqual(["/folders/jeju"]);
    expect(last()?.url).toBe("/folders/jeju");
  });
});

describe("화면 위에 뜬 창", () => {
  it("뒤로가기는 창만 닫고 화면은 그대로다", async () => {
    const { history, nav, rendered } = setup("/");
    nav.push(at("trip"));
    const before = rendered.length;
    const { dialog } = fakeDialog(nav);
    expect(history.urls()).toEqual(["/", "/folders/trip", "/folders/trip"]);
    history.press(-1);
    expect(dialog.open).toBe(false);
    expect(rendered.length).toBe(before);
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
  });

  it("닫기 버튼으로 닫으면 창 칸을 걷어 내서 다음 뒤로가기가 앞 화면으로 간다", async () => {
    const { history, nav, last } = setup("/");
    nav.push(at("trip"));
    fakeDialog(nav).closeByUi();
    await settle();
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
    history.press(-1);
    expect(last()?.url).toBe("/");
  });

  it("보내는 중이라 닫을 수 없는 창은 뒤로가기에도 열려 있고 창 칸으로 돌아간다", async () => {
    const { history, nav, rendered } = setup("/");
    nav.push(at("trip"));
    const before = rendered.length;
    const { dialog } = fakeDialog(nav);
    dialog.locked = true;
    history.press(-1);
    await settle();
    expect(dialog.open).toBe(true);
    expect(rendered.length).toBe(before);
    expect(history.index).toBe(2);
    // 다 보내면 평소처럼 닫힌다.
    dialog.locked = false;
    history.press(-1);
    expect(dialog.open).toBe(false);
  });

  it("고르는 중 위의 확인 창: 뒤로가기 한 번에 창, 한 번 더에 고르기가 풀린다", () => {
    const { history, nav, last } = setup("/");
    nav.push(at("trip"));
    const picking = fakeDialog(nav);
    const sheet = fakeDialog(nav);
    history.press(-1);
    expect([sheet.dialog.open, picking.dialog.open]).toEqual([false, true]);
    history.press(-1);
    expect(picking.dialog.open).toBe(false);
    expect(last()?.url).toBe("/folders/trip");
    history.press(-1);
    expect(last()?.url).toBe("/");
  });

  it("앞으로가기로 닫힌 창의 칸에 와도 창은 다시 열리지 않고(저장도 다시 없다) 그 칸을 지나친다", async () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    let closed = 0;
    nav.layer(() => {
      closed += 1;
      return true;
    });
    history.press(-1);
    history.press(1);
    await settle();
    // 창을 여는 길은 nav에 없다. 닫힌 창은 한 번만 닫혔고, 브라우저는 화면 칸으로 돌아와 있다.
    expect(closed).toBe(1);
    expect(history.index).toBe(1);
  });

  it("창이 열린 채 다른 화면으로 가면 창을 닫고 창 칸을 걷어 낸 뒤 쌓는다", async () => {
    const { history, nav, last } = setup("/");
    nav.push(at("trip"));
    const drawer = fakeDialog(nav);
    nav.push(at("jeju"));
    await settle();
    expect(drawer.dialog.open).toBe(false);
    expect(history.urls()).toEqual(["/", "/folders/trip", "/folders/jeju"]);
    expect(last()?.url).toBe("/folders/jeju");
  });

  it("두 창을 잇달아 닫아도 칸을 모두 걷어 낸다", async () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    const picking = fakeDialog(nav);
    const sheet = fakeDialog(nav);
    picking.closeByUi();
    sheet.closeByUi();
    await settle();
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
  });

  it("창 칸을 걷어 내는 중에 연 창은 걷어 낸 뒤에 쌓인다", async () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    fakeDialog(nav).closeByUi();
    const exportPanel = fakeDialog(nav);
    await settle();
    expect(history.urls()).toEqual(["/", "/folders/trip", "/folders/trip"]);
    history.press(-1);
    expect(exportPanel.dialog.open).toBe(false);
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
  });
});

describe("새로고침", () => {
  it("state가 있으면 같은 화면과 보던 자리로 그린다", () => {
    const first = setup("/");
    first.nav.push({ view: { kind: "folder", folderId: "trip", filter: { favoritesOnly: true, tagIds: new Set() } }, photo: null });
    first.scrollTo(640);
    first.history.dispatchEvent(new Event("pagehide"));
    first.controller.abort();
    const state = first.history.state;

    const again = setup("/folders/trip", state);
    expect(again.last()).toEqual({ url: "/folders/trip", scroll: 640 });
    expect(again.nav.place().view).toMatchObject({ filter: { favoritesOnly: true } });
  });

  it("목록을 다시 받아 다시 그려도 스크롤을 멈춘 자리로 돌아온다", async () => {
    const first = setup("/");
    first.nav.push(at("trip"));
    first.scrollTo(900);
    first.history.dispatchEvent(new Event("scroll"));
    await new Promise((resolve) => setTimeout(resolve, 600));
    // 다시 받는 동안 화면이 내려가 스크롤이 0이 되어도 그 값은 적지 않는다.
    first.controller.abort();
    const again = setup("/folders/trip", first.history.state);
    expect(again.last()).toEqual({ url: "/folders/trip", scroll: 900 });
  });

  it("창이 열린 채 새로고침하면 남은 창 칸을 걷어 낸다", async () => {
    const first = setup("/");
    first.nav.push(at("trip"));
    fakeDialog(first.nav);
    first.controller.abort();

    const history = first.history;
    const reloaded = new FakeHistory("", null);
    reloaded.entries = history.entries;
    reloaded.index = history.index;
    const controller = new AbortController();
    controllers.push(controller);
    createNav({
      history: reloaded,
      events: reloaded,
      pathname: () => reloaded.url,
      scrollY: () => 0,
      fresh: () => home,
      render: () => {},
      signal: controller.signal,
    }).start();
    await settle();
    expect(reloaded.urls()).toEqual(["/", "/folders/trip"]);
  });

  it("state가 없으면 주소로 읽고, 모르는 주소는 고쳐 적는다", () => {
    const { history, last } = setup("/nowhere", null, home);
    expect(history.url).toBe("/");
    expect(last()?.url).toBe("/");
  });
});

describe("브라우저가 히스토리 쓰기를 거절할 때(사파리의 호출 한도)", () => {
  it("화면 칸을 넣지 못했으면 닫기가 사이트 밖으로 나가지 않는다", async () => {
    const { history, nav, last } = setup("/folders/jeju", null, at("jeju"));
    history.refuse = "push";
    nav.push(photo("jeju", "p1"));
    expect(last()?.url).toBe("/photos/p1");
    history.refuse = "none";
    nav.back(at("jeju"));
    await settle();
    expect(history.goCalls).toEqual([]);
    expect(history.urls()).toEqual(["/folders/jeju"]);
    expect(last()?.url).toBe("/folders/jeju");
  });

  it("창 칸을 넣지 못했으면 창을 닫아도 밑의 화면에서 한 칸 더 뒤로 가지 않는다", async () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    history.refuse = "push";
    const sheet = fakeDialog(nav);
    history.refuse = "none";
    sheet.closeByUi();
    await settle();
    expect(history.goCalls).toEqual([]);
    expect(history.urls()).toEqual(["/", "/folders/trip"]);
  });

  it("창 칸 없이 연 창도 뒤로가기로 닫힌다", () => {
    const { history, nav, last } = setup("/");
    nav.push(at("trip"));
    history.refuse = "push";
    const sheet = fakeDialog(nav);
    history.refuse = "none";
    history.press(-1);
    expect(sheet.dialog.open).toBe(false);
    expect(last()?.url).toBe("/");
  });
});

describe("쓰기 예산", () => {
  it("30초 안에 많이 적었으면 같은 화면의 바뀜은 미루고, 미룬 것은 창이 비면 적는다", () => {
    vi.useFakeTimers();
    try {
      const { history, nav } = setup("/");
      // 화면을 옮길 때마다 지난 칸의 자리 적기와 새 칸 넣기로 두 번 적는다.
      for (let i = 0; i < 45; i++) nav.push(at(`f${i}`));
      nav.replace({ view: { kind: "folder", folderId: "f44", filter: { favoritesOnly: true, tagIds: new Set() } }, photo: null });
      expect(history.state).toMatchObject({ place: { view: { favoritesOnly: false } } });
      // 화면을 옮기는 push는 미루지 않는다.
      nav.push(at("next"));
      expect(history.url).toBe("/folders/next");
      vi.advanceTimersByTime(31_000);
      history.press(-1);
      expect(history.state).toMatchObject({ place: { view: { favoritesOnly: true } } });
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("창 칸 위에서 바꾼 것", () => {
  it("고르는 중에 거르기를 바꾸고 고르기를 풀어도 화면 칸의 state에 새 거르기가 남는다", async () => {
    const { history, nav } = setup("/");
    nav.push(at("trip"));
    const picking = fakeDialog(nav);
    nav.replace({ view: { kind: "folder", folderId: "trip", filter: { favoritesOnly: true, tagIds: new Set() } }, photo: null });
    picking.closeByUi();
    await settle();
    await new Promise((resolve) => setTimeout(resolve, WRITE_MS + 20));
    expect(history.index).toBe(1);
    expect(history.state).toMatchObject({ place: { view: { favoritesOnly: true } } });
  });
});
