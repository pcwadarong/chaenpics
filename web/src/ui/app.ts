import type { Client } from "../api/client.ts";
import type { Folder, Photo } from "../api/types.ts";
import { type ExportDeps, type ExportRequest, openExport } from "../export/exportPanel.ts";
import type { FileLoader } from "../files/fileLoader.ts";
import { folderCard } from "../folders/folderCard.ts";
import { folderDetail, NO_FILTER, type PhotoFilter, photoCountUnder } from "../folders/folderDetail.ts";
import { byteText, countText, photoCountText } from "../library/format.ts";
import { daySections, folderIdsUnder, folderPath, type Library, newestFirst, withPhotos } from "../library/library.ts";
import { type LocalWrite, withWrite } from "../library/librarySource.ts";
import { type SearchIndex, search, searchIndex, words } from "../search/search.ts";
import { type Trashed, toggled, trashRequest, trashTargets, trashTexts, undoRequest, undoTexts } from "../trash/trash.ts";
import { openConfirmSheet, showUndoNotice } from "../trash/trashUi.ts";
import { button, closeButton, h, icon, iconButton, present } from "./dom.ts";
import { drawer } from "./drawer.ts";
import { homeFolderCards } from "./folderCards.ts";
import { createNav, type Layer } from "./history.ts";
import { markPicked, photoGrid } from "./photoGrid.ts";
import { emptySearch, type Place, readUrl, sameView, type View } from "./route.ts";
import { pageTheme, THEME_CHOICES, type ThemeChoice } from "./theme.ts";
import { openViewer, type Viewer } from "./viewer.ts";

