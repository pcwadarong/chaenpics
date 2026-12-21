/**
 * 끌어다 놓기 업로드 화면. 창 어디에 놓아도 받고, 왼쪽 아래의 "사진 올리기"로 골라도 된다.
 * 두 장 이상이면 장 수를 확인받은 뒤에 올린다(AGENTS.md 0-6). 결과는 장마다 남긴다.
 */
import type { Client } from "../api/client.ts";
import { button, h } from "../ui/dom.ts";
import { hashFile } from "./hash.ts";
import { prepareMedia } from "./media.ts";
import type { Accepted } from "./sniff.ts";
import { type Outcome, type Sorted, type Step, sortFiles, uploadFile } from "./uploader.ts";

type Row = { file: File; format: Accepted; state: { step: Step | "waiting"; fraction?: number } | Outcome };
type Batch =
  /** 놓은 파일의 앞부분을 읽는 중. 이 사이에 또 놓으면 두 묶음이 같이 돌므로 받지 않는다. */
  | { phase: "sorting"; note?: string }
  | { phase: "confirm"; sorted: Sorted }
  | { phase: "running" | "done"; rows: Row[]; rejected: Sorted["rejected"]; note?: string };

const STEP_TEXT: Record<Step | "waiting", string> = {
  waiting: "기다리는 중",
  checking: "열어 보는 중",
  hashing: "확인 값 계산 중",
  sending: "올리는 중",
  recording: "기록하는 중",
};

export function mountUploader(root: HTMLElement, client: Client, onReload: () => void) {
  const input = h("input", { attrs: { type: "file", multiple: "", accept: "image/*,video/*", hidden: "" } });
  const overlay = h("div", { class: "drop-overlay", attrs: { hidden: "" } }, h("p", { text: "놓으면 받은 편지함에 올려요" }));
  const panel = h("section", { class: "upload-panel", attrs: { "aria-label": "사진 올리기" } });
  root.append(input, overlay, panel);
  // 패널이 사이드바 아래를 덮으므로, 끝까지 내렸을 때 마지막 줄이 패널 위에 오도록 높이만큼 자리를 둔다.
  new ResizeObserver(() => {
    document.documentElement.style.setProperty("--upload-panel-height", `${panel.offsetHeight}px`);
  }).observe(panel);
  let batch: Batch | null = null;
  /** 묶음이 없을 때 머리 줄 아래에 보이는 오류 안내. 다음에 놓으면 사라진다. */
  let notice: string | null = null;

  input.addEventListener("change", () => {
    void receive([...(input.files ?? [])]);
    input.value = "";
  });

  // 파일을 끌 때만 반응한다. 페이지 안의 글자나 그림을 끄는 것은 그대로 둔다.
  const carriesFiles = (event: DragEvent) => event.dataTransfer?.types.includes("Files") === true;
  window.addEventListener("dragover", (event) => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    overlay.hidden = false;
  });
  window.addEventListener("dragleave", (event) => {
    if (event.relatedTarget === null) overlay.hidden = true;
  });
  window.addEventListener("drop", (event) => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    overlay.hidden = true;
    void receive([...(event.dataTransfer?.files ?? [])]);
  });
  // 올리는 중에 탭을 닫으면 남은 장이 올라가지 않는다. 브라우저가 확인을 묻게 한다.
  window.addEventListener("beforeunload", (event) => {
    if (batch?.phase === "running") event.preventDefault();
  });

  draw();

  async function receive(files: File[]) {
    if (files.length === 0) return;
    if (batch?.phase === "running" || batch?.phase === "sorting") {
      batch.note =
        batch.phase === "sorting" ? "파일을 확인하는 중이에요. 끝난 뒤 다시 놓아 주세요" : "올리는 중이에요. 끝난 뒤 다시 놓아 주세요";
      draw();
      return;
    }
    notice = null;
    // await 전에 막아야 빠르게 두 번 놓았을 때 둘째가 위 검사를 지나지 못한다.
    batch = { phase: "sorting" };
    draw();
    let sorted: Sorted;
    try {
      sorted = await sortFiles(files);
    } catch {
      // 읽다가 실패해도 sorting에 갇히면 안 된다. 풀고 이유를 알린다.
      batch = null;
      notice = "파일을 읽지 못했어요. 다시 시도해 주세요";
      draw();
      return;
    }
    if (sorted.accepted.length >= 2) {
      batch = { phase: "confirm", sorted };
      draw();
      return;
    }
    void run(sorted);
  }

  async function run(sorted: Sorted) {
    const rows: Row[] = sorted.accepted.map(({ file, format }) => ({ file, format, state: { step: "waiting" } }));
    const current: Batch = { phase: "running", rows, rejected: sorted.rejected };
    batch = current;
    draw();
    if (rows.length === 0) {
      current.phase = "done";
      draw();
      return;
    }

    let folderId: string;
    try {
      folderId = (await client.getJson<{ id: string }>("/folders/inbox")).id;
    } catch {
      for (const row of rows) row.state = { status: "failed", reason: "받은 편지함을 찾지 못했어요. 서버를 확인해 주세요" };
      current.phase = "done";
      draw();
      return;
    }

    for (const row of rows) {
      row.state = await uploadFile(
        row.file,
        row.format,
        folderId,
        {
          client,
          put: (url, init) => fetch(url, init),
          prepare: prepareMedia,
          hash: hashFile,
        },
        (step, fraction) => {
          row.state = { step, fraction };
          draw();
        },
      );
      draw();
    }
    current.phase = "done";
    draw();
  }

  function draw() {
    const opener = button("사진 올리기", () => input.click(), "button");
    if (batch === null) {
      panel.replaceChildren(
        h("div", { class: "upload-head" }, opener, h("span", { class: "meta", text: "창에 끌어다 놓아도 돼요" })),
        notice !== null ? h("p", { class: "meta upload-notice", text: notice, attrs: { role: "alert" } }) : "",
      );
      return;
    }

    if (batch.phase === "sorting") {
      panel.replaceChildren(
        h("p", { class: "upload-title", text: "파일을 확인하는 중이에요", attrs: { role: "status" } }),
        batch.note !== undefined ? h("p", { class: "meta", text: batch.note }) : "",
      );
      return;
    }

    if (batch.phase === "confirm") {
      const { sorted } = batch;
      const count = sorted.accepted.length;
      panel.replaceChildren(
        h("p", { class: "upload-title", text: `받은 편지함에 ${count}장을 올릴까요?` }),
        rejectedList(sorted.rejected),
        h(
          "div",
          { class: "upload-actions" },
          button(`${count}장 올리기`, () => void run(sorted), "button button-primary"),
          button("취소", close, "button"),
        ),
      );
      return;
    }

    const { rows, rejected, phase, note } = batch;
    const finished = rows.filter((row) => "status" in row.state).length;
    const uploaded = rows.filter((row) => "status" in row.state && row.state.status === "uploaded").length;
    const summary =
      phase === "running"
        ? `받은 편지함에 올리는 중 · ${finished}/${rows.length}장`
        : rows.length === 0
          ? "올린 사진이 없어요"
          : summaryText(rows);

    panel.replaceChildren(
      h("p", { class: "upload-title", text: summary, attrs: { role: "status" } }),
      note !== undefined ? h("p", { class: "meta", text: note }) : "",
      rows.length > 0 ? h("ol", { class: "upload-rows" }, ...rows.map(rowView)) : "",
      rejectedList(rejected),
      phase === "done"
        ? h(
            "div",
            { class: "upload-actions" },
            uploaded > 0
              ? button(
                  "목록 새로 읽기",
                  () => {
                    close();
                    onReload();
                  },
                  "button button-primary",
                )
              : "",
            button("닫기", close, "button"),
          )
        : "",
    );
  }

  function close() {
    batch = null;
    draw();
  }
}

