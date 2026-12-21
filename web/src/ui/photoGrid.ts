import type { Photo } from "../api/types.ts";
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
 * 날짜 머리글로 나눈 사진 그리드. 썸네일은 칸이 화면 가까이 왔을 때 받는다.
 * 사진이 수천 장이어도 보이는 칸만 받는다. 화면을 바꿀 때 `signal`을 끊으면 지켜보던 칸을 놓는다.
 */
export function photoGrid(sections: DaySection[], loader: FileLoader, onOpen: (photo: Photo) => void, signal: AbortSignal): HTMLElement {
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        const cell = entry.target as HTMLElement;
        const photoId = cell.dataset.photoId;
        const image = cell.querySelector("img");
        if (photoId === undefined || image === null) continue;
        loader.load(photoId, "thumb_sm").then(
          (url) => {
            image.src = url;
          },
          (error: unknown) => {
            cell.classList.add("is-missing");
            cell.append(h("span", { class: "cell-problem", text: fileProblemText(error) }));
          },
        );
      }
    },
    { rootMargin: "600px 0px" },
  );
  signal.addEventListener("abort", () => observer.disconnect(), { once: true });

  const root = h("div", { class: "day-sections" });
  for (const section of sections) {
    const grid = h("div", { class: "photo-grid" });
    for (const photo of section.photos) {
      const cell = h(
        "button",
        { class: "photo-cell", attrs: { type: "button", "aria-label": spokenSummary(photo), "data-photo-id": photo.id } },
        h("img", { attrs: { alt: "", decoding: "async" } }),
        photo.favorite && h("span", { class: "badge badge-favorite", text: "★", attrs: { "aria-hidden": "true" } }),
        photo.duration_ms !== null && h("span", { class: "badge badge-duration", text: clockText(photo.duration_ms) }),
      );
      cell.addEventListener("click", () => onOpen(photo));
      observer.observe(cell);
      grid.append(cell);
    }
    root.append(
      h(
        "section",
        { class: "day-section" },
        h("h3", { class: "day-header" }, h("span", { text: section.title }), h("span", { class: "day-places", text: section.places })),
        grid,
      ),
    );
  }
  return root;
}
