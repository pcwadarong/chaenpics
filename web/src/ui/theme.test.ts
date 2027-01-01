import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { applyTheme, bindThemeSelect, createTheme, readTheme, saveTheme, THEME_KEY, type ThemeChoice } from "./theme.ts";

/** 저장소 흉내. `broken`이면 읽고 쓸 때 던진다(쿠키를 막은 사파리, 용량 부족). */
function fakeStorage(initial: Record<string, string> = {}, broken = false) {
  const items = new Map(Object.entries(initial));
  const guard = () => {
    if (broken) throw new DOMException("막혔어요", "SecurityError");
  };
  return {
    items,
    getItem: (key: string) => {
      guard();
      return items.get(key) ?? null;
    },
    setItem: (key: string, value: string) => {
      guard();
      items.set(key, value);
    },
    removeItem: (key: string) => {
      guard();
      items.delete(key);
    },
  } as unknown as Storage & { items: Map<string, string> };
}

/** html과 index.html의 주소창 색 두 개만 흉내 낸다. */
function fakeDocument() {
  const html = new Map<string, string>();
  const meta = (scheme: string) => {
    const attrs = new Map([
      ["data-scheme", scheme],
      ["media", `(prefers-color-scheme: ${scheme})`],
    ]);
    return {
      getAttribute: (name: string) => attrs.get(name) ?? null,
      setAttribute: (name: string, value: string) => void attrs.set(name, value),
    };
  };
  const metas = [meta("light"), meta("dark")];
  return {
    documentElement: {
      setAttribute: (name: string, value: string) => void html.set(name, value),
      removeAttribute: (name: string) => void html.delete(name),
    },
    querySelectorAll: () => metas,
    state: () => ({ theme: html.get("data-theme") ?? null, media: metas.map((m) => m.getAttribute("media")) }),
  };
}

describe("저장과 읽기", () => {
  it("저장한 라이트와 다크를 읽는다", () => {
    expect(readTheme(fakeStorage({ [THEME_KEY]: "light" }))).toBe("light");
    expect(readTheme(fakeStorage({ [THEME_KEY]: "dark" }))).toBe("dark");
  });

  it("없거나 모르는 값이면 시스템이다", () => {
    expect(readTheme(fakeStorage())).toBe("system");
    for (const value of ["blue", "Dark", "", "system", "null"]) expect(readTheme(fakeStorage({ [THEME_KEY]: value }))).toBe("system");
  });

  it("저장소를 못 쓰면 시스템이고 저장은 실패로 알린다", () => {
    expect(readTheme(fakeStorage({}, true))).toBe("system");
    expect(readTheme(null)).toBe("system");
    expect(saveTheme(fakeStorage({}, true), "dark")).toBe(false);
    expect(saveTheme(null, "dark")).toBe(false);
  });

  it("시스템을 고르면 저장한 값을 지운다", () => {
    const storage = fakeStorage();
    saveTheme(storage, "dark");
    expect(storage.items.get(THEME_KEY)).toBe("dark");
    saveTheme(storage, "system");
    expect(storage.items.has(THEME_KEY)).toBe(false);
  });
});

