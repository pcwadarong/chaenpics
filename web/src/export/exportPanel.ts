/**
 * 내보내기 시트. 앱의 내보내기 시트(Export 시안)처럼 아래에 붙고, 무엇을 몇 장 내보내는지 보여준 뒤 만든다.
 * 웹은 원본 ZIP만 만든다. 압축(JPG로 줄이기), 각각 저장, 날짜 쓰기, 위치 빼기는 앱에만 있다.
 */

import { byteText, countText, photoCountText } from "../library/format.ts";
import type { LibraryLists } from "../library/library.ts";
import { button, closeButton, h, present } from "../ui/dom.ts";
import { trackDialog } from "../ui/history.ts";
import { guardLeaving } from "../ui/leaving.ts";
import { type Delivery, fileDestination, PART_LIMIT, partsDestination, pickZipFile, savePicker } from "./destinations.ts";
import { type ExportResult, exportZip, FolderGoneError, type Progress, type Scope } from "./exporter.ts";
import { EXCLUDED_TEXT, EXCLUDED_VIDEO_TEXT } from "./info.ts";
import { safeName } from "./names.ts";
import { SessionError } from "./originals.ts";

export type ExportRequest = {
  scope: Scope;
  /** "제주", "검색 결과", "전체" */
  title: string;
  count: number;
  /** 그중 라이브 포토 수. 영상도 같은 이름의 `.mov`로 넣는다. */
  liveCount: number;
  /** 사진 원본의 합. 서버가 영상의 크기를 적어 두지 않아 라이브 영상은 들지 않는다. */
  bytes: number;
  /** 가장 큰 한 장. 사파리 묶음 한도보다 크면 크롬을 권한다. */
  largest: number;
  /** 그중 편집한 사진 수. 웹은 편집을 입히지 않고 원본을 담는다(docs/PHOTO_EDIT.md 3절). */
  editedCount: number;
};

export type ExportDeps = {
  readLists: () => Promise<LibraryLists>;
  headers: () => Record<string, string>;
  /** 원본을 받는 fetch. 배포한 웹은 401을 알아채는 것을 넘긴다(auth/login.ts `watchUnauthorized`). */
  fetch?: typeof fetch;
};

type Waiting = { part: number; zip: Blob; resolve: () => void; reject: (error: unknown) => void };
type State =
  | { phase: "ready"; note?: string }
  | { phase: "running"; progress: Progress | null; waiting: Waiting | null; savedAs: string | null }
  | { phase: "done"; result: ExportResult; savedAs: string | null }
  | { phase: "failed"; message: string };

