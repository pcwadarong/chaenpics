import type { Folder, Photo } from "../api/types.ts";
import { type ExportDeps, type ExportRequest, openExport } from "../export/exportPanel.ts";
import type { FileLoader } from "../files/fileLoader.ts";
import { folderDetail, NO_FILTER, type PhotoFilter, photoCountUnder } from "../folders/folderDetail.ts";
import { byteText, countText, photoCountText } from "../library/format.ts";
import { daySections, folderIdsUnder, folderPath, type Library, newestFirst } from "../library/library.ts";
import { type SearchIndex, search, searchIndex, words } from "../search/search.ts";
import { button, h, present } from "./dom.ts";
import { photoGrid } from "./photoGrid.ts";
import { openViewer } from "./viewer.ts";

type View =
  | { kind: "home" }
  | { kind: "folder"; folderId: string; filter: PhotoFilter }
  /** `openedIn`은 검색을 연 폴더라 칩으로 남고, `scopeId`는 그 칩을 켰을 때만 같은 값이다. */
  | { kind: "search"; text: string; off: ReadonlySet<string>; scopeId: string | null; openedIn: string | null; back: View };

/**
 * 받은 라이브러리로 그리는 화면 전체. 왼쪽은 폴더 나무, 오른쪽은 폴더 안이나 검색이다.
 * 어느 화면에 있는지는 메모리에만 둔다. 주소에는 아무것도 쓰지 않는다.
 */
/**
 * `onSignOut`이 있으면 왼쪽 위에 "로그아웃"을 둔다. 이 브라우저만 로그아웃한다(`SignOutResult`).
 * 로컬 개발의 가짜 로그인에는 없다.
 */
