/**
 * 테마(시스템, 라이트, 다크). 색은 styles/tokens.css가 정하고, 여기는 고른 값을 저장하고 html에 건다.
 * 시스템이면 아무것도 걸지 않아 CSS의 color-scheme이 브라우저 설정을 바로 따른다. 고르면 html의 `data-theme`이 그 값이다.
 * 새로 고칠 때 첫 그리기 전에 거는 것은 public/theme-boot.js가 한다. 인라인 스크립트는 CSP가 막아 같은 출처의 파일로 둔다.
 * 저장은 이 브라우저의 localStorage에만 한다. 로그아웃은 사진 정보(IndexedDB, 썸네일 캐시)만 지우고 테마는 남긴다.
 */

export type ThemeChoice = "system" | "light" | "dark";

export const THEME_CHOICES: readonly { value: ThemeChoice; label: string }[] = [
  { value: "system", label: "시스템" },
  { value: "light", label: "라이트" },
  { value: "dark", label: "다크" },
];

/** public/theme-boot.js와 같아야 한다. */
export const THEME_KEY = "chaenpics-theme";

/** 저장된 값을 읽는다. 없거나 모르는 값이거나 저장소를 못 쓰면 시스템이다. */
export function readTheme(storage: Pick<Storage, "getItem"> | null): ThemeChoice {
  try {
    const value = storage?.getItem(THEME_KEY);
    return value === "light" || value === "dark" ? value : "system";
  } catch {
    return "system";
  }
}

/** 시스템이면 지운다. 저장하지 못해도(사생활 보호 창, 용량 부족) 이 탭에는 걸려 있다. */
export function saveTheme(storage: Pick<Storage, "setItem" | "removeItem"> | null, choice: ThemeChoice): boolean {
  if (storage === null) return false;
  try {
    if (choice === "system") storage.removeItem(THEME_KEY);
    else storage.setItem(THEME_KEY, choice);
    return true;
  } catch {
    return false;
  }
}

type Meta = { getAttribute: (name: string) => string | null; setAttribute: (name: string, value: string) => void };
type ThemeDocument = {
  documentElement: { setAttribute: (name: string, value: string) => void; removeAttribute: (name: string) => void };
  querySelectorAll: (selector: string) => Iterable<Meta>;
};

/**
 * 브라우저가 CSS의 light-dark()를 아는가. 모르면 tokens.css의 `@supports not` 묶음이 색을 밝은 값으로만 둔다.
 * 그 묶음의 조건과 같아야 한다. public/theme-boot.js도 같은 것을 묻는다.
 */
export const knowsLightDark = () => typeof CSS !== "undefined" && CSS.supports("color", "light-dark(#000, #fff)");

/**
 * html에 건다. 주소창 색(meta theme-color)은 index.html에 밝은 값과 어두운 값 두 개가 media로 갈려 있다.
 * 고르면 고른 쪽만 늘 맞게(`all`), 다른 쪽은 맞지 않게(`not all`) 바꾸고, 시스템이면 원래 media로 돌린다.
 * light-dark()를 모르면 화면이 늘 밝아서 주소창 색도 밝은 쪽만 맞게 둔다. `data-theme`은 그때도 고른 값 그대로다.
 */
export function applyTheme(doc: ThemeDocument, choice: ThemeChoice, lightDark = true) {
  if (choice === "system") doc.documentElement.removeAttribute("data-theme");
  else doc.documentElement.setAttribute("data-theme", choice);
  const fixed = lightDark ? choice : "light";
  for (const meta of doc.querySelectorAll('meta[name="theme-color"][data-scheme]')) {
    const scheme = meta.getAttribute("data-scheme");
    meta.setAttribute("media", fixed === "system" ? `(prefers-color-scheme: ${scheme})` : scheme === fixed ? "all" : "not all");
  }
}