function rowView(row: Row) {
  const { state } = row;
  let text: string;
  let tone = "";
  if (!("status" in state)) {
    text =
      state.step === "hashing" && state.fraction !== undefined
        ? `${STEP_TEXT.hashing} ${Math.floor(state.fraction * 100)}%`
        : STEP_TEXT[state.step];
  } else if (state.status === "uploaded") {
    text = "올렸어요";
  } else if (state.status === "exists") {
    text = state.inTrash ? "이미 있어요 · 휴지통에 있어 30일 뒤 지워져요" : "이미 있어요";
    tone = state.inTrash ? " is-warning" : "";
  } else {
    text = state.reason;
    tone = " is-failed";
  }
  return h(
    "li",
    { class: `upload-row${tone}` },
    h("span", { class: "upload-name", text: row.file.name }),
    h("span", { class: "meta", text }),
  );
}

function rejectedList(rejected: Sorted["rejected"]) {
  if (rejected.length === 0) return "";
  return h(
    "div",
    { class: "upload-rejected" },
    h("p", { class: "meta", text: `올리지 않는 파일 ${rejected.length}개` }),
    h(
      "ol",
      { class: "upload-rows" },
      ...rejected.map(({ file, reason }) =>
        h(
          "li",
          { class: "upload-row is-failed" },
          h("span", { class: "upload-name", text: file.name }),
          h("span", { class: "meta", text: reason }),
        ),
      ),
    ),
  );
}

function summaryText(rows: Row[]) {
  const count = (status: Outcome["status"]) => rows.filter((row) => "status" in row.state && row.state.status === status).length;
  const parts = [`올림 ${count("uploaded")}장`];
  if (count("exists") > 0) parts.push(`이미 있음 ${count("exists")}장`);
  if (count("failed") > 0) parts.push(`실패 ${count("failed")}장`);
  return parts.join(" · ");
}