export function openExport(request: ExportRequest, deps: ExportDeps) {
  const picker = savePicker();
  const isAll = request.scope.kind === "all";
  // 같은 날 다시 빼내도 아까 만든 백업을 골라 덮어쓰지 않게 시각까지 넣는다.
  const baseName = safeName(`${isAll ? "chaenpics" : request.title} ${stampText(new Date())}`);
  const body = h("div", { class: "export-body" });
  const dialog = h("dialog", { class: "panel-dialog", attrs: { "aria-label": isAll ? "전체 빼내기" : "내보내기" } }, body);
  let state: State = { phase: "ready" };
  let controller: AbortController | null = null;
  /** 받기를 누른 묶음의 주소. 내려받는 중일 수 있어 다음 묶음을 넘길 때 푼다. */
  let lastUrl: string | null = null;
  /** 받기를 누른 묶음 수. */
  let delivered = 0;

  const isRunning = () => state.phase === "running";
  const stopGuarding = guardLeaving(isRunning);
  // Esc로 닫으면 만들던 것이 조용히 멈춘다. 만드는 동안은 "그만두기"로만 멈춘다.
  dialog.addEventListener("cancel", (event) => {
    if (isRunning()) event.preventDefault();
  });
  dialog.addEventListener("close", () => {
    stopGuarding();
    const url = lastUrl;
    // 마지막 묶음을 내려받는 중일 수 있어 바로 풀지 않는다.
    if (url !== null) setTimeout(() => URL.revokeObjectURL(url), 60_000);
    dialog.remove();
  });

  document.body.append(dialog);
  draw();
  dialog.showModal();
  // 뒤로가기는 Esc와 같다. 만드는 동안은 막혀 있어 "그만두기"로만 멈춘다.
  trackDialog(dialog);

  async function start() {
    let destination: ReturnType<typeof fileDestination>;
    let savedAs: string | null = null;
    if (picker !== null) {
      // 저장 창은 누른 동작 안에서 열어야 해서 다른 await보다 먼저 부른다.
      const handle = await pickZipFile(picker, `${baseName}.zip`);
      if (handle === null) return;
      destination = fileDestination(handle);
      savedAs = handle.name;
    } else {
      destination = partsDestination(deliver);
    }
    controller = new AbortController();
    state = { phase: "running", progress: null, waiting: null, savedAs };
    draw();
    try {
      const result = await exportZip({
        scope: request.scope,
        readLists: deps.readLists,
        destination,
        original: { headers: deps.headers, fetch: deps.fetch },
        signal: controller.signal,
        onProgress: (progress) => {
          if (state.phase === "running") state.progress = progress;
          draw();
        },
      });
      state = { phase: "done", result, savedAs };
    } catch (error) {
      // 오류에는 서버 주소와 상태 코드만 있다. 서명된 주소는 originals.ts 밖으로 나오지 않는다.
      console.error(error);
      state = { phase: "failed", message: failureText(error, controller.signal.aborted, picker !== null, delivered) };
    }
    controller = null;
    draw();
  }

  /** 사파리: 묶음이 다 되면 받기를 누를 때까지 기다린다. */
  const deliver: Delivery = (part, zip) =>
    new Promise<void>((resolve, reject) => {
      if (state.phase !== "running") return reject(new DOMException("그만뒀어요", "AbortError"));
      state.waiting = { part, zip, resolve, reject };
      draw();
    });

  function download(waiting: Waiting) {
    const url = URL.createObjectURL(waiting.zip);
    const link = h("a", { attrs: { href: url, download: `${baseName}-${waiting.part}.zip`, hidden: "" } });
    document.body.append(link);
    link.click();
    link.remove();
    if (lastUrl !== null) URL.revokeObjectURL(lastUrl);
    lastUrl = url;
    delivered += 1;
    if (state.phase === "running") state.waiting = null;
    waiting.resolve();
    draw();
  }

  function stop() {
    if (state.phase !== "running") return;
    state.waiting?.reject(new DOMException("그만뒀어요", "AbortError"));
    controller?.abort();
  }

  function draw() {
    const close = closeButton(() => dialog.close());
    const head = (title: string, meta: string, closable: boolean) =>
      h(
        "div",
        { class: "export-head" },
        h("div", {}, h("h2", { class: "export-title", text: title }), h("p", { class: "meta", text: meta })),
        closable && close,
      );
    const videos = request.liveCount > 0 ? ` · ${videoCountText(request.liveCount)}` : "";
    const summary = `${photoCountText(request.count)}${videos} · 원본 ${byteText(request.bytes)}`;

    if (state.phase === "ready") {
      body.replaceChildren(
        ...present([
          head(
            isAll ? "전체 빼내기" : `${photoCountText(request.count)} 내보내기`,
            `${request.title} · 원본 ${byteText(request.bytes)}`,
            true,
          ),
          h(
            "ul",
            { class: "export-notes" },
            ...exportNotes({
              isAll,
              liveCount: request.liveCount,
              editedCount: request.editedCount,
              largest: request.largest,
              toFile: picker !== null,
            }).map((note) => h("li", { class: note.warning ? "export-warning" : "", text: note.text })),
          ),
          state.note !== undefined && h("p", { class: "meta export-problem", text: state.note, attrs: { role: "alert" } }),
          h(
            "div",
            { class: "export-bar" },
            h("span", { class: "meta", text: summary }),
            button(picker === null ? "ZIP 만들기" : "ZIP 만들어 저장", () => void start(), "button export-cta"),
          ),
        ]),
      );
      return;
    }

    if (state.phase === "running") {
      const { progress, waiting } = state;
      const percent = progress === null || progress.totalBytes === 0 ? 0 : Math.floor((progress.bytes / progress.totalBytes) * 100);
      body.replaceChildren(
        head("내보내는 중", progress === null ? "사진 목록을 다시 읽는 중이에요" : progressText(progress, percent), false),
        h("progress", { class: "export-progress", attrs: { max: "100", value: String(percent), "aria-label": "내보내기 진행" } }),
        ...present([
          waiting !== null &&
            h(
              "div",
              { class: "export-waiting", attrs: { role: "status" } },
              h("p", { text: `${waiting.part}번째 묶음이 준비됐어요 · ${byteText(waiting.zip.size)}` }),
              button(`${waiting.part}번째 묶음 받기`, () => download(waiting), "button export-cta"),
            ),
        ]),
        h("div", { class: "export-bar" }, h("span", { class: "meta", text: summary }), button("그만두기", stop, "button")),
      );
      return;
    }

    if (state.phase === "failed") {
      body.replaceChildren(
        head("내보내지 못했어요", request.title, true),
        h("p", { class: "export-problem", text: state.message, attrs: { role: "alert" } }),
        h(
          "div",
          { class: "export-bar" },
          h("span"),
          button("닫기", () => dialog.close(), "button"),
        ),
      );
      return;
    }

    const { result, savedAs } = state;
    const { live } = result;
    const where = savedAs !== null ? `${savedAs}에 저장했어요` : `ZIP ${result.parts}개로 받았어요`;
    body.replaceChildren(
      ...present([
        head(resultHeadline(result), result.parts === 0 ? "담을 사진이 없어 ZIP을 만들지 않았어요" : where, true),
        live.total > 0 && h("p", { class: "meta", text: liveResultText(live.total, live.included.length) }),
        result.included.length > 0 &&
          h("p", {
            class: "meta",
            text:
              live.included.length > 0
                ? "담은 원본은 모두 SHA-256과 크기가, 라이브 영상은 SHA-256이 서버 기록과 같아요."
                : "담은 원본은 모두 SHA-256과 크기가 서버 기록과 같아요.",
          }),
        result.added > 0 &&
          h("p", { class: "meta", text: `시트를 연 뒤 새로 들어온 ${photoCountText(result.added)}도 함께 담으려 했어요.` }),
        result.excluded.length > 0 &&
          h(
            "div",
            { class: "export-excluded" },
            h("p", { class: "export-problem", text: `넣지 않은 사진 ${photoCountText(result.excluded.length)}`, attrs: { role: "alert" } }),
            h(
              "ol",
              { class: "upload-rows" },
              ...result.excluded.map(({ fileName, reason }) =>
                h(
                  "li",
                  { class: "upload-row is-failed" },
                  h("span", { class: "upload-name", text: fileName }),
                  h("span", { class: "meta", text: EXCLUDED_TEXT[reason] }),
                ),
              ),
            ),
          ),
        live.excluded.length > 0 &&
          h(
            "div",
            { class: "export-excluded" },
            h("p", { class: "export-problem", text: `넣지 않은 ${videoCountText(live.excluded.length)}`, attrs: { role: "alert" } }),
            h(
              "ol",
              { class: "upload-rows" },
              ...live.excluded.map(({ fileName, reason }) =>
                h(
                  "li",
                  { class: "upload-row is-failed" },
                  h("span", { class: "upload-name", text: fileName }),
                  h("span", { class: "meta", text: EXCLUDED_VIDEO_TEXT[reason] }),
                ),
              ),
            ),
          ),
        h(
          "div",
          { class: "export-bar" },
          h("span"),
          button("닫기", () => dialog.close(), "button"),
        ),
      ]),
    );
  }
}