/**
 * 받은 라이브러리로 그리는 화면 전체. 왼쪽은 폴더 나무, 오른쪽은 폴더 안이나 검색이고 사진은 그 위에 크게 연다.
 * 어느 화면인지는 주소와 히스토리 state에 둔다(ui/route.ts, ui/history.ts). 새로고침하거나 다시 그려도 같은 화면이다.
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
): MountedApp {
  /** 휴지통으로 보내거나 되돌리면 사진 목록만 바꿔 끼운다. 목록을 다시 받지 않아서 보던 화면이 그대로다. */
  let library = received;
  let index: SearchIndex = searchIndex(library);
  /** 고르는 중이면 고른 사진 id, 아니면 `null`. 화면을 바꾸면 푼다. */
  let picked: Set<string> | null = null;
  /** 고르는 중의 히스토리 칸. 뒤로가기를 누르면 고르기만 풀린다. */
  let pickLayer: Layer | null = null;
  /** 크게 보는 중인 사진. */
  let viewer: Viewer | null = null;
  /** 지금 화면의 그리드와 선택 막대. 고를 때마다 다시 그리지 않고 표시만 바꾼다. */
  let pickedGrid: HTMLElement | null = null;
  let pickBar: { count: HTMLElement; send: HTMLButtonElement } | null = null;
  // 다시 그렸으면 지난 라이브러리의 되돌리기 알림은 쓸 수 없다. 누르면 떠난 화면에 그린다.
  document.querySelector(".undo-notice")?.remove();
  const expanded = new Set(library.folders.map((folder) => folder.id));
  const tree = h("ul", { class: "folder-tree", attrs: { "aria-label": "폴더" } });
  const pane = h("section", { class: "pane" });
  let view: View = { kind: "home" };
  /** 아직 한 번도 그리지 않았다. */
  let fresh = true;
  /** 화면을 바꿀 때 지난 화면의 그리드가 지켜보던 칸을 놓는다. */
  let screen = new AbortController();

  // 좁은 창에서는 사이드바를 숨기고 위 막대의 단추로 서랍에 담아 연다. 폭은 app.css의 @media와 같다.
  const theme = themeField();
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
      theme.element,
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
  // 다시 그릴 때마다(휴지통 보내기, 목록 새로 읽기) 지난 서랍이 창 폭을 지켜보던 것과 지난 테마 칸을 놓는다.
  mounted.abort();
  mounted = new AbortController();
  theme.follow(mounted.signal);
  const folders = drawer({ dialog: drawerDialog, sidebar, home: shell, opener, narrow: matchMedia(NARROW), signal: mounted.signal });
  root.replaceChildren(shell, drawerDialog);
  const nav = createNav({
    history,
    events: window,
    pathname: () => location.pathname,
    // 목록을 다시 받는 중이면 이 화면이 내려가 있어 스크롤이 0이 된다. 그 값은 적지 않는다.
    scrollY: () => (shell.isConnected ? window.scrollY : null),
    fresh: placeFromUrl,
    render: show,
    signal: mounted.signal,
  });
  // 다시 그릴 때(휴지통, 목록 새로 읽기) 열어 둔 사진 보기가 지난 라이브러리로 남지 않게 닫는다.
  mounted.signal.addEventListener("abort", () => viewer?.dismiss());
  nav.start();

  /** 다른 화면으로 간다. 히스토리에 쌓이고, 열린 창은 닫히고, 고른 것은 풀린다. */
  function go(next: View) {
    folders.close();
    // 보던 화면을 다시 누르면 쌓지 않고 처음 모습으로 다시 그린다(전과 같다).
    if (sameView(next, view)) {
      unpick();
      draw();
      return;
    }
    nav.push({ view: next, photo: null });
  }

  /**
   * 히스토리의 한 곳을 그린다. 같은 화면이면 다시 그리지 않아 보던 자리와 입력이 그대로다(사진을 닫을 때).
   * 다른 화면이면 그리고 `scroll`로 돌아간다. 그리드의 칸은 크기가 정해져 있어 썸네일을 받기 전에도 자리가 맞는다.
   */
  function show(place: Place, scroll: number) {
    folders.close();
    if (fresh || !sameView(place.view, view)) {
      fresh = false;
      view = place.view;
      unpick();
      draw();
      window.scrollTo(0, scroll);
    }
    if (place.photo === null) {
      viewer?.dismiss();
      viewer = null;
    } else showPhoto(place.photo);
  }

  /** 주소만 있을 때(주소를 쳐서 들어옴, 새 탭). 사진은 그 사진의 폴더 위에 연다. */
  function placeFromUrl(): Place {
    const read = readUrl(location.pathname);
    if (read === null) return { view: { kind: "home" }, photo: null };
    if (!("photoOnly" in read)) return read;
    const photo = library.photoById.get(read.photoOnly);
    if (photo === undefined) {
      showUndoNotice(MISSING_PHOTO, null);
      return { view: { kind: "home" }, photo: null };
    }
    return { view: { kind: "folder", folderId: photo.folder_id, filter: NO_FILTER }, photo: photo.id };
  }

  /** 그 화면의 그리드에 놓이는 사진. 사진 보기가 ←, →로 넘기는 순서다. */
  function photosOf(current: View): Photo[] {
    if (current.kind === "folder") {
      const folder = library.folderById.get(current.folderId);
      return folder === undefined ? [] : folderDetail(library, folder, current.filter).photos;
    }
    if (current.kind === "search") return newestFirst(search(index, current).photoIds.flatMap((id) => library.photoById.get(id) ?? []));
    return [];
  }

  /** 없는 사진(휴지통으로 갔거나 지움)이면 이유를 알리고 밑의 목록에 남는다. */
  function showPhoto(photoId: string) {
    if (viewer?.show(photoId) === true) return;
    viewer?.dismiss();
    viewer = null;
    const photo = library.photoById.get(photoId);
    if (photo === undefined) {
      // 이 사진 칸을 목록으로 바꿔 적으면 같은 목록 칸이 둘 남아 뒤로가기 한 번이 아무 일도 안 한다.
      // 사진은 늘 그 목록에서 열었으므로 앞 칸(목록)으로 돌아간다. 앞 칸이 없으면 목록으로 바꾼다.
      nav.back({ view, photo: null });
      showUndoNotice(MISSING_PHOTO, null);
      return;
    }
    const listed = photosOf(view);
    const under = view;
    viewer = openViewer(library, loader, listed.some(({ id }) => id === photoId) ? listed : [photo], photo, {
      onMove: (next) => nav.replace({ view: under, photo: next.id }),
      onClose: () => {
        viewer = null;
        nav.back({ view: under, photo: null });
      },
    });
  }

  /** 고르기를 시작한다. 뒤로가기를 누르면 고르기만 풀린다. */
  function startPicking(redraw: () => void) {
    picked = new Set();
    const layer = nav.layer(() => {
      if (pickLayer !== layer) return true;
      pickLayer = null;
      picked = null;
      redraw();
      return true;
    });
    pickLayer = layer;
  }

  /** 고른 것을 푼다. 다시 그리는 것은 부르는 쪽이 한다. */
  function unpick() {
    picked = null;
    const layer = pickLayer;
    pickLayer = null;
    layer?.done();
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
    return emptySearch(scopeId, view);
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
      // 지운 폴더의 주소로 오거나 새로고침했을 때. 경로 줄의 "folders"로 목록에 간다.
      pane.replaceChildren(
        h(
          "nav",
          { class: "breadcrumb meta", attrs: { "aria-label": "경로" } },
          button("folders", () => go({ kind: "home" }), "link-button"),
          " /",
        ),
        h("p", { class: "empty", text: "이 폴더가 없어요. 지웠거나 다른 기기에서 아직 받지 않았을 수 있어요." }),
      );
      return;
    }
    const detail = folderDetail(library, folder, current.filter);
    // 거르기는 같은 화면의 바뀜이라 히스토리를 쌓지 않는다. 칩을 여러 번 눌러도 뒤로가기 한 번이면 앞 화면이다.
    const setFilter = (filter: PhotoFilter) => {
      view = { ...current, filter };
      // 고르기 칸을 먼저 걷어 내야 새 거르기가 화면 칸에 적힌다.
      unpick();
      nav.replace({ view, photo: null });
      draw();
    };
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
      unpick();
      drawResults();
    });
    input.addEventListener("keydown", (event) => {
      if (event.key === "Escape") cancel();
    });
    /** 취소와 Esc는 뒤로가기와 같다. 주소로 바로 들어왔으면 검색을 연 화면으로 간다. */
    const cancel = () => nav.back({ view: current.back, photo: null });

    function drawResults() {
      // 검색어와 칩은 히스토리 state에만 적는다. 주소에는 넣지 않는다.
      nav.replace({ view: current, photo: null });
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
        unpick();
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
                  unpick();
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
          button("취소", () => cancel(), "button"),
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
    const element = photoGrid(daySections(photos), loader, (photo) => nav.push({ view, photo: photo.id }), screen.signal, {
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
        if (picked === null) startPicking(redraw);
        else unpick();
        redraw();
      },
      className,
      { "aria-pressed": String(picked !== null) },
    );
  }

  /** 고르는 동안 그리드 아래에 붙는 막대. 앱의 선택 바처럼 막대 색(bar) 바탕에 장 수와 빨간 삭제다. */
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
        setPhotos({ trashed: result.trashedIds });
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
        setPhotos({ restored });
        showUndoNotice(`사진 ${photoCountText(restored.length)}을 되돌렸어요`, null);
      },
    });
  }

  /**
   * 쓴 것을 사진 목록에 넣고 보던 화면을 다시 그린다. 고른 것은 푼다. 같은 화면이라 히스토리는 쌓지 않는다.
   * 맞추는 쪽에는 목록이 아니라 바뀐 것만 알린다(`LocalWrite`). 이 화면의 목록이 맞추는 쪽보다 옛것일 수 있다.
   */
  function setPhotos(change: LocalWrite) {
    library = withPhotos(library, withWrite(library.photos, change));
    index = searchIndex(library);
    trash.wrote(change);
    unpick();
    draw();
  }

  return {
    /**
     * 뒤에서 맞춘 목록으로 바꾼다. 보던 화면, 스크롤, 고른 사진(아직 있는 것), 열어 둔 사진은 그대로다.
     * 없어진 폴더를 보고 있었으면 "이 폴더가 없어요"가 된다. 히스토리는 쌓지 않는다.
     */
    replace(next: Library) {
      if (!shell.isConnected) return;
      for (const folder of next.folders) if (!library.folderById.has(folder.id)) expanded.add(folder.id);
      library = next;
      index = searchIndex(library);
      if (picked !== null) picked = new Set([...picked].filter((id) => library.photoById.has(id)));
      const scroll = window.scrollY;
      const focused = document.activeElement;
      // 검색 화면은 입력창을 새로 만든다. 치던 중이 아니면 초점을 가져가지 않는다.
      draw();
      if (view.kind === "search" && !(focused instanceof HTMLInputElement && focused.classList.contains("search-input"))) {
        (document.activeElement as HTMLElement | null)?.blur();
      }
      window.scrollTo(0, scroll);
    },
  };
}

