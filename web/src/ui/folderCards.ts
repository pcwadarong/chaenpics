import type { FileLoader } from "../files/fileLoader.ts";
import type { FolderCard } from "../folders/folderCard.ts";
import { h } from "./dom.ts";

/**
 * 첫 화면의 폴더 카드. 위는 대표 사진 모자이크(시안 Main), 아래는 이름과 장 수다.
 * 카드 하나가 버튼 하나이고 이름표는 "이름, 장 수"다. 모자이크는 장식이라 읽히지 않는다.
 * 썸네일은 카드가 화면 가까이 왔을 때 받는다. 화면을 바꿀 때 `signal`을 끊으면 지켜보던 카드를 놓는다.
 */
export function homeFolderCards(
  cards: readonly FolderCard[],
  loader: FileLoader,
  onOpen: (folderId: string) => void,
  signal: AbortSignal,
): HTMLElement {
  const coverById = new Map(cards.flatMap((card) => card.covers.map((photo) => [photo.id, photo] as const)));
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        for (const image of entry.target.querySelectorAll<HTMLImageElement>("img[data-photo-id]")) {
          const photo = coverById.get(image.dataset.photoId ?? "");
          if (photo === undefined) continue;
          // 편집이 없으면 `load`와 같은 길이고, 편집한 사진은 편집한 모습으로 그린다. 표지는 서너 장이라 칸마다 끊지 않는다.
          loader.picture(photo, "thumb_sm", signal).then(
            (url) => {
              image.src = url;
            },
            // 받지 못한 칸은 빈 바탕으로 둔다. 사진 칸처럼 글을 적기에는 작고, 카드를 열면 그리드가 이유를 적는다.
            () => {
              if (!signal.aborted) image.remove();
            },
          );
        }
      }
    },
    { rootMargin: "600px 0px" },
  );
  signal.addEventListener("abort", () => observer.disconnect(), { once: true });

  return h(
    "div",
    { class: "subfolders home-cards" },
    ...cards.map(({ folder, meta, covers }) => {
      // 장 수에 따라 칸 배치만 바뀌고 모자이크의 크기는 같다(app.css .mosaic).
      const mosaic = h(
        "span",
        { class: "mosaic", attrs: { "aria-hidden": "true", "data-count": String(covers.length) } },
        ...covers.map((photo) =>
          h("span", { class: "mosaic-tile" }, h("img", { attrs: { alt: "", decoding: "async", "data-photo-id": photo.id } })),
        ),
      );
      const card = h(
        "button",
        { class: "subfolder-card folder-card", attrs: { type: "button", "aria-label": `${folder.name}, ${meta}` } },
        mosaic,
        h(
          "span",
          { class: "folder-card-text" },
          h("span", { class: "folder-card-name", text: folder.name }),
          h("span", { class: "meta", text: meta }),
        ),
      );
      card.addEventListener("click", () => onOpen(folder.id));
      if (covers.length > 0) observer.observe(mosaic);
      return card;
    }),
  );
}