/**
 * 크롬의 저장 창은 고른 파일을 그 자리에서 만들거나 비운다고 알려져 있다(실제 창은 자동화로 눌러 보지 못했다).
 * 그래서 파일에 쓰던 중 멈추면 늘 고른 파일이 비어 있을 수 있다고 알린다.
 * 사파리는 묶음을 받는 대로 내려받아 두므로, 어떤 이유로 멈춰도 이미 받은 묶음이 전체가 아니라고 알린다. 모르면 받은 묶음을 백업으로 여긴다.
 */
export function failureText(error: unknown, aborted: boolean, toFile: boolean, delivered: number): string {
  const reason = (() => {
    if (aborted) return toFile ? "그만뒀어요. 저장하던 ZIP은 완성되지 않았어요." : "그만뒀어요.";
    if (error instanceof FolderGoneError) return "그사이 폴더가 없어졌어요. 목록을 새로 읽어 주세요.";
    if (error instanceof SessionError) return "로그인이 풀려 멈췄어요. 다시 로그인한 뒤 처음부터 내보내 주세요.";
    if (error instanceof DOMException && error.name === "QuotaExceededError") return "저장 공간이 모자라요. 만들던 파일은 쓰지 마세요.";
    return "ZIP을 만들다 멈췄어요. 만들던 파일은 쓰지 마세요.";
  })();
  if (toFile) return `${reason} 고른 파일은 비어 있을 수 있어요.`;
  return delivered === 0 ? reason : `${reason} 이미 받은 묶음 ${delivered}개에는 일부 사진만 있어요.`;
}