/** 그려 둔 화면. 뒤에서 맞춘 목록이 오면 `replace`로 바꾼다. */
export type MountedApp = { replace: (next: Library) => void };

const MISSING_PHOTO = "이 사진이 없어요. 휴지통으로 갔거나 지운 사진이에요";

/** 서랍을 쓰는 폭. app.css의 `@media (max-width: 899px)`와 같아야 한다. */
const NARROW = "(max-width: 899px)";

/** 지금 그려 둔 화면의 수명. `mountApp`을 다시 부르거나 `unmountApp`으로 끊는다. */
let mounted = new AbortController();

/**
 * 목록을 다시 받기 전에 지금 화면을 놓는다. 받다 실패해 오류 화면이 떠도 지난 화면의 히스토리가
 * 뒤로가기를 받아 떨어진 화면에 그리거나 지난 라이브러리의 사진 보기를 열지 않게 한다.
 */
export function unmountApp() {
  mounted.abort();
}

/**
 * 휴지통 보내기와 되돌리기가 쓰는 것. `reload`는 목록을 처음부터 다시 받는다.
 * `wrote`는 쓴 답으로 바뀐 사진만 알린다. 뒤에서 맞추는 쪽(library/librarySource.ts)이 자기의 최신 목록에 넣는다.
 */
