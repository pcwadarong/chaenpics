import { button, h } from "./dom.ts";
import { trackDialog } from "./history.ts";

/**
 * 올리기나 내보내기가 도는 중에 로그아웃을 누르면 앱 안에서 한 번 묻는다. 휴지통 확인과 같은 작은 창이다.
 * 브라우저의 "떠날까요?" 창은 머무르기를 골라도 앱이 알 수 없어서 쓰지 않는다(leaving.ts).
 * 그만두면 `false`이고 아무것도 바뀌지 않는다. Esc도 그만두기다.
 */
export function confirmSignOut(): Promise<boolean> {
  return new Promise((resolve) => {
    let answer = false;
    const dialog = h(
      "dialog",
      { class: "panel-dialog is-small", attrs: { "aria-label": "로그아웃" } },
      h(
        "div",
        { class: "export-body" },
        h(
          "div",
          { class: "export-head" },
          h(
            "div",
            {},
            h("h2", { class: "export-title", text: "아직 올리거나 내보내는 중이에요" }),
            h("p", { class: "status confirm-detail", text: "로그아웃하면 남은 일은 멈춰요. 올리지 못한 사진은 이 맥에 그대로 있어요" }),
          ),
        ),
        h(
          "div",
          { class: "export-bar" },
          h(
            "span",
            { class: "sheet-actions" },
            button("계속하기", () => dialog.close(), "button"),
            button(
              "로그아웃",
              () => {
                answer = true;
                dialog.close();
              },
              "button",
            ),
          ),
        ),
      ),
    );
    dialog.addEventListener("close", () => {
      dialog.remove();
      resolve(answer);
    });
    document.body.append(dialog);
    dialog.showModal();
    // 뒤로가기도 그만두기다.
    trackDialog(dialog);
  });
}
