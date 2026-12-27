import { NO_FILTER, type PhotoFilter } from "../folders/folderDetail.ts";

/** 오른쪽 칸에 그리는 화면. */
export type View =
  | { kind: "home" }
  | { kind: "folder"; folderId: string; filter: PhotoFilter }
  /** `openedIn`은 검색을 연 폴더라 칩으로 남고, `scopeId`는 그 칩을 켰을 때만 같은 값이다. */
  | { kind: "search"; text: string; off: ReadonlySet<string>; scopeId: string | null; openedIn: string | null; back: View };

/** 히스토리 한 칸이 가리키는 곳. `photo`가 있으면 `view` 위에 그 사진을 크게 연다. */
export type Place = { view: View; photo: string | null };

/**
 * 주소에는 폴더와 사진의 id만 둔다. 거르기, 검색어, 검색을 연 폴더는 히스토리 state(`SavedPlace`)에만 둔다.
 *
 * | 주소 | 화면 |
 * | --- | --- |
 * | `/` | 모든 폴더 |
 * | `/folders/:id` | 폴더 안 |
 * | `/search` | 검색 |
 * | `/photos/:id` | 사진 크게 보기 |
 *
 * `/api`, `/cdn-cgi`, `/login`(Apple의 돌아올 주소)과 겹치지 않는다.
 */
export function placeUrl(place: Place): string {
  if (place.photo !== null) return `/photos/${encodeURIComponent(place.photo)}`;
  return viewUrl(place.view);
}

function viewUrl(view: View): string {
  if (view.kind === "folder") return `/folders/${encodeURIComponent(view.folderId)}`;
  if (view.kind === "search") return "/search";
  return "/";
}

/**
 * state 없이 주소만 있을 때(주소를 쳐서 들어옴, 새 탭) 어디인지. 모르는 주소는 `null`이다.
 * 사진은 어느 목록에서 열었는지 모르므로 `view`를 비워 두고, 부르는 쪽이 그 사진의 폴더로 채운다.
 */
export function readUrl(pathname: string): { view: View; photo: string | null } | { photoOnly: string } | null {
  const parts = pathname.split("/").filter((part) => part !== "");
  const id = parts[1] === undefined ? null : safeDecode(parts[1]);
  if (parts.length === 0) return { view: { kind: "home" }, photo: null };
  if (parts.length === 1 && parts[0] === "search") return { view: emptySearch(null, { kind: "home" }), photo: null };
  if (parts.length === 2 && parts[0] === "folders" && id !== null)
    return { view: { kind: "folder", folderId: id, filter: NO_FILTER }, photo: null };
  if (parts.length === 2 && parts[0] === "photos" && id !== null) return { photoOnly: id };
  return null;
}

const safeDecode = (text: string) => {
  try {
    const decoded = decodeURIComponent(text);
    return decoded === "" ? null : decoded;
  } catch {
    return null;
  }
};

export const emptySearch = (openedIn: string | null, back: View): View => ({
  kind: "search",
  text: "",
  off: new Set(),
  scopeId: openedIn,
  openedIn,
  back: back.kind === "search" ? back.back : back,
});

/** 히스토리 state에 넣는 모양. Set을 배열로 바꿔 어느 브라우저에서도 그대로 저장되게 한다. */
export type SavedView =
  | { kind: "home" }
  | { kind: "folder"; folderId: string; favoritesOnly: boolean; tagIds: string[] }
  | { kind: "search"; text: string; off: string[]; scopeId: string | null; openedIn: string | null; back: SavedView };

export type SavedPlace = { view: SavedView; photo: string | null };

export function savePlace(place: Place): SavedPlace {
  return { view: saveView(place.view), photo: place.photo };
}

function saveView(view: View): SavedView {
  if (view.kind === "folder")
    return { kind: "folder", folderId: view.folderId, favoritesOnly: view.filter.favoritesOnly, tagIds: [...view.filter.tagIds] };
  if (view.kind === "search")
    return {
      kind: "search",
      text: view.text,
      off: [...view.off],
      scopeId: view.scopeId,
      openedIn: view.openedIn,
      back: saveView(view.back),
    };
  return { kind: "home" };
}

/** 다른 판의 state나 깨진 값이면 `null`. 부르는 쪽이 주소로 다시 읽는다. */
export function loadPlace(saved: unknown): Place | null {
  if (typeof saved !== "object" || saved === null) return null;
  const { view, photo } = saved as { view?: unknown; photo?: unknown };
  const loaded = loadView(view);
  if (loaded === null || (photo !== null && typeof photo !== "string")) return null;
  return { view: loaded, photo };
}

function loadView(saved: unknown): View | null {
  if (typeof saved !== "object" || saved === null) return null;
  const value = saved as Record<string, unknown>;
  if (value.kind === "home") return { kind: "home" };
  if (value.kind === "folder" && typeof value.folderId === "string" && isStrings(value.tagIds))
    return {
      kind: "folder",
      folderId: value.folderId,
      filter: { favoritesOnly: value.favoritesOnly === true, tagIds: new Set(value.tagIds) },
    };
  if (value.kind === "search" && typeof value.text === "string" && isStrings(value.off)) {
    const back = loadView(value.back);
    if (back === null) return null;
    const idOrNull = (id: unknown) => (typeof id === "string" ? id : null);
    return {
      kind: "search",
      text: value.text,
      off: new Set(value.off),
      scopeId: idOrNull(value.scopeId),
      openedIn: idOrNull(value.openedIn),
      back,
    };
  }
  return null;
}

const isStrings = (value: unknown): value is string[] => Array.isArray(value) && value.every((item) => typeof item === "string");

/** 같은 화면인지. 같으면 다시 그리지 않아 보던 자리와 입력이 그대로다. */
export const sameView = (a: View, b: View) => JSON.stringify(saveView(a)) === JSON.stringify(saveView(b));