describe("html에 걸기", () => {
  it("고르면 data-theme과 주소창 색을 고른 쪽으로, 시스템이면 원래대로 둔다", () => {
    const doc = fakeDocument();
    applyTheme(doc, "dark");
    expect(doc.state()).toEqual({ theme: "dark", media: ["not all", "all"] });
    applyTheme(doc, "light");
    expect(doc.state()).toEqual({ theme: "light", media: ["all", "not all"] });
    applyTheme(doc, "system");
    expect(doc.state()).toEqual({ theme: null, media: ["(prefers-color-scheme: light)", "(prefers-color-scheme: dark)"] });
  });

  it("light-dark()를 모르면 고른 값은 그대로 걸고 주소창 색은 밝은 쪽으로 둔다", () => {
    const doc = fakeDocument();
    for (const choice of ["dark", "light"] as const) {
      applyTheme(doc, choice, false);
      expect(doc.state()).toEqual({ theme: choice, media: ["all", "not all"] });
    }
    applyTheme(doc, "system", false);
    expect(doc.state()).toEqual({ theme: null, media: ["all", "not all"] });
  });

  it("theme-boot.js는 첫 그리기 전에 applyTheme과 같게 건다", () => {
    const boot = readFileSync(new URL("../../public/theme-boot.js", import.meta.url), "utf8");
    const cases: (Record<string, string> | "broken")[] = [
      {},
      { [THEME_KEY]: "light" },
      { [THEME_KEY]: "dark" },
      { [THEME_KEY]: "blue" },
      "broken",
    ];
    // `CSS`가 아예 없는 것도 모르는 쪽으로 친다.
    const browsers = [
      { lightDark: true, css: { supports: () => true } },
      { lightDark: false, css: { supports: () => false } },
      { lightDark: false, css: undefined },
    ];
    for (const { lightDark, css } of browsers) {
      for (const stored of cases) {
        const storage = stored === "broken" ? fakeStorage({}, true) : fakeStorage(stored);
        const booted = fakeDocument();
        new Function("localStorage", "document", "CSS", boot)(storage, booted, css);
        const expected = fakeDocument();
        applyTheme(expected, readTheme(storage), lightDark);
        expect(booted.state(), JSON.stringify({ stored, lightDark })).toEqual(expected.state());
      }
    }
  });
});

describe("바뀜 따라가기", () => {
  function setup(stored: Record<string, string> = {}, lightDark = true) {
    const storage = fakeStorage(stored);
    const doc = fakeDocument();
    const media = Object.assign(new EventTarget(), { matches: false });
    const events = new EventTarget();
    const theme = createTheme({ doc, storage, media, events, lightDark });
    let calls = 0;
    theme.subscribe(() => calls++);
    /** 다른 탭이 저장소를 바꿨다. */
    const otherTab = (key: string | null, value?: ThemeChoice) => {
      if (key === null) storage.items.clear();
      else if (value !== undefined) storage.items.set(key, value);
      events.dispatchEvent(Object.assign(new Event("storage"), { key }));
    };
    const systemTurns = (dark: boolean) => {
      media.matches = dark;
      media.dispatchEvent(new Event("change"));
    };
    return { theme, doc, storage, otherTab, systemTurns, calls: () => calls };
  }

  it("만들 때 저장된 값을 건다", () => {
    const { doc, theme } = setup({ [THEME_KEY]: "dark" });
    expect(theme.choice()).toBe("dark");
    expect(doc.state().theme).toBe("dark");
  });

  it("고르면 저장하고 걸고 알린다", () => {
    const { theme, doc, storage, calls } = setup();
    theme.set("dark");
    expect(storage.items.get(THEME_KEY)).toBe("dark");
    expect(doc.state().theme).toBe("dark");
    expect(calls()).toBe(1);
    theme.set("dark");
    expect(calls()).toBe(1);
  });

  it("시스템이면 시스템 설정이 바뀌는 대로 보이는 쪽이 바뀐다", () => {
    const { theme, systemTurns, calls, doc } = setup();
    expect(theme.shown()).toBe("light");
    systemTurns(true);
    expect(theme.shown()).toBe("dark");
    expect(calls()).toBe(1);
    // 색은 CSS가 따라가서 html에는 아무것도 걸지 않는다.
    expect(doc.state().theme).toBeNull();
  });

  it("고른 값은 시스템 설정이 바뀌어도 그대로다", () => {
    const { theme, systemTurns } = setup({ [THEME_KEY]: "light" });
    systemTurns(true);
    expect(theme.shown()).toBe("light");
  });

  it("light-dark()를 모르면 다크를 고르거나 시스템이 다크여도 보이는 쪽은 라이트다", () => {
    const { theme, systemTurns, doc, storage } = setup({}, false);
    systemTurns(true);
    expect(theme.shown()).toBe("light");
    theme.set("dark");
    expect(theme.shown()).toBe("light");
    // 고른 값은 그대로 저장하고 건다. 브라우저를 올리면 그때 다크로 보인다.
    expect(theme.choice()).toBe("dark");
    expect(storage.items.get(THEME_KEY)).toBe("dark");
    expect(doc.state()).toEqual({ theme: "dark", media: ["all", "not all"] });
  });

  it("다른 탭에서 바꾸거나 저장소를 비우면 따라간다", () => {
    const { theme, doc, otherTab, calls } = setup();
    otherTab(THEME_KEY, "dark");
    expect(theme.choice()).toBe("dark");
    expect(doc.state().theme).toBe("dark");
    otherTab("다른 열쇠", "light");
    expect(theme.choice()).toBe("dark");
    otherTab(null);
    expect(theme.choice()).toBe("system");
    expect(doc.state().theme).toBeNull();
    expect(calls()).toBe(2);
  });

  it("사이드바 고르기 칸은 다른 탭에서 바꾼 값을 따라가고, 다시 그린 뒤의 지난 칸은 놓는다", () => {
    const { theme, otherTab } = setup();
    const select = Object.assign(new EventTarget(), { value: "" });
    const lifetime = new AbortController();
    bindThemeSelect(select, theme, lifetime.signal);
    expect(select.value).toBe("system");
    otherTab(THEME_KEY, "dark");
    expect(select.value).toBe("dark");
    otherTab(null);
    expect(select.value).toBe("system");
    // 이 칸에서 고르면 건다.
    select.value = "light";
    select.dispatchEvent(new Event("change"));
    expect(theme.choice()).toBe("light");
    lifetime.abort();
    otherTab(THEME_KEY, "dark");
    expect(select.value).toBe("light");
  });
});

