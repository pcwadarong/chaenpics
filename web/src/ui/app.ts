import type { Client } from "../api/client.ts";
import type { Folder, Photo } from "../api/types.ts";
import { type ExportDeps, type ExportRequest, openExport } from "../export/exportPanel.ts";
import type { FileLoader } from "../files/fileLoader.ts";
import { folderCard } from "../folders/folderCard.ts";
import { folderDetail, NO_FILTER, type PhotoFilter, photoCountUnder } from "../folders/folderDetail.ts";
import { byteText, countText, photoCountText } from "../library/format.ts";
import { daySections, folderIdsUnder, folderPath, type Library, newestFirst, withPhotos } from "../library/library.ts";
import { type SearchIndex, search, searchIndex, words } from "../search/search.ts";
import { type Trashed, toggled, trashRequest, trashTargets, trashTexts, undoRequest, undoTexts } from "../trash/trash.ts";
import { openConfirmSheet, showUndoNotice } from "../trash/trashUi.ts";
import { button, closeButton, h, icon, iconButton, present } from "./dom.ts";
import { drawer } from "./drawer.ts";
import { homeFolderCards } from "./folderCards.ts";
import { markPicked, photoGrid } from "./photoGrid.ts";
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
  received: Library,
  loader: FileLoader,
  exportDeps: ExportDeps,
  trash: TrashDeps,
  onSignOut?: () => Promise<SignOutResult>,
) {
  /** 휴지통으로 보내거나 되돌리면 사진 목록만 바꿔 끼운다. 목록을 다시 받지 않아서 보던 화면이 그대로다. */
  let library = received;
  let index: SearchIndex = searchIndex(library);
  /** 고르는 중이면 고른 사진 id, 아니면 `null`. 화면을 바꾸면 푼다. */
  let picked: Set<string> | null = null;
  /** 지금 화면의 그리드와 선택 막대. 고를 때마다 다시 그리지 않고 표시만 바꾼다. */
  let pickedGrid: HTMLElement | null = null;
  let pickBar: { count: HTMLElement; send: HTMLButtonElement } | null = null;
  // 다시 그렸으면 지난 라이브러리의 되돌리기 알림은 쓸 수 없다. 누르면 떠난 화면에 그린다.
  document.querySelector(".undo-notice")?.remove();
  const expanded = new Set(library.folders.map((folder) => folder.id));
  const tree = h("ul", { class: "folder-tree", attrs: { "aria-label": "폴더" } });
  const pane = h("section", { class: "pane" });
  let view: View = { kind: "home" };
  /** 화면을 바꿀 때 지난 화면의 그리드가 지켜보던 칸을 놓는다. */
  let screen = new AbortController();

  // 좁은 창에서는 사이드바를 숨기고 위 막대의 단추로 서랍에 담아 연다. 폭은 app.css의 @media와 같다.
  const opener = iconButton("menu", "폴더 목록", () => folders.open(), "menu-button");
  opener.setAttribute("aria-haspopup", "dialog");
  opener.setAttribute("aria-expanded", "false");
  const sidebar = h(
    "aside",
    { class: "sidebar" },
    h(
      "div",
      { class: "sidebar-head" },
      h(
        "div",
        { class: "sidebar-top" },
        h("p", { class: "app-name", text: "chaenpics" }),
        closeButton(() => folders.close()),
      ),
      button("folders", () => go({ kind: "home" }), "tab-title"),
      searchField(() => go(searchFrom(null))),
    ),
    tree,
    // 가끔 쓰는 것은 나무 아래로 내린다. 업로드 패널이 덮는 만큼은 .sidebar의 아래 여백이 비운다.
    h(
      "div",
      { class: "sidebar-foot" },
      button(
        "전체 빼내기",
        () => {
          // 서랍이 다 닫힌 뒤에 연다. 먼저 열면 내보내기 창이 숨은 사이드바의 이 단추를 기억해, 닫을 때 초점이 갈 곳을 잃는다.
          folders.close(() => exportPhotos({ kind: "all", seen: library.photos }, "전체", library.photos));
        },
        "link-button",
      ),
      onSignOut && signOutButton(onSignOut),
    ),
  );
  const shell = h(
    "div",
    { class: "shell" },
    sidebar,
    h("div", { class: "main" }, h("header", { class: "topbar" }, opener, h("p", { class: "app-name", text: "chaenpics" })), pane),
  );
  const drawerDialog = h("dialog", { class: "drawer", attrs: { "aria-label": "폴더 목록" } });
  // 다시 그릴 때마다(휴지통 보내기, 목록 새로 읽기) 지난 서랍이 창 폭을 지켜보던 것을 놓는다.
  mounted.abort();
  mounted = new AbortController();
  const folders = drawer({ dialog: drawerDialog, sidebar, home: shell, opener, narrow: matchMedia(NARROW), signal: mounted.signal });
  root.replaceChildren(shell, drawerDialog);
  go(view);

  /** 다른 화면으로 가거나 목록이 바뀌면 고른 것을 푼다. */
  function go(next: View) {
    folders.close();
    view = next;
    picked = null;
    draw();
  }

  /** 지금 화면을 다시 그린다. 고른 것은 그대로다. */
  function draw() {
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

  /** 첫 화면. 시안 Main처럼 맨 위 폴더를 대표 사진 모자이크 카드로 늘어놓는다. 나무와 같은 곳으로 간다. */
  function drawHome() {
    const bytes = library.photos.reduce((sum, photo) => sum + photo.bytes, 0);
    const roots = library.childrenOf.get(null) ?? [];
    pane.replaceChildren(
      ...present([
        h("h1", { class: "screen-title", text: "모든 폴더" }),
        h("p", {
          class: "meta",
          text: `폴더 ${countText(library.folders.length)} · 사진 ${photoCountText(library.photos.length)} · ${byteText(bytes)}`,
        }),
        roots.length === 0
          ? h("p", { class: "empty", text: "아직 폴더가 없어요" })
          : homeFolderCards(
              roots.map((folder) => folderCard(library, folder)),
              loader,
              openFolder,
              screen.signal,
            ),
      ]),
    );
  }

  /** 폴더 안 화면 위의 하위 폴더 카드. 이름과 장 수만 둔다. */
  function folderCards(folders: readonly { folder: Folder; photoCount: number }[]) {
    return h(
      "div",
      { class: "subfolders" },
      ...folders.map(({ folder, photoCount }) => {
        const card = button(folder.name, () => openFolder(folder.id), "subfolder-card");
        card.append(h("span", { class: "meta", text: countText(photoCount) }));
        return card;
      }),
    );
  }

  function drawFolder(current: Extract<View, { kind: "folder" }>) {
    const folder = library.folderById.get(current.folderId);
    if (folder === undefined) {
      pane.replaceChildren(h("p", { class: "empty", text: "이 폴더가 없어요. 다시 읽으면 생길 수 있어요." }));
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
            pickToggle(draw),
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
        detail.subfolders.length > 0 && folderCards(detail.subfolders),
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
        detail.photos.length === 0 ? h("p", { class: "empty", text: detail.emptyText }) : grid(detail.photos),
        selectionBar(),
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
      // 결과가 바뀌면 고른 것을 푼다. 보이지 않는 사진이 고른 채로 남지 않게.
      picked = null;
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
        picked = null;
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
                  picked = null;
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
            result.hasFilters && photos.length > 0 && pickToggle(drawResults, "link-button"),
          ),
          ambiguous !== undefined &&
            h("p", { class: "meta count-line", text: `‘${ambiguous.text}’의 뜻이 여러 가지예요. 아닌 칩은 눌러서 꺼 주세요` }),
          unknown.length > 0 &&
            h("p", { class: "meta count-line", text: `이름이 아닌 말은 사진 메모에서 찾았어요 · ${unknown.join(", ")}` }),
          !result.hasFilters
            ? h("p", { class: "empty", text: "이름이나 메모의 말로 찾아요. 띄어 쓴 말은 모두 맞아야 해요." })
            : photos.length === 0
              ? h("p", { class: "empty", text: inScope ? "이 폴더와 하위 폴더에는 맞는 사진이 없어요" : "맞는 사진이 없어요" })
              : grid(photos),
          selectionBar(),
        ]),
      );
    }

    if (isNew) {
      pane.replaceChildren(
        h(
          "div",
          { class: "search-bar" },
          h("label", { class: "search-box" }, icon("search"), input),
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
    const liveCount = photos.filter((photo) => photo.live_video_key != null).length;
    const editedCount = photos.filter((photo) => photo.edit_json != null).length;
    openExport({ scope, title, count: photos.length, liveCount, bytes, largest, editedCount }, exportDeps);
  }

  function grid(photos: Photo[]) {
    // 고를 때 짝을 함께 넣는 것은 이 그리드에 보이는 칸까지다(앱의 보이는 칸 기준과 같다).
    const visible = new Set(photos.map(({ id }) => id));
    const element = photoGrid(daySections(photos), loader, (photo) => openViewer(library, loader, photos, photo), screen.signal, {
      isOn: () => picked !== null,
      toggle: (photo) => {
        if (picked === null) return;
        picked = toggled(library, visible, picked, photo.id);
        drawPicked();
      },
    });
    pickedGrid = element;
    markPicked(element, picked);
    return element;
  }

  /** "선택"과 "선택 취소". 누르면 그 화면을 다시 그린다. */
  function pickToggle(redraw: () => void, className = "button") {
    return button(
      picked === null ? "선택" : "선택 취소",
      () => {
        picked = picked === null ? new Set() : null;
        redraw();
      },
      className,
      { "aria-pressed": String(picked !== null) },
    );
  }

  /** 고르는 동안 그리드 아래에 붙는 막대. 앱의 선택 바처럼 ink 바탕에 장 수와 빨간 삭제다. */
  function selectionBar() {
    if (picked === null) {
      pickBar = null;
      return false;
    }
    const count = h("p", { class: "pick-count", attrs: { "aria-live": "polite" } });
    const send = button("휴지통으로 보내기", () => confirmTrash(), "button button-danger");
    pickBar = { count, send };
    drawPicked();
    return h("div", { class: "pick-bar", attrs: { role: "toolbar", "aria-label": "고른 사진" } }, count, send);
  }

  function drawPicked() {
    if (pickedGrid !== null) markPicked(pickedGrid, picked);
    if (pickBar === null || picked === null) return;
    const ids = trashTargets(library, picked);
    const bytes = ids.reduce((sum, id) => sum + (library.photoById.get(id)?.bytes ?? 0), 0);
    pickBar.count.textContent = ids.length === 0 ? "사진을 눌러 골라 주세요" : `${photoCountText(ids.length)} 선택 · ${byteText(bytes)}`;
    pickBar.send.disabled = ids.length === 0;
  }

  /** 장 수를 확인받고 보낸다. 실패하면 시트가 열린 채 이유를 보이고 고른 사진도 그대로다. */
  function confirmTrash() {
    if (picked === null) return;
    const ids = trashTargets(library, picked);
    if (ids.length === 0) return;
    // 되돌리지 못했을 때 어느 사진인지 알리려고 이름을 받아 둔다. 보내고 나면 목록에 없다.
    const names = new Map(ids.map((id) => [id, library.photoById.get(id)?.file_name ?? id]));
    openConfirmSheet({
      texts: trashTexts(ids.length),
      tone: "danger",
      run: trashRequest(trash.client, ids),
      reload: trash.reload,
      onDone: (result) => {
        const gone = new Set(result.trashedIds);
        setPhotos(library.photos.filter((photo) => !gone.has(photo.id)));
        showUndoNotice(result.summary, result.changeId === null ? null : (resume) => confirmUndo(result, names, resume));
      },
    });
  }

  function confirmUndo(result: Trashed, names: ReadonlyMap<string, string>, resume: () => void) {
    openConfirmSheet({
      texts: undoTexts(result.count),
      tone: "accent",
      run: undoRequest(trash.client, result, names),
      reload: trash.reload,
      onCancel: resume,
      onDone: ({ restored, reload }) => {
        document.querySelector(".undo-notice")?.remove();
        if (reload) {
          trash.reload();
          return;
        }
        const back = new Map(restored.map((photo) => [photo.id, photo]));
        setPhotos([...library.photos.filter((photo) => !back.has(photo.id)), ...back.values()]);
        showUndoNotice(`사진 ${photoCountText(restored.length)}을 되돌렸어요`, null);
      },
    });
  }

  /** 사진 목록을 바꿔 끼우고 보던 화면을 다시 그린다. 고른 것은 푼다. */
  function setPhotos(photos: Photo[]) {
    library = withPhotos(library, photos);
    index = searchIndex(library);
    go(view);
  }
}

/** 서랍을 쓰는 폭. app.css의 `@media (max-width: 899px)`와 같아야 한다. */
const NARROW = "(max-width: 899px)";

/** 지금 그려 둔 화면의 수명. `mountApp`을 다시 부르면 끊는다. */
let mounted = new AbortController();

/** 휴지통 보내기와 되돌리기가 쓰는 것. `reload`는 목록을 처음부터 다시 받는다. */
export type TrashDeps = { client: Client; reload: () => void };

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

/** 사이드바의 검색. 맥의 사이드바 검색칸처럼 보이지만 누르면 검색 화면으로 간다. */
function searchField(onClick: () => void) {
  const element = button("", onClick, "search-field");
  element.append(icon("search"), h("span", { text: "검색" }));
  return element;
}
