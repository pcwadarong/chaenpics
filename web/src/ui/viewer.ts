import type { Memo, Photo, PhotoLink } from "../api/types.ts";
import { shownDurationMs } from "../edit/photoEdit.ts";
import type { FileLoader } from "../files/fileLoader.ts";
import { byteText, clockText, dotted } from "../library/format.ts";
import { chipOrder, folderPath, type Library, localDay, localTimeText } from "../library/library.ts";
import { button, closeButton, h, iconButton } from "./dom.ts";
import { fileProblemText, spokenSummary } from "./photoGrid.ts";

/** 메모를 클립보드에 넣는다. 브라우저가 막으면(권한, 보안 출처가 아님) false. */
export async function copyText(text: string, clipboard: Pick<Clipboard, "writeText"> | undefined = navigator.clipboard): Promise<boolean> {
  if (clipboard === undefined) return false;
  try {
    await clipboard.writeText(text);
    return true;
  } catch {
    return false;
  }
}

/**
 * 열어도 되는 링크 주소. `http`, `https`만, 아이디나 비밀번호가 든 주소는 열지 않는다(docs/PLAN.md "메모와 링크").
 * 앱은 저장할 때 막지만 이미 저장된 것도 눌러서 열리면 안 된다.
 */
export function openableUrl(text: string): string | null {
  if (!URL.canParse(text)) return null;
  const url = new URL(text);
  if (url.protocol !== "http:" && url.protocol !== "https:") return null;
  if (url.username !== "" || url.password !== "") return null;
  return url.href;
}

/**
 * 한 장을 바꿔 그린다. 좁은 창에서는 정보가 사진 아래에 있어 내려 본 스크롤이 남으면 다음 사진 대신 정보가 보인다.
 * 그래서 바꿀 때마다 맨 위(사진)로 돌린다. 넓은 창에서는 이 칸이 스크롤하지 않아 늘 0이다.
 */
export function showPage(body: Pick<HTMLElement, "replaceChildren" | "scrollTop">, ...children: Node[]) {
  body.replaceChildren(...children);
  body.scrollTop = 0;
}

/** 라벨이 없으면 주소의 사이트 이름. */
const linkLabel = (link: PhotoLink) => link.label ?? (URL.canParse(link.url) ? new URL(link.url).hostname : link.url);

/** 보기가 앱에 알리는 것. 히스토리는 앱이 맡는다(ui/history.ts). */
export type ViewerEvents = {
  /** ←, →나 앞뒤 단추로 넘겼다. 히스토리를 쌓지 않고 주소만 바꾼다. */
  onMove: (photo: Photo) => void;
  /** 닫기 단추나 Esc로 닫았다. 뒤로가기와 같은 결과가 되게 앱이 히스토리를 옮긴다. */
  onClose: () => void;
};

export type Viewer = {
  /** 같은 목록의 다른 사진을 보인다. 목록에 없으면 `false`. */
  show: (photoId: string) => boolean;
  /** 앱이 닫는다(뒤로가기). `onClose`는 부르지 않는다. */
  dismiss: () => void;
};

/**
 * 사진 보기. 큰 썸네일과 정보(찍은 날, 태그, 메모, 링크, 필름, 폴더 경로). 읽기만 한다.
 * `photos`는 그리드에 보이던 순서라 ←, →로 앞뒤 사진을 본다.
 */
export function openViewer(library: Library, loader: FileLoader, photos: readonly Photo[], start: Photo, events: ViewerEvents): Viewer {
  let index = Math.max(
    0,
    photos.findIndex((photo) => photo.id === start.id),
  );
  const body = h("div", { class: "viewer-body" });
  const close = closeButton(() => dialog.close());
  const previous = iconButton("previous", "앞 사진", () => move(index - 1));
  const next = iconButton("next", "다음 사진", () => move(index + 1));
  const position = h("span", { class: "meta" });
  const dialog = h(
    "dialog",
    { class: "viewer", attrs: { "aria-label": "사진 보기" } },
    h("div", { class: "viewer-bar" }, h("span", { class: "viewer-nav" }, previous, position, next), close),
    body,
  );

  /** 지금 장의 그림을 기다리는 것. 장을 넘기거나 닫으면 끊어, 아직 그리지 않은 편집한 모습은 그리지 않는다. */
  let shown = new AbortController();

  let dismissed = false;

  // 닫을 때 쓰던 값을 버려 다음에 다시 열면 처음부터 그린다.
  dialog.addEventListener("close", () => {
    shown.abort();
    dialog.remove();
    if (!dismissed) events.onClose();
  });
  dialog.addEventListener("keydown", (event) => {
    if (event.target instanceof HTMLInputElement || event.target instanceof HTMLTextAreaElement) return;
    if (event.key === "ArrowLeft") move(index - 1);
    if (event.key === "ArrowRight") move(index + 1);
  });

  function move(nextIndex: number) {
    const photo = photos[nextIndex];
    if (photo === undefined || nextIndex === index) return;
    show(nextIndex);
    events.onMove(photo);
  }

  function show(nextIndex: number) {
    const photo = photos[nextIndex];
    if (photo === undefined) return;
    index = nextIndex;
    shown.abort();
    shown = new AbortController();
    previous.disabled = index === 0;
    next.disabled = index === photos.length - 1;
    position.textContent = `${index + 1} / ${photos.length}`;
    showPage(body, picture(photo), info(library, photo));
  }

  function picture(photo: Photo) {
    const image = h("img", { attrs: { alt: spokenSummary(photo) } });
    const frame = h("div", { class: "viewer-picture" }, image);
    // 늦게 끝난 그림이 넘긴 뒤의 장에 들어가지 않게, 이 장의 신호가 끊겼으면 버린다. 그림은 이 장의 `image`에만 넣는다.
    const signal = shown.signal;
    loader.picture(photo, "thumb_lg", signal).then(
      (url) => {
        if (!signal.aborted) image.src = url;
      },
      (error: unknown) => {
        if (!signal.aborted) frame.replaceChildren(h("p", { class: "status", text: fileProblemText(error) }));
      },
    );
    return frame;
  }

  document.body.append(dialog);
  show(index);
  dialog.showModal();

  return {
    show(photoId) {
      const found = photos.findIndex((photo) => photo.id === photoId);
      if (found === -1) return false;
      if (found !== index) show(found);
      return true;
    },
    dismiss() {
      dismissed = true;
      dialog.close();
    },
  };
}

