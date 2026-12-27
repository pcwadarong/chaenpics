import { loadPlace, type Place, placeUrl, type SavedPlace, savePlace } from "./route.ts";

/**
 * 브라우저의 뒤로가기, 앞으로가기를 화면에 잇는다. 라우터 라이브러리 없이 History API만 쓴다(web/README "주소와 뒤로가기").
 *
 * 히스토리 한 칸은 둘 중 하나다.
 * - 화면 칸: 폴더, 검색, 사진 크게 보기처럼 주소가 있는 곳. `n === base`
 * - 창 칸: 화면 위에 뜬 창(확인 창, 내보내기, 서랍)이나 고르는 중. 주소는 밑의 화면과 같고 `n > base`
 *
 * 창 칸이 있어서 뒤로가기는 창만 닫고, 창을 닫기 버튼이나 Esc로 닫으면 그 칸을 뒤로 걷어 낸다.
 * `n`은 히스토리에서의 자리라 두 칸의 `n` 차이가 곧 `history.go`에 넘길 값이다. 새 칸을 넣으면 앞쪽 칸은 브라우저가 버린다.
 */
type Entry = { chaenpics: 1; n: number; base: number; place: SavedPlace; scroll: number };

export type HistoryLike = {
  readonly state: unknown;
  pushState(data: unknown, unused: string, url?: string): void;
  replaceState(data: unknown, unused: string, url?: string): void;
  go(delta: number): void;
};

export type NavDeps = {
  history: HistoryLike;
  /** `popstate`를 보내는 곳(window). */
  events: EventTarget;
  pathname: () => string;
  /** 지금 세로 자리. 이 앱의 화면이 내려가 있으면(목록을 다시 받는 중) `null`이라 적지 않는다. */
  scrollY: () => number | null;
  /** state가 없거나 주소와 맞지 않을 때 주소로 읽은 곳. 없는 사진이면 부르는 쪽이 목록으로 바꿔 준다. */
  fresh: () => Place;
  /** 이 곳을 그린다. `scroll`은 돌아왔을 때 둘 세로 자리다. 같은 화면이면 다시 그리지 않아도 된다. */
  render: (place: Place, scroll: number) => void;
  signal: AbortSignal;
};

export type Layer = { done: () => void };

export type Nav = {
  place: () => Place;
  /** 다른 화면으로 간다. 열린 창은 닫고 고른 것은 푼다. */
  push: (place: Place) => void;
  /** 같은 화면에서 바뀐 것(거르기, 검색어, 넘긴 사진)을 히스토리를 쌓지 않고 적는다. 다시 그리지 않는다. */
  replace: (place: Place) => void;
  /** 화면의 닫기, 취소. 앞 화면이 이 사이트 안에 있으면 뒤로가기와 같고, 없으면(주소로 바로 옴) `fallback`으로 바꾼다. */
  back: (fallback: Place) => void;
  /** 창을 열었다. `close`는 뒤로가기로 닫을 때 부르고, 닫을 수 없으면 `false`를 돌려준다. 앱이 직접 닫았으면 `done`을 부른다. */
  layer: (close: () => boolean) => Layer;
};

/** 스크롤이 멈춘 뒤 보던 자리를 state에 적기까지. 목록을 다시 받거나 새로고침해도 그 자리로 돌아온다. */
const SCROLL_SAVE_MS = 500;

/** 우리가 부른 `history.go`의 popstate가 오지 않을 때(이미 그 칸에 있음) 기다림을 푸는 시간. */
const SETTLE_MS = 1000;

/**
 * 같은 화면의 바뀜을 히스토리에 적는 간격. 사파리는 `replaceState`를 30초에 100번 넘게 부르면 오류를 낸다.
 * 한글을 치거나 →를 누르고 있으면 그보다 잦아서, 첫 번째는 바로 적고 그 뒤는 모아서 적는다.
 */
export const WRITE_MS = 350;