/** 지금 보이는 쪽. 시스템이면 브라우저 설정이다. light-dark()를 모르면 무엇을 골랐든 밝은 쪽이다. */
export const shownTheme = (choice: ThemeChoice, prefersDark: boolean, lightDark = true): "light" | "dark" =>
  !lightDark ? "light" : choice === "system" ? (prefersDark ? "dark" : "light") : choice;

/** localStorage를 읽기만 해도 던지는 브라우저가 있다(쿠키를 막은 사파리 등). */
export function browserStorage(): Storage | null {
  try {
    return globalThis.localStorage ?? null;
  } catch {
    return null;
  }
}

type ThemeDeps = {
  doc: ThemeDocument;
  storage: Storage | null;
  /** `matchMedia("(prefers-color-scheme: dark)")` */
  media: { matches: boolean } & Pick<EventTarget, "addEventListener">;
  /** 다른 탭의 저장(`storage` 이벤트)을 받는 곳. 브라우저에서는 window. */
  events: Pick<EventTarget, "addEventListener">;
  /** `knowsLightDark()`. 아니면 고른 값은 저장하고 걸지만 보이는 쪽과 주소창 색은 밝은 쪽이다. */
  lightDark: boolean;
};

export type Theme = {
  choice: () => ThemeChoice;
  shown: () => "light" | "dark";
  set: (choice: ThemeChoice) => void;
  /** 고른 값이 바뀌거나(이 탭, 다른 탭) 시스템 설정이 바뀌면 부른다. 그만 받는 함수를 돌려준다. */
  subscribe: (listener: () => void) => () => void;
};

/** 페이지에 하나만 만든다. 만들 때 저장된 값을 한 번 더 건다(theme-boot.js가 이미 걸었으면 그대로다). */
export function createTheme({ doc, storage, media, events, lightDark }: ThemeDeps): Theme {
  let choice = readTheme(storage);
  const listeners = new Set<() => void>();
  const notify = () => {
    for (const listener of listeners) listener();
  };
  applyTheme(doc, choice, lightDark);
  // 다른 탭이 바꾸거나 지웠다. key가 null이면 그 탭이 저장소를 통째로 비운 것이다.
  events.addEventListener("storage", (event) => {
    const key = (event as StorageEvent).key;
    if (key !== null && key !== THEME_KEY) return;
    const next = readTheme(storage);
    if (next === choice) return;
    choice = next;
    applyTheme(doc, choice, lightDark);
    notify();
  });
  // 색은 CSS가 바로 따라간다. 여기서는 색을 직접 고르는 것(Apple 버튼)에 알리기만 한다.
  media.addEventListener("change", notify);
  return {
    choice: () => choice,
    shown: () => shownTheme(choice, media.matches, lightDark),
    set(next) {
      if (next === choice) return;
      choice = next;
      saveTheme(storage, next);
      applyTheme(doc, next, lightDark);
      notify();
    },
    subscribe(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
}

type SelectLike = { value: string } & Pick<EventTarget, "addEventListener">;

/**
 * 고르기 칸을 테마에 잇는다. 고르면 걸고, 다른 탭에서 바꾸거나 저장소를 비우면 칸의 값도 따라 바뀐다.
 * `signal`이 끝나면(화면을 다시 그리면) 더 받지 않는다.
 */
export function bindThemeSelect(select: SelectLike, theme: Theme, signal: AbortSignal) {
  select.value = theme.choice();
  select.addEventListener("change", () => theme.set(select.value as ThemeChoice), { signal });
  const stop = theme.subscribe(() => {
    select.value = theme.choice();
  });
  signal.addEventListener("abort", stop);
}

let current: Theme | null = null;

/** 브라우저의 테마. 처음 부를 때 만든다. */
export function pageTheme(): Theme {
  current ??= createTheme({
    doc: document,
    storage: browserStorage(),
    media: matchMedia("(prefers-color-scheme: dark)"),
    events: window,
    lightDark: knowsLightDark(),
  });
  return current;
}
