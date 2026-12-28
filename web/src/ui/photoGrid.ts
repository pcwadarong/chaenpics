import type { Photo } from "../api/types.ts";
import { drawnEdit, shownDurationMs } from "../edit/photoEdit.ts";
import { FileLoadError, type FileLoader } from "../files/fileLoader.ts";
import { clockText } from "../library/format.ts";
import { type DaySection, localDay } from "../library/library.ts";
import { h } from "./dom.ts";

const KIND_NAME: Record<Photo["kind"], string> = {
  photo: "사진",
  live: "사진",
  video: "동영상",
  screenshot: "스크린샷",
  screen_recording: "화면 녹화",
  film_scan: "필름 사진",
};

/** 스크린 리더가 칸에서 읽는 글. "필름 사진, 2026.10.02 · 애월" */
export const spokenSummary = (photo: Photo) =>
  `${KIND_NAME[photo.kind]}, ${[localDay(photo).replaceAll("-", "."), photo.place_name].filter((part) => part !== null).join(" · ")}`;

/** 받지 못한 파일 자리에 적는 글. */
export function fileProblemText(error: unknown): string {
  if (!(error instanceof FileLoadError)) return "받지 못했어요";
  if (error.problem === "file_missing") return "파일이 없어요";
  if (error.problem === "photo_not_found") return "지워진 사진이에요";
  return "받지 못했어요";
}

/**
 * 고르는 중인 그리드. 고르는 동안 칸을 누르면 사진을 열지 않고 고르거나 푼다.
 * 칸의 표시는 `markPicked`로 다시 칠한다. 묶음의 짝처럼 누른 칸이 아닌 칸도 함께 바뀌어서다.
 */
export type Picking = { isOn: () => boolean; toggle: (photo: Photo) => void };

/**
 * 날짜 머리글로 나눈 사진 그리드. 썸네일은 칸이 화면 가까이 왔을 때 받고, 편집한 사진은 그때 편집한 모습으로 그린다.
 * 사진이 수천 장이어도 보이는 칸만 받는다. 화면을 바꿀 때 `signal`을 끊으면 지켜보던 칸을 놓는다.
 */
export function photoGrid(
  sections: DaySection[],
  loader: FileLoader,
  onOpen: (photo: Photo) => void,
  signal: AbortSignal,
  picking?: Picking,
): HTMLElement {
  const photoById = new Map(sections.flatMap((section) => section.photos.map((photo) => [photo.id, photo] as const)));
  /** 편집한 모습을 기다리는 칸. 그리기 전에 화면에서 멀어지면 끊어 줄에서 빠진다(docs/PHOTO_EDIT.md 4-2). */
  const drawing = new Map<Element, AbortController>();
  const showProblem = (cell: HTMLElement, error: unknown) => {
    cell.classList.add("is-missing");
    cell.append(h("span", { class: "cell-problem", text: fileProblemText(error) }));
  };
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        const cell = entry.target as HTMLElement;
        const photo = photoById.get(cell.dataset.photoId ?? "");
        const image = cell.querySelector("img");
        if (photo === undefined || image === null) continue;
        if (drawnEdit(photo.edit_json) === null) {
          // 편집이 없는 칸은 전과 같은 길이다. 한 번 받으면 더 지켜보지 않는다.
          if (!entry.isIntersecting) continue;
          observer.unobserve(cell);
          loader.load(photo.id, "thumb_sm", photo.sha256).then(
            (url) => {
              image.src = url;
            },
            (error: unknown) => showProblem(cell, error),
          );
          continue;
        }
        if (!entry.isIntersecting) {
          drawing.get(cell)?.abort();
          drawing.delete(cell);
          continue;
        }
        if (drawing.has(cell)) continue;
        const controller = new AbortController();
        drawing.set(cell, controller);
        loader.picture(photo, "thumb_sm", controller.signal).then(
          (url) => {
            drawing.delete(cell);
            observer.unobserve(cell);
            image.src = url;
          },
          (error: unknown) => {
            // 화면에서 멀어져 끊은 것이면 다시 가까워질 때 그린다.
            if (controller.signal.aborted) return;
            drawing.delete(cell);
            observer.unobserve(cell);
            showProblem(cell, error);
          },
        );
      }
    },
    { rootMargin: "600px 0px" },
  );
  signal.addEventListener(
    "abort",
    () => {
      observer.disconnect();
      for (const controller of drawing.values()) controller.abort();
    },
    { once: true },
  );

  const root = h("div", { class: "day-sections" });
  for (const section of sections) {
    const grid = h("div", { class: "photo-grid" });
    for (const photo of section.photos) {
      const duration = shownDurationMs(photo);
      const cell = h(
        "button",
        { class: "photo-cell", attrs: { type: "button", "aria-label": spokenSummary(photo), "data-photo-id": photo.id } },
        h("img", { attrs: { alt: "", decoding: "async" } }),
        photo.favorite && h("span", { class: "badge badge-favorite", text: "★", attrs: { "aria-hidden": "true" } }),
        duration !== null && h("span", { class: "badge badge-duration", text: clockText(duration) }),
      );
      cell.addEventListener("click", () => {
        if (picking?.isOn()) picking.toggle(photo);
        else onOpen(photo);
      });
      observer.observe(cell);
      grid.append(cell);
    }
    const day = h(
      "section",
      { class: "day-section" },
      h("h3", { class: "day-header" }, h("span", { text: section.title }), h("span", { class: "day-places", text: section.places })),
      grid,
    );
    // 날짜 묶음은 장 수만큼의 폭으로 옆으로 흐른다. 그리기 전에 자리를 어림하는 데 쓴다(app.css .day-section).
    day.style.setProperty("--n", String(section.photos.length));
    root.append(day);
  }
  return root;
}

/**
 * 고른 칸에 표시를 칠한다. 고르는 중이 아니면(`picked`가 `null`) 표시와 눌림 상태를 모두 뗀다.
 * 고르는 동안에는 칸이 사진을 여는 버튼이 아니라 켜고 끄는 버튼이라 `aria-pressed`로 알린다.
 */
export function markPicked(root: HTMLElement, picked: ReadonlySet<string> | null) {
  for (const cell of root.querySelectorAll<HTMLElement>(".photo-cell")) {
    const id = cell.dataset.photoId ?? "";
    if (picked === null) {
      cell.classList.remove("is-picked");
      cell.removeAttribute("aria-pressed");
    } else {
      cell.classList.toggle("is-picked", picked.has(id));
      cell.setAttribute("aria-pressed", String(picked.has(id)));
    }
  }
}