export function createNav(deps: NavDeps): Nav & { start: () => void } {
  const { history } = deps;
  /** 브라우저가 있는(또는 기다리는 이동이 끝나면 있을) 칸. */
  let at: Entry;
  /** 지금 그린 화면의 칸. */
  let base: Entry;
  const layers: { n: number | null; close: () => boolean }[] = [];
  /** 우리가 부른 `history.go`를 기다리는 중이면 그 결과를 어떻게 다룰지. 그동안 들어온 일은 줄을 세운다. */
  let pending: { ignore: boolean; timer: ReturnType<typeof setTimeout> } | null = null;
  const queue: (() => void)[] = [];
  /** 화면 칸마다 떠날 때의 세로 자리. 새로고침 뒤에는 state의 `scroll`을 쓴다. */
  const scrolls = new Map<number, number>();
  /** 화면 칸마다 마지막 곳. 모아 적는 중에 떠나도 돌아오면 이것으로 그린다. */
  const places = new Map<number, SavedPlace>();
  let lastWrite = Number.NEGATIVE_INFINITY;
  let trailing: ReturnType<typeof setTimeout> | null = null;

  const entryOf = (n: number, baseN: number, place: SavedPlace, scroll = 0): Entry => ({ chaenpics: 1, n, base: baseN, place, scroll });
  const placeOf = (entry: Entry) => loadPlace(entry.place) ?? deps.fresh();
  const topLayer = () => layers.findLast((layer) => layer.n !== null);

  /** 브라우저가 거절해도(잦은 호출) 화면은 그대로 둔다. 메모리의 `places`가 남아 있다. */
  function write(kind: "push" | "replace", url?: string, flush?: Entry) {
    if (trailing !== null) clearTimeout(trailing);
    trailing = null;
    lastWrite = Date.now();
    try {
      // 모아 두던 것이 있으면 새 칸을 넣기 전에 지금 칸에 적는다.
      if (flush !== undefined) history.replaceState(flush, "", placeUrl(placeOf(flush)));
      if (kind === "push") history.pushState(at, "", url);
      else history.replaceState(at, "", url);
    } catch (error) {
      console.error(error);
    }
  }

  function writeSoon(url: string) {
    if (trailing !== null) return;
    const wait = lastWrite + WRITE_MS - Date.now();
    if (wait <= 0) return write("replace", url);
    trailing = setTimeout(() => write("replace", placeUrl(placeOf(at))), wait);
  }

  function run(job: () => void) {
    if (pending === null) job();
    else queue.push(job);
  }

  function drain() {
    while (pending === null && queue.length > 0) queue.shift()?.();
  }

  function travel(delta: number, ignore: boolean) {
    const timer = setTimeout(() => {
      pending = null;
      drain();
    }, SETTLE_MS);
    pending = { ignore, timer };
    history.go(delta);
  }

  /** 걷어 낼 창 칸이 있으면 뒤로 간다. */
  function sync() {
    run(() => {
      const target = topLayer()?.n ?? base.n;
      if (at.n > target) travel(target - at.n, true);
    });
  }

  function saveScroll() {
    const scroll = deps.scrollY();
    if (scroll !== null) {
      scrolls.set(base.n, scroll);
      at = { ...at, scroll };
    }
    write("replace", placeUrl(placeOf(at)));
  }

  function closeLayers() {
    while (layers.length > 0) layers.pop()?.close();
  }

  function start() {
    const saved = readEntry(history.state);
    const place = saved === null ? null : loadPlace(saved.place);
    if (saved === null || place === null || placeUrl(place) !== deps.pathname()) {
      const fresh = deps.fresh();
      at = base = entryOf(0, 0, savePlace(fresh));
      write("replace", placeUrl(fresh));
      places.set(0, at.place);
      deps.render(fresh, 0);
    } else {
      at = saved;
      base = entryOf(saved.base, saved.base, saved.place, saved.scroll);
      places.set(base.n, base.place);
      deps.render(place, saved.scroll);
      // 창이 열린 채 새로고침했으면 창은 없다. 남은 창 칸을 걷어 낸다.
      if (saved.n > saved.base) travel(saved.base - saved.n, true);
    }
    active = nav;
    deps.events.addEventListener("popstate", onPop, { signal: deps.signal });
    let scrolled: ReturnType<typeof setTimeout> | undefined;
    deps.events.addEventListener(
      "scroll",
      () => {
        clearTimeout(scrolled);
        scrolled = setTimeout(() => {
          const scroll = deps.scrollY();
          if (pending !== null || scroll === null || scroll === at.scroll) return;
          scrolls.set(base.n, scroll);
          at = { ...at, scroll };
          writeSoon(placeUrl(placeOf(at)));
        }, SCROLL_SAVE_MS);
      },
      { signal: deps.signal, passive: true },
    );
    // 새로고침, 탭 닫기. 모아 두던 것과 보던 자리를 적는다.
    deps.events.addEventListener(
      "pagehide",
      () => {
        if (pending === null) saveScroll();
      },
      { signal: deps.signal },
    );
    deps.signal.addEventListener("abort", () => {
      if (active === nav) active = null;
      clearTimeout(scrolled);
      if (pending !== null) clearTimeout(pending.timer);
      // 목록을 다시 받아 그리기 전에, 모아 두던 것(검색어, 넘긴 사진)을 적는다. 보던 자리는 스크롤할 때 적어 두었다.
      if (trailing !== null && pending === null) write("replace", placeUrl(placeOf(at)));
      if (trailing !== null) clearTimeout(trailing);
    });
  }

  function onPop(event: Event) {
    // 모아 두던 것은 떠난 칸의 것이라 지금 칸에 적지 않는다. `places`에는 있다.
    if (trailing !== null) clearTimeout(trailing);
    trailing = null;
    const entry = readEntry((event as PopStateEvent).state);
    if (pending !== null) {
      const { ignore, timer } = pending;
      clearTimeout(timer);
      pending = null;
      if (entry !== null) at = entry;
      if (ignore || entry === null) return drain();
    }
    if (entry === null) return drain();
    // 뒤로 온 만큼 창을 닫는다. 닫을 수 없는 창(보내는 중)이면 그 창의 칸으로 되돌아간다.
    for (let top = topLayer(); top?.n != null && top.n > entry.n; top = topLayer()) {
      layers.pop();
      if (!top.close()) {
        layers.push(top);
        at = entry;
        travel(top.n - entry.n, true);
        return;
      }
    }
    at = entry;
    if (entry.base !== base.n) {
      const leaving = deps.scrollY();
      if (leaving !== null) scrolls.set(base.n, leaving);
      const known = places.get(entry.base);
      base = entryOf(entry.base, entry.base, known ?? entry.place, entry.scroll);
      if (known !== undefined && entry.n === entry.base && JSON.stringify(known) !== JSON.stringify(entry.place)) {
        at = { ...at, place: known };
        write("replace", placeUrl(placeOf(at)));
      }
      deps.render(placeOf(base), scrolls.get(entry.base) ?? entry.scroll);
    }
    // 앞으로가기로 이미 닫힌 창의 칸에 왔다. 창은 다시 열지 않고(저장이 다시 일어나면 안 된다) 그 칸을 지나친다.
    sync();
    drain();
  }

  const nav: Nav & { start: () => void } = {
    start,
    place: () => placeOf(base),
    push(place) {
      closeLayers();
      sync();
      run(() => {
        saveScroll();
        at = base = entryOf(base.n + 1, base.n + 1, savePlace(place));
        for (const n of places.keys()) if (n >= base.n) places.delete(n);
        places.set(base.n, base.place);
        write("push", placeUrl(place));
        deps.render(place, 0);
      });
    },
    replace(place) {
      run(() => {
        const saved = savePlace(place);
        base = { ...base, place: saved };
        at = { ...at, place: saved };
        places.set(base.n, saved);
        writeSoon(placeUrl(place));
      });
    },
    back(fallback) {
      closeLayers();
      sync();
      run(() => {
        if (base.n > 0) {
          travel(base.n - 1 - at.n, false);
          return;
        }
        at = base = { ...base, place: savePlace(fallback), scroll: 0 };
        places.set(base.n, base.place);
        write("replace", placeUrl(fallback));
        deps.render(fallback, 0);
      });
    },
    layer(close) {
      const layer: { n: number | null; close: () => boolean } = { n: null, close };
      layers.push(layer);
      run(() => {
        if (!layers.includes(layer)) return;
        const below = at;
        layer.n = at.n + 1;
        at = { ...at, n: layer.n };
        write("push", undefined, trailing === null ? undefined : below);
      });
      return {
        done() {
          const index = layers.indexOf(layer);
          if (index === -1) return;
          layers.splice(index, 1);
          sync();
        },
      };
    },
  };
  return nav;
}