export function mountApp(
  root: HTMLElement,
  library: Library,
  loader: FileLoader,
  exportDeps: ExportDeps,
  onSignOut?: () => Promise<SignOutResult>,
) {
  const index: SearchIndex = searchIndex(library);
  const expanded = new Set(library.folders.map((folder) => folder.id));
  const tree = h("ul", { class: "folder-tree", attrs: { "aria-label": "폴더" } });
  const pane = h("section", { class: "pane" });
  let view: View = { kind: "home" };
  /** 화면을 바꿀 때 지난 화면의 그리드가 지켜보던 칸을 놓는다. */
  let screen = new AbortController();

  root.replaceChildren(
    h(
      "div",
      { class: "shell" },
      h(
        "aside",
        { class: "sidebar" },
        h(
          "div",
          { class: "sidebar-head" },
          h("p", { class: "app-name", text: "chaenpics" }),
          h(
            "span",
            {},
            button("검색", () => go(searchFrom(null)), "link-button"),
            button("전체 빼내기", () => exportPhotos({ kind: "all", seen: library.photos }, "전체", library.photos), "link-button"),
            onSignOut && signOutButton(onSignOut),
          ),
        ),
        button("folders", () => go({ kind: "home" }), "tab-title"),
        tree,
      ),
      pane,
    ),
  );
  go(view);

  function go(next: View) {
    view = next;
    screen.abort();
    screen = new AbortController();
    drawTree();
    if (view.kind === "home") drawHome();
    if (view.kind === "folder") drawFolder(view);
    if (view.kind === "search") drawSearch(view, true);
  }

  function searchFrom(scopeId: string | null): View {
    return { kind: "search", text: "", off: new Set(), scopeId, openedIn: scopeId, back: view.kind === "search" ? view.back : view };
  }

  function openFolder(folderId: string) {
    go({ kind: "folder", folderId, filter: NO_FILTER });
  }

  function drawTree() {
    const selectedId = view.kind === "folder" ? view.folderId : null;
    const rows: HTMLElement[] = [];
    const visit = (parentId: string | null, depth: number) => {
      for (const folder of library.childrenOf.get(parentId) ?? []) {
        const children = library.childrenOf.get(folder.id) ?? [];
        const isOpen = expanded.has(folder.id);
        const toggle =
          children.length === 0
            ? h("span", { class: "tree-toggle" })
            : button(
                isOpen ? "▾" : "▸",
                () => {
                  if (isOpen) expanded.delete(folder.id);
                  else expanded.add(folder.id);
                  drawTree();
                },
                "tree-toggle",
                { "aria-expanded": String(isOpen), "aria-label": `${folder.name} ${isOpen ? "접기" : "펼치기"}` },
              );
        const open = button(
          folder.name,
          () => openFolder(folder.id),
          "tree-name",
          folder.id === selectedId ? { "aria-current": "page" } : {},
        );
        open.append(h("span", { class: "tree-count", text: countText(photoCountUnder(library, folder.id)) }));
        const row = h("li", { class: folder.id === selectedId ? "is-selected" : "" }, toggle, open);
        row.style.setProperty("--depth", String(depth));
        rows.push(row);
        if (isOpen) visit(folder.id, depth + 1);
      }
    };
    visit(null, 0);
    tree.replaceChildren(...rows);
  }

  function drawHome() {
    const bytes = library.photos.reduce((sum, photo) => sum + photo.bytes, 0);
    pane.replaceChildren(
      h("h1", { class: "screen-title", text: "모든 폴더" }),
      h("p", {
        class: "meta",
        text: `폴더 ${countText(library.folders.length)} · 사진 ${photoCountText(library.photos.length)} · ${byteText(bytes)}`,
      }),
      h("p", { class: "status", text: "왼쪽에서 폴더를 고르거나 검색해 주세요." }),
    );
  }

  function drawFolder(current: Extract<View, { kind: "folder" }>) {
    const folder = library.folderById.get(current.folderId);
    if (folder === undefined) {
      pane.replaceChildren(h("p", { class: "status", text: "이 폴더가 없어요. 다시 읽으면 생길 수 있어요." }));
      return;
    }
    const detail = folderDetail(library, folder, current.filter);
    const setFilter = (filter: PhotoFilter) => go({ ...current, filter });
    const filtered = current.filter.favoritesOnly || current.filter.tagIds.size > 0;
    const chip = (text: string, isOn: boolean, onClick: () => void, className = "chip") =>
      button(text, onClick, `${className}${isOn ? " is-on" : ""}`, { "aria-pressed": String(isOn) });

    pane.replaceChildren(
      ...present([
        breadcrumb(folder),
        h(
          "div",
          { class: "screen-head" },
          h("h1", { class: "screen-title", text: folder.name }),
          h(
            "span",
            { class: "screen-actions" },
            button("이 폴더에서 검색", () => go(searchFrom(folder.id)), "button"),
            // 거르는 중이면 보이는 사진만, 아니면 하위 폴더까지 폴더째로 내보낸다.
            button(
              "ZIP으로 내보내기",
              () => {
                if (filtered) exportPhotos({ kind: "photos", photos: detail.photos }, folder.name, detail.photos);
                else {
                  const ids = folderIdsUnder(library, folder.id);
                  const seen = library.photos.filter((photo) => ids.has(photo.folder_id));
                  exportPhotos({ kind: "folder", folderId: folder.id, seen }, folder.name, seen);
                }
              },
              "button",
            ),
          ),
        ),
        h("p", { class: "meta", text: detail.meta }),
        detail.subfolders.length > 0 &&
          h(
            "div",
            { class: "subfolders" },
            ...detail.subfolders.map(({ folder: child, photoCount }) => {
              const card = button(child.name, () => openFolder(child.id), "subfolder-card");
              card.append(h("span", { class: "meta", text: countText(photoCount) }));
              return card;
            }),
          ),
        detail.showsChips &&
          h(
            "div",
            { class: "chips", attrs: { role: "group", "aria-label": "거르기" } },
            button("전체", () => setFilter(NO_FILTER), `chip chip-all${filtered ? "" : " is-on"}`, { "aria-pressed": String(!filtered) }),
            chip(
              "★",
              current.filter.favoritesOnly,
              () => setFilter({ ...current.filter, favoritesOnly: !current.filter.favoritesOnly }),
              "chip chip-favorite",
            ),
            ...detail.tags.map((tag) =>
              chip(tag.name, current.filter.tagIds.has(tag.id), () => {
                const tagIds = new Set(current.filter.tagIds);
                if (!tagIds.delete(tag.id)) tagIds.add(tag.id);
                setFilter({ ...current.filter, tagIds });
              }),
            ),
          ),
        detail.countText !== null && h("p", { class: "meta count-line", text: detail.countText }),
        detail.photos.length === 0 ? h("p", { class: "status", text: detail.emptyText }) : grid(detail.photos),
      ]),
    );
  }

  function breadcrumb(folder: Folder) {
    const ancestors = folderPath(library, folder.id).slice(0, -1);
    return h(
      "nav",
      { class: "breadcrumb meta", attrs: { "aria-label": "경로" } },
      button("folders", () => go({ kind: "home" }), "link-button"),
      ...ancestors.flatMap((ancestor) => [" / ", button(ancestor.name, () => openFolder(ancestor.id), "link-button")]),
      " /",
    );
  }

  /** 검색 화면. 입력창은 그대로 두고 결과만 다시 그려야 글을 치는 동안 커서를 잃지 않는다. */
  function drawSearch(current: Extract<View, { kind: "search" }>, isNew: boolean) {
    const results = h("div", { class: "search-results" });
    const input = h("input", {
      class: "search-input",
      attrs: { type: "search", "aria-label": "검색", placeholder: "장소, 사람, 반려동물, 태그, 폴더, 필름", autocomplete: "off" },
    });
    input.value = current.text;
    input.addEventListener("input", () => {
      // 지웠다가 다시 쓴 말은 새로 쓴 말이라 칩도 켜진 채로 나온다(앱과 같다).
      const ids = new Set(words(index, input.value).flatMap((word) => word.meanings.map((meaning) => meaning.id)));
      view = { ...current, text: input.value, off: new Set([...current.off].filter((id) => ids.has(id))) };
      current = view;
      drawResults();
    });
    input.addEventListener("keydown", (event) => {
      if (event.key === "Escape") go(current.back);
    });

    function drawResults() {
      screen.abort();
      screen = new AbortController();
      const result = search(index, current);
      const scope = current.openedIn === null ? undefined : library.folderById.get(current.openedIn);
      const inScope = current.scopeId !== null;
      const toggle = (id: string) => {
        const off = new Set(current.off);
        if (!off.delete(id)) off.add(id);
        view = { ...current, off };
        current = view;
        drawResults();
      };
      const unknown = result.words.filter((word) => word.meanings.length === 0).map((word) => `‘${word.text}’`);
      const photos = newestFirst(result.photoIds.flatMap((id) => library.photoById.get(id) ?? []));
      const hasSubfolders = inScope && (library.childrenOf.get(current.scopeId ?? "")?.length ?? 0) > 0;
      const ambiguous = result.words.find((word) => word.meanings.filter((meaning) => !current.off.has(meaning.id)).length > 1);

      results.replaceChildren(
        ...present([
          h(
            "div",
            { class: "chips", attrs: { role: "group", "aria-label": "알아들은 말" } },
            scope !== undefined &&
              button(
                `${scope.name} 안에서`,
                () => {
                  view = { ...current, scopeId: inScope ? null : scope.id };
                  current = view;
                  drawResults();
                },
                `chip${inScope ? " is-on" : ""}`,
                { "aria-pressed": String(inScope), "aria-label": `${scope.name} 안에서만 찾기` },
              ),
            ...result.meanings.map((meaning) => {
              const isOn = !current.off.has(meaning.id);
              return button(meaning.title, () => toggle(meaning.id), `chip${isOn ? " is-on" : ""}`, { "aria-pressed": String(isOn) });
            }),
            result.hasFilters &&
              h("span", { class: "meta", text: `→ ${photoCountText(photos.length)}${hasSubfolders ? " · 하위 폴더 포함" : ""}` }),
            result.hasFilters &&
              photos.length > 0 &&
              button("ZIP으로 내보내기", () => exportPhotos({ kind: "photos", photos }, "검색 결과", photos), "link-button"),
          ),
          ambiguous !== undefined &&
            h("p", { class: "meta count-line", text: `‘${ambiguous.text}’의 뜻이 여러 가지예요. 아닌 칩은 눌러서 꺼 주세요` }),
          unknown.length > 0 &&
            h("p", { class: "meta count-line", text: `이름이 아닌 말은 사진 메모에서 찾았어요 · ${unknown.join(", ")}` }),
          !result.hasFilters
            ? h("p", { class: "status", text: "이름이나 메모의 말로 찾아요. 띄어 쓴 말은 모두 맞아야 해요." })
            : photos.length === 0
              ? h("p", { class: "status", text: inScope ? "이 폴더와 하위 폴더에는 맞는 사진이 없어요" : "맞는 사진이 없어요" })
              : grid(photos),
        ]),
      );
    }

    if (isNew) {
      pane.replaceChildren(
        h(
          "div",
          { class: "search-bar" },
          input,
          button("취소", () => go(current.back), "button"),
        ),
        results,
      );
      input.focus();
    }
    drawResults();
  }

  function exportPhotos(scope: ExportRequest["scope"], title: string, photos: readonly Photo[]) {
    const bytes = photos.reduce((sum, photo) => sum + photo.bytes, 0);
    const largest = photos.reduce((most, photo) => Math.max(most, photo.bytes), 0);
    openExport({ scope, title, count: photos.length, bytes, largest }, exportDeps);
  }

  function grid(photos: Photo[]) {
    return photoGrid(daySections(photos), loader, (photo) => openViewer(library, loader, photos, photo), screen.signal);
  }
}

/** `done`이면 페이지를 다시 불러오는 중, `canceled`면 묻는 창에서 그만둠, `failed`면 서버에 닿지 못해 쿠키가 그대로다. */
export type SignOutResult = "done" | "canceled" | "failed";

/** 누르면 끝날 때까지 다시 누를 수 없다. 그만뒀거나 서버에 닿지 못하면 그대로 머물고 다시 누를 수 있다. */
function signOutButton(onSignOut: () => Promise<SignOutResult>) {
  const element = button(
    "로그아웃",
    async () => {
      element.disabled = true;
      element.textContent = "로그아웃 중";
      const result = await onSignOut();
      if (result === "done") return;
      element.disabled = false;
      element.textContent = result === "failed" ? "로그아웃하지 못했어요. 다시 누르기" : "로그아웃";
    },
    "link-button",
  );
  return element;
}