export type TrashDeps = { client: Client; reload: () => void; wrote: (change: LocalWrite) => void };

/**
 * `done`이면 페이지를 다시 불러오는 중, `canceled`면 묻는 창에서 그만둠, `failed`면 서버에 닿지 못해 쿠키가 그대로다.
 * `not_cleared`면 이 브라우저에 남은 사진 정보를 지우지 못해 로그아웃하지 않았다.
 */
export type SignOutResult = "done" | "canceled" | "failed" | "not_cleared";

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
      element.textContent =
        result === "failed"
          ? "로그아웃하지 못했어요. 다시 누르기"
          : result === "not_cleared"
            ? "남은 사진 정보를 지우지 못했어요. 다시 누르기"
            : "로그아웃";
    },
    "link-button",
  );
  return element;
}

/**
 * 테마 고르기. 브라우저의 고르기 칸이라 키보드와 화면 읽기가 그대로 된다.
 * `follow`한 동안 다른 탭에서 바꾸면 따라 바뀌고, `signal`이 끝나면(다시 그리기) 더 받지 않는다.
 */
function themeField() {
  const theme = pageTheme();
  const select = h("select", { class: "theme-select" });
  for (const { value, label } of THEME_CHOICES) select.append(h("option", { text: label, attrs: { value } }));
  select.value = theme.choice();
  select.addEventListener("change", () => theme.set(select.value as ThemeChoice));
  return {
    element: h(
      "label",
      { class: "theme-field" },
      h("span", { text: "테마" }),
      select,
      h("span", { class: "theme-arrow", text: "▾", attrs: { "aria-hidden": "true" } }),
    ),
    follow(signal: AbortSignal) {
      const stop = theme.subscribe(() => {
        select.value = theme.choice();
      });
      signal.addEventListener("abort", stop);
    },
  };
}

/** 사이드바의 검색. 맥의 사이드바 검색칸처럼 보이지만 누르면 검색 화면으로 간다. */
function searchField(onClick: () => void) {
  const element = button("", onClick, "search-field");
  element.append(icon("search"), h("span", { text: "검색" }));
  return element;
}