/** tokens.css의 `--이름: light-dark(밝은, 어두운)`을 읽는다. 시험이 보는 값과 화면이 쓰는 값이 같은 파일에서 나온다. */
function readTokens() {
  const css = readFileSync(new URL("../styles/tokens.css", import.meta.url), "utf8");
  const pairs = new Map<string, { light: string; dark: string }>();
  for (const [, name = "", light = "", dark = ""] of css.matchAll(/--([\w-]+):\s*light-dark\((#[0-9a-f]{6}),\s*(#[0-9a-f]{6})\)/g)) {
    pairs.set(name, { light, dark });
  }
  const fallbackBlock = css.slice(css.indexOf("@supports not"));
  const fallback = new Map([...fallbackBlock.matchAll(/--([\w-]+):\s*(#[0-9a-f]{6});/g)].map(([, name, value]) => [name, value]));
  return { pairs, fallback, css };
}

const luminance = (hex: string) => {
  const [r = 0, g = 0, b = 0] = [1, 3, 5].map((i) => {
    const c = Number.parseInt(hex.slice(i, i + 2), 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const contrast = (a: string, b: string) => {
  const [hi = 0, lo = 0] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};
/** `fg`를 `alpha`만큼 `bg` 위에 얹은 색. 옅은 바탕(ink 7%, 12%)을 잴 때 쓴다. */
const over = (fg: string, alpha: number, bg: string) =>
  `#${[1, 3, 5]
    .map((i) => Math.round(Number.parseInt(fg.slice(i, i + 2), 16) * alpha + Number.parseInt(bg.slice(i, i + 2), 16) * (1 - alpha)))
    .map((n) => n.toString(16).padStart(2, "0"))
    .join("")}`;

describe("색 토큰", () => {
  const { pairs, fallback } = readTokens();

  it("밝은 값은 다크를 넣기 전과 같다", () => {
    const before: Record<string, string> = {
      ink: "#1a1a1a",
      paper: "#f5f5f3",
      // 전의 --white
      surface: "#ffffff",
      "on-ink": "#ffffff",
      pencil: "#555555",
      line: "#dcdcd8",
      // 빈 사진 칸 글자는 전에 pencil이었다.
      "on-line": "#555555",
      accent: "#85ced1",
      red: "#c93a15",
      // 선택 바는 전에 ink 바탕에 흰 글자, 창은 전에 paper 바탕이었다.
      bar: "#1a1a1a",
      "on-bar": "#ffffff",
      window: "#f5f5f3",
    };
    expect(Object.fromEntries([...pairs].map(([name, { light }]) => [name, light]))).toEqual(before);
    // light-dark()를 모르는 브라우저가 쓰는 값도 같다.
    for (const [name, value] of Object.entries(before)) expect(fallback.get(name), name).toBe(value);
  });

  it("어두운 값은 docs/DESIGN.md의 표(앱과 같은 값)와 같다", () => {
    const dark = Object.fromEntries([...pairs].map(([name, { dark }]) => [name, dark]));
    expect(dark).toEqual({
      ink: "#ecebe6",
      paper: "#161615",
      surface: "#1f1f1d",
      "on-ink": "#161615",
      pencil: "#a09f99",
      line: "#3a3a37",
      // 어두운 화면에서 pencil은 line 위에서 4.3:1이라 ink 값이다.
      "on-line": "#ecebe6",
      accent: "#2d6b6e",
      red: "#e25c3c",
      bar: "#2c2c2a",
      "on-bar": "#ecebe6",
      // 창은 어두운 화면에서 bar만큼 밝혀 테두리 없이 뒤판과 갈린다.
      window: "#2c2c2a",
    });
  });

  for (const scheme of ["light", "dark"] as const) {
    const c = (name: string) => {
      const pair = pairs.get(name);
      if (pair === undefined) throw new Error(`${name} 토큰이 없어요`);
      return pair[scheme];
    };
    it(`${scheme}: 글자는 4.5:1, 아이콘과 버튼 경계는 3:1을 넘는다`, () => {
      const text: [string, string, string][] = [
        ["본문", c("ink"), c("paper")],
        ["카드 글자", c("ink"), c("surface")],
        ["창 글자", c("ink"), c("window")],
        ["보조 글자", c("pencil"), c("paper")],
        ["카드 보조 글자", c("pencil"), c("surface")],
        ["창 보조 글자", c("pencil"), c("window")],
        ["검색칸 글자(옅은 바탕)", c("pencil"), over(c("ink"), 0.07, c("paper"))],
        ["고른 나무 줄", c("ink"), over(c("ink"), 0.12, c("paper"))],
        ["ink 버튼 글자", c("on-ink"), c("ink")],
        ["삭제 버튼 글자", c("on-ink"), c("red")],
        ["고른 칩과 주요 버튼 글자", c("ink"), c("accent")],
        ["선택 바 글자", c("on-bar"), c("bar")],
        ["빈 사진 칸 글자", c("on-line"), c("line")],
        ["창 안 칸의 글자", c("ink"), c("surface")],
        ["창 안 보조 버튼 글자(옅은 바탕)", c("ink"), over(c("ink"), 0.07, c("window"))],
      ];
      const marks: [string, string, string][] = [
        ["선택 바 위 삭제 버튼", c("red"), c("bar")],
        ["초점 테두리", c("ink"), c("paper")],
        ["선택 바 위 초점 테두리", c("on-bar"), c("bar")],
        ["주요 버튼 테두리", c("ink"), c("paper")],
      ];
      for (const [what, fg, bg] of text) expect(contrast(fg, bg), what).toBeGreaterThanOrEqual(4.5);
      for (const [what, fg, bg] of marks) expect(contrast(fg, bg), what).toBeGreaterThanOrEqual(3);
    });
  }

  it("light-dark()를 모르는 브라우저는 다크를 골라도 color-scheme이 light다", () => {
    const { css } = readTokens();
    const block = css.slice(css.indexOf("@supports not"));
    // 고른 값의 규칙(`:root[data-theme="dark"]`)과 무게가 같고 뒤에 있어야 덮는다.
    expect(block).toMatch(/:root,\s*:root\[data-theme\]\s*\{\s*color-scheme: light;\s*\}/);
    expect(css.indexOf(':root[data-theme="dark"]')).toBeLessThan(css.indexOf("@supports not"));
  });

  it("app.css는 색을 바로 적지 않고 토큰을 쓴다", () => {
    const css = readFileSync(new URL("../styles/app.css", import.meta.url), "utf8");
    const literals = [...css.matchAll(/#[0-9a-fA-F]{3,8}\b|rgba?\([^)]*\)|(?<![-\w])(?:white|black)(?![-\w])/g)].map(([found]) => found);
    // 남은 것은 창의 뒤판뿐이다. 테마와 상관없고, ::backdrop은 옛 브라우저에서 :root의 변수를 물려받지 않는다.
    expect(literals.filter((found) => !/^rgb\(26 26 26 \/ 0\.[46]\)$/.test(found))).toEqual([]);
  });
});
