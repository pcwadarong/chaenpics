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
  /** 마지막으로 넣은 값. 테마가 바뀌면 같은 값으로 버튼만 다시 그린다. */
  let ready: { apple: AppleIdJs; request: AppleRequest } | null = null;
  const prepare = async (apple: AppleIdJs) => {
    const request = await attempts.prepare();
    ready = { apple, request };
    prepareAppleId(apple, request);
  };
  // Apple JS는 init할 때 data-color를 읽어 버튼을 그린다. 창이 열렸거나 서버에 보내는 동안은 그 시도가 끝난 뒤의 init이 새 색으로 그린다.
  const stopTheme = theme.subscribe(() => {
    appleButton.setAttribute("data-color", buttonColor());
    if (ready !== null && !appleButton.hasAttribute("inert")) prepareAppleId(ready.apple, ready.request);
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
