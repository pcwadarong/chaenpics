import { h } from "../ui/dom.ts";
import { pageTheme } from "../ui/theme.ts";
import { type AppleIdJs, listenAppleId, loadAppleId, prepareAppleId } from "./appleId.ts";
import { type AppleRequest, createLoginAttempts, exchangeIdentityToken, NOTICE_TEXT, type Notice } from "./login.ts";

export type LoginScreenOptions = {
  /** 처음 띄울 안내. 세션이 풀려 돌아왔을 때만 `expired`다. */
  notice: Notice | null;
  /** 서버가 세션 쿠키를 준 뒤 부른다. */
  onSignedIn: () => void;
  fetch?: typeof fetch;
};

type AppleButtonBox = {
  getAttribute: (name: string) => string | null;
  setAttribute: (name: string, value: string) => void;
  hasAttribute: (name: string) => boolean;
  contains: (other: Node | null) => boolean;
  querySelector: (selector: string) => { focus: () => void } | null;
};

/**
 * Apple 버튼을 그리는 일(`init`)을 맡는다. Apple JS는 init할 때 `box`의 data-color를 읽고 안의 버튼(`role="button"`, `tabindex="0"`)을
 * 새것으로 갈아 끼운다. 그래서 Tab으로 버튼에 와 있던 사람은 초점을 잃고 Enter로 로그인하지 못한다.
 * 그려진 색과 같으면 다시 그리지 않고, 색이 바뀌어 다시 그릴 때는 초점이 안에 있었으면 새 버튼에 돌려준다.
 */
export function appleButtonPainter(box: AppleButtonBox, focused: () => Element | null) {
  let drawn: string | null = null;
  const paint = (init: () => void) => {
    const hadFocus = box.contains(focused());
    init();
    drawn = box.getAttribute("data-color");
    if (hadFocus) box.querySelector('[role="button"]')?.focus();
  };
  return {
    paint,
    /**
     * 테마 알림이 왔다. `init`은 넣을 값이 아직 없으면 null이다.
     * 창이 열렸거나 서버에 보내는 동안(`inert`)은 그 시도가 끝난 뒤의 `paint`가 새 색으로 그린다.
     */
    recolor(color: string, init: (() => void) | null) {
      box.setAttribute("data-color", color);
      if (init === null || color === drawn || box.hasAttribute("inert")) return;
      paint(init);
    },
  };
}

/**
 * 웹 로그인 화면(시안 WebLogin.dc.html). 가운데에 이름, Apple 공식 버튼(모서리 0), 그 아래 안내 한 칸이다.
 * 안내가 없어도 그 자리를 비워 둬서 버튼이 움직이지 않는다.
 * 버튼은 색을 고를 수 없어 밝은 화면은 검정, 어두운 화면은 흰색이다(애플 HIG, docs/DESIGN.md "늘 같은 곳").
 */
export function mountLoginScreen(
  root: HTMLElement,
  { notice, onSignedIn, fetch: send = globalThis.fetch.bind(globalThis) }: LoginScreenOptions,
) {
  const controller = new AbortController();
  const theme = pageTheme();
  const buttonColor = () => (theme.shown() === "dark" ? "white" : "black");
  // Apple JS가 이 id와 data- 값을 읽어 공식 버튼을 그린다. 폭과 높이는 시안의 320, 50이다.
  const appleButton = h("div", {
    class: "login-apple",
    attrs: {
      id: "appleid-signin",
      "data-color": buttonColor(),
      "data-border": "false",
      "data-type": "sign-in",
      "data-border-radius": "0",
      "data-width": "320",
      "data-height": "50",
    },
  });
  const noticeSlot = h("div", { class: "login-notice-slot", attrs: { role: "status" } });
  root.replaceChildren(
    h(
      "div",
      { class: "login" },
      h("div", { class: "login-column" }, h("h1", { class: "login-title", text: "Chaenpics" }), appleButton, noticeSlot),
    ),
  );
  show(notice);

  const attempts = createLoginAttempts({ exchange: (identityToken, nonce) => exchangeIdentityToken(send, identityToken, nonce) });
  const painter = appleButtonPainter(appleButton, () => document.activeElement);
  /** 마지막으로 넣은 값. 테마가 바뀌면 같은 값으로 버튼만 다시 그린다. */
  let ready: { apple: AppleIdJs; request: AppleRequest } | null = null;
  const prepare = async (apple: AppleIdJs) => {
    const request = await attempts.prepare();
    ready = { apple, request };
    painter.paint(() => prepareAppleId(apple, request));
  };
  // 시스템 설정이 바뀌면 "라이트"를 골라 색이 그대로일 때도 알림이 온다. 다시 그릴지는 painter가 정한다.
  const stopTheme = theme.subscribe(() => {
    const now = ready;
    painter.recolor(buttonColor(), now === null ? null : () => prepareAppleId(now.apple, now.request));
  });
  controller.signal.addEventListener("abort", stopTheme);

  void loadAppleId()
    .then(async (apple) => {
      if (controller.signal.aborted) return;
      // Apple 창이 열려 있는 동안 버튼을 막는다. 열린 채 다시 누르면 Apple이 옛 창을 실패로 끝내고 새 창을 여는데,
      // 그 새 창이 언제의 nonce와 state로 열리는지 확인하지 못했다. 막아 두면 창 하나에 준비한 값 하나만 쓴다.
      // 창이 끝나면 Apple이 성공이나 실패(닫음 포함) 이벤트를 보내고, 아래에서 풀린다.
      // 누른 바로 그 클릭은 Apple의 처리에 닿아야 해서 다음 차례에 막는다.
      appleButton.addEventListener("click", () => setTimeout(() => setBusy(true), 0), { capture: true, signal: controller.signal });
      listenAppleId(async (outcome) => {
        // 서버에 보내는 동안도 버튼을 다시 누를 수 없다.
        if (outcome.kind === "token") setBusy(true);
        const result = await attempts.finish(outcome);
        if (result === "ignored") {
          setBusy(attempts.isExchanging());
          return;
        }
        if (result === "signedIn") {
          controller.abort();
          onSignedIn();
          return;
        }
        setBusy(false);
        if (result !== "canceled") show(result);
        await prepare(apple);
      }, controller.signal);
      await prepare(apple);
    })
    .catch(() => show("unavailable"));

  function show(next: Notice | null) {
    if (next === null) {
      noticeSlot.replaceChildren();
      return;
    }
    const text = NOTICE_TEXT[next];
    noticeSlot.replaceChildren(
      h(
        "div",
        { class: "login-notice" },
        h("p", { class: "login-notice-title", text: text.title }),
        h("p", { class: "login-notice-detail", text: text.detail }),
      ),
    );
  }

  function setBusy(busy: boolean) {
    appleButton.toggleAttribute("inert", busy);
    appleButton.setAttribute("aria-busy", String(busy));
  }

  return { unmount: () => controller.abort() };
}