/**
 * 내보내기 창의 안내. 꼭 알릴 것만 둔다: 실제로 무엇이 들어가고 빠지는지, 이 브라우저에서만 생기는 제약.
 * 사진 정보 JSON과 휴지통 이야기는 전체 빼내기에만 맞다(exporter.ts의 `withInfo`). 폴더와 검색 결과에는 원본만 들어간다.
 */
export function exportNotes({
  isAll,
  liveCount,
  editedCount,
  largest,
  toFile,
}: {
  isAll: boolean;
  liveCount: number;
  editedCount: number;
  largest: number;
  toFile: boolean;
}): { text: string; warning: boolean }[] {
  const notes = [
    {
      text: `원본을 폴더 구조대로 ZIP${toFile ? " 하나에" : "으로"} 묶어요.${isAll ? " 사진 정보는 옆 JSON에 둬요." : ""}`,
      warning: false,
    },
    {
      text: `서버 기록과 SHA-256이나 크기가 다른 파일은 넣지 않고 알려요.${isAll ? " 휴지통 사진은 들어가지 않아요." : ""}`,
      warning: false,
    },
  ];
  if (liveCount > 0) notes.push({ text: "원본 용량에 라이브 영상은 들지 않아요.", warning: false });
  if (editedCount > 0) {
    notes.push({
      text: `편집한 사진 ${countText(editedCount)}장은 원본으로 담겨요.${isAll ? " 편집 내용은 사진 정보 JSON에 남아요." : ""}`,
      warning: false,
    });
  }
  if (!toFile) {
    notes.push({
      text: `이 브라우저는 파일에 바로 쓸 수 없어 ${byteText(PART_LIMIT)}씩 나눠 받아요. 묶음마다 받기를 눌러 주세요.${isAll ? " 전체 빼내기는 크롬이 편해요." : ""}`,
      warning: true,
    });
    if (largest > PART_LIMIT) {
      notes.push({
        text: `${byteText(PART_LIMIT)}보다 큰 파일(가장 큰 것 ${byteText(largest)})은 통째로 메모리에 담겨요. 크롬에서 내보내 주세요.`,
        warning: true,
      });
    }
  }
  return notes;
}

/** "라이브 영상 20개" */
export const videoCountText = (count: number) => `라이브 영상 ${countText(count)}개`;

/** "12/100장 · 라이브 영상 3/20개 · 12%". 라이브 포토가 없으면 영상은 적지 않는다. */
export function progressText(progress: Progress, percent: number): string {
  const videos = progress.videoTotal > 0 ? ` · 라이브 영상 ${countText(progress.videos)}/${countText(progress.videoTotal)}개` : "";
  return `${countText(progress.done)}/${photoCountText(progress.total)}${videos} · ${percent}%`;
}

/** 끝난 뒤 맨 위 글. 사진을 다 담았어도 영상이 빠졌으면 "모두 담았어요"라고 하지 않는다. */
export function resultHeadline(result: ExportResult): string {
  const missingVideos = result.live.excluded.length;
  if (result.excluded.length > 0) return `${photoCountText(result.total)} 중 ${photoCountText(result.included.length)}을 담았어요`;
  if (missingVideos > 0) return `${photoCountText(result.included.length)}을 담고 ${videoCountText(missingVideos)}를 넣지 못했어요`;
  return `${photoCountText(result.included.length)}을 모두 담았어요`;
}

/** "라이브 영상 20개도 함께 담았어요." 또는 "라이브 영상 20개 중 18개를 담았어요." */
export function liveResultText(total: number, included: number): string {
  return included === total
    ? `${videoCountText(total)}도 함께 담았어요.`
    : `${videoCountText(total)} 중 ${countText(included)}개를 담았어요.`;
}

/** 이 맥의 시계로 "2026-12-22 1530". 파일 이름에 쓴다. */
export function stampText(date: Date): string {
  const two = (value: number) => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ${two(date.getHours())}${two(date.getMinutes())}`;
}
