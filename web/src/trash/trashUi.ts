import { button, closeButton, h } from "../ui/dom.ts";
import { trackDialog } from "../ui/history.ts";
import type { ConfirmTexts, Failure, Outcome } from "./trash.ts";

/** 확인 시트가 지금 어디에 있는지. 실패하면 시트는 열린 채로 이유를 보이고, 고른 사진도 그대로다. */
export type SheetState = { phase: "ready" } | { phase: "sending" } | { phase: "failed"; failure: Failure };

/** 시트의 상태마다 버튼과 글. 화면 없이 시험하려고 그리기와 나눴다. */
export function sheetView(texts: ConfirmTexts, state: SheetState) {
  const failure = state.phase === "failed" ? state.failure : null;
  return {
    confirmLabel: state.phase === "sending" ? "보내는 중" : failure?.retry ? "다시 시도" : texts.confirm,
    // 다시 보내도 같은 거절이면 누를 수 없게 둔다. 시트를 닫고 목록을 새로 읽어야 한다.
    confirmDisabled: state.phase === "sending" || (failure !== null && !failure.retry),
    // 보내는 동안 닫으면 결과를 받을 곳이 없다.
    closeDisabled: state.phase === "sending",
    error: failure?.message ?? null,
    showReload: failure?.reload === true,
  };
}

export type ConfirmSheet<T> = {
  texts: ConfirmTexts;
  /** 확인 버튼의 모양. 보내기는 빨강(삭제), 되돌리기는 mint. */
  tone: "danger" | "accent";
  /** 누를 때마다 부른다. 다시 시도도 같은 함수라 같은 요청을 보낸다. */
  run: () => Promise<Outcome<T>>;
  onDone: (value: T) => void;
  /** 보내지 않고 닫았을 때. */
  onCancel?: () => void;
  reload: () => void;
};

/**
 * 장 수를 보여 주고 확인받는 작은 창. 내용이 적은 확인이라 가운데의 작은 창으로 띄운다(소유자 결정 2026-12-26).
 * 보내는 동안은 닫을 수 없고(Esc 포함), 실패하면 이유를 보이고 열린 채로 둔다.
 */
export function openConfirmSheet<T>({ texts, tone, run, onDone, onCancel, reload }: ConfirmSheet<T>) {
  let state: SheetState = { phase: "ready" };
  let done = false;
  const error = h("p", { class: "export-problem confirm-error", attrs: { role: "alert" } });
  // 새로 읽으면 앱을 처음부터 다시 그린다. 시트가 남으면 지난 화면에 결과를 그리게 되어 먼저 닫는다. 고른 것도 함께 풀린다.
  const reloadButton = button(
    "목록 새로 읽기",
    () => {
      done = true;
      dialog.close();
      reload();
    },
    "button",
  );
  const close = button("취소", () => dialog.close(), "button");
  const confirm = button("", () => void send(), `button ${tone === "danger" ? "button-danger" : "button-primary"}`);
  const dialog = h(
    "dialog",
    { class: "panel-dialog is-small", attrs: { "aria-label": texts.title } },
    h(
      "div",
      { class: "export-body" },
      h(
        "div",
        { class: "export-head" },
        h("div", {}, h("h2", { class: "export-title", text: texts.title }), h("p", { class: "status confirm-detail", text: texts.detail })),
      ),
      error,
      h("div", { class: "export-bar" }, reloadButton, h("span", { class: "sheet-actions" }, close, confirm)),
    ),
  );
  dialog.addEventListener("cancel", (event) => {
    if (state.phase === "sending") event.preventDefault();
  });
  dialog.addEventListener("close", () => {
    dialog.remove();
    if (!done) onCancel?.();
  });

  function draw() {
    const view = sheetView(texts, state);
    confirm.textContent = view.confirmLabel;
    confirm.disabled = view.confirmDisabled;
    close.disabled = view.closeDisabled;
    error.textContent = view.error ?? "";
    error.hidden = view.error === null;
    reloadButton.hidden = !view.showReload;
  }

  async function send() {
    if (state.phase === "sending") return;
    state = { phase: "sending" };
    draw();
    const outcome = await run();
    if (outcome.ok) {
      done = true;
      dialog.close();
      onDone(outcome.value);
      return;
    }
    state = { phase: "failed", failure: outcome.failure };
    draw();
  }

  draw();
  document.body.append(dialog);
  dialog.showModal();
  // 뒤로가기는 취소와 같다. 보내는 중이면 Esc처럼 막혀 열린 채로 있고, 다시 보내지도 않는다.
  trackDialog(dialog);
  confirm.focus();
}

/** 되돌리기 알림이 떠 있는 시간. 마우스가 올라가 있거나 안의 버튼에 초점이 있으면 멈춘다. */
export const UNDO_NOTICE_MS = 10_000;

/**
 * 화면 아래의 "사진 3장을 휴지통으로 보냈어요 · 되돌리기" 알림. 앱의 `SaveNotice`와 같은 자리다.
 * 새로 띄우면 앞의 알림은 닫힌다. `onUndo`가 연 시트가 떠 있는 동안에는 저절로 닫히지 않고, 시트를 그냥 닫으면
 * `resume`으로 다시 시간을 센다. 돌려준 함수로 닫는다.
 */
export function showUndoNotice(message: string, onUndo: ((resume: () => void) => void) | null): () => void {
  document.querySelector(".undo-notice")?.remove();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let held = 0;
  let sheetOpen = false;
  const dismiss = () => {
    clearTimeout(timer);
    notice.remove();
  };
  const notice = h(
    "div",
    { class: "undo-notice", attrs: { role: "status" } },
    h("p", { class: "undo-message", text: message }),
    onUndo !== null &&
      button(
        "되돌리기",
        () => {
          clearTimeout(timer);
          sheetOpen = true;
          onUndo(() => {
            sheetOpen = false;
            start();
          });
        },
        "button",
      ),
    closeButton(dismiss, "알림 닫기"),
  );
  const start = () => {
    clearTimeout(timer);
    if (held === 0 && !sheetOpen) timer = setTimeout(dismiss, UNDO_NOTICE_MS);
  };
  const hold = () => {
    held++;
    clearTimeout(timer);
  };
  const release = () => {
    held = Math.max(0, held - 1);
    start();
  };
  notice.addEventListener("pointerenter", hold);
  notice.addEventListener("pointerleave", release);
  notice.addEventListener("focusin", hold);
  notice.addEventListener("focusout", release);
  document.body.append(notice);
  start();
  return dismiss;
}