function info(library: Library, photo: Photo): HTMLElement {
  const tagIds = library.tagIdsByPhoto.get(photo.id) ?? new Set<string>();
  const tags = [...tagIds]
    .flatMap((id) => library.tagById.get(id) ?? [])
    .toSorted((a, b) => chipOrder(a.kind) - chipOrder(b.kind) || (a.name < b.name ? -1 : 1));
  const memos = library.memosByPhoto.get(photo.id) ?? [];
  const links = library.linksByPhoto.get(photo.id) ?? [];
  const path = folderPath(library, photo.folder_id).map((folder) => folder.name);
  const duration = shownDurationMs(photo);
  const film = [photo.film_stock, photo.roll_no === null ? null : `롤 ${photo.roll_no}`].filter((part) => part !== null).join(" · ");

  return h(
    "div",
    { class: "viewer-info" },
    h(
      "div",
      { class: "info-head" },
      h("h2", { class: "info-title", text: "정보" }),
      h("span", { class: "meta", text: `${photo.file_name} · ${byteText(photo.bytes)}` }),
    ),
    h(
      "div",
      { class: "info-block" },
      h("span", { class: "info-label", text: "찍은 날" }),
      h("span", { class: "info-date", text: localTimeText(photo) }),
      photo.taken_at_override !== null &&
        h("span", { class: "meta", text: `파일 날짜 ${dotted(localDay(photo, photo.taken_at_original))}` }),
      duration !== null && h("span", { class: "meta", text: `길이 ${clockText(duration)}` }),
    ),
    tags.length > 0 &&
      h(
        "div",
        { class: "info-block" },
        h("span", { class: "info-label", text: "같이 나온 사람 · 태그" }),
        h("div", { class: "chips" }, ...tags.map((tag) => h("span", { class: "chip is-static", text: tag.name }))),
      ),
    h("div", { class: "info-block" }, h("span", { class: "info-label", text: "메모" }), ...memoRows(memos)),
    links.length > 0 &&
      h(
        "div",
        { class: "info-block" },
        h("span", { class: "info-label", text: "링크" }),
        ...links.map((link) => {
          const href = openableUrl(link.url);
          const content = [link.app !== null && h("span", { class: "app-badge", text: link.app }), linkLabel(link)];
          return href === null
            ? h("span", { class: "link-row is-blocked", attrs: { title: "열 수 없는 주소예요" } }, ...content)
            : h(
                "a",
                { class: "link-row", attrs: { href, target: "_blank", rel: "noopener noreferrer" } },
                ...content,
                h("span", { text: "↗" }),
              );
        }),
      ),
    h(
      "div",
      { class: "info-foot" },
      film !== "" && h("span", { class: "meta", text: film }),
      h("span", { class: "meta", text: path.join(" / ") }),
    ),
  );
}

function memoRows(memos: readonly Memo[]): HTMLElement[] {
  if (memos.length === 0) return [h("p", { class: "status", text: "메모가 없어요" })];
  return memos.map((memo) => {
    const result = h("span", { class: "copy-result", attrs: { role: "status" } });
    const copy = button("복사", async () => {
      copy.disabled = true;
      const copied = await copyText(memo.body);
      result.textContent = copied ? "복사했어요" : "복사하지 못했어요. 글을 직접 골라 복사해 주세요";
      copy.disabled = false;
    });
    return h("div", { class: "memo" }, h("p", { class: "memo-body", text: memo.body }), h("div", { class: "memo-actions" }, copy, result));
  });
}