function readEntry(state: unknown): Entry | null {
  if (typeof state !== "object" || state === null) return null;
  const entry = state as Partial<Entry>;
  if (entry.chaenpics !== 1 || typeof entry.n !== "number" || typeof entry.base !== "number" || entry.place === undefined) return null;
  return { chaenpics: 1, n: entry.n, base: entry.base, place: entry.place, scroll: typeof entry.scroll === "number" ? entry.scroll : 0 };
}

/** 지금 그려 둔 앱의 히스토리. 창을 여는 모듈이 앱을 몰라도 `trackDialog`로 이어 붙인다. */
let active: Nav | null = null;

/**
 * 모달 창을 히스토리에 잇는다. 뒤로가기는 Esc와 같게 `cancel`을 먼저 보내, 보내는 중이라 막아 둔 창은 그대로 둔다.
 * 닫기 버튼이나 Esc로 닫으면 창 칸을 걷어 낸다. 앱을 그리기 전(로그인 화면)에는 아무것도 하지 않는다.
 */
export function trackDialog(dialog: HTMLDialogElement) {
  const layer = active?.layer(() => {
    if (!dialog.open) return true;
    const cancel = new Event("cancel", { cancelable: true });
    if (!dialog.dispatchEvent(cancel)) return false;
    dialog.close();
    return true;
  });
  if (layer !== undefined) dialog.addEventListener("close", () => layer.done(), { once: true });
}
