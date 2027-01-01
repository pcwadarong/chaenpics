import "./styles/tokens.css";
import "./styles/app.css";
import { ApiError, type Client, createClient, SnapshotUnstableError } from "./api/client.ts";
import { FOLDERS, HIDDEN_PEOPLE, LINKS, MEMOS, PHOTO_TAGS, PHOTOS, TAGS } from "./api/types.ts";
import { rememberExpired, signOut, takeExpired, watchUnauthorized } from "./auth/login.ts";
import { mountLoginScreen } from "./auth/loginScreen.ts";
import { createEditRenderer } from "./edit/renderer.ts";
import type { ExportDeps } from "./export/exportPanel.ts";
import { createFileLoader, type FileLoader } from "./files/fileLoader.ts";
import { clearThumbs, openThumbKeep } from "./files/thumbKeep.ts";
import { forgetBrowserData, openBrowserStore } from "./library/browserStore.ts";
import { buildLibrary, type LibraryLists } from "./library/library.ts";
import { createLibrarySource, type LibrarySource } from "./library/librarySource.ts";
import { type MountedApp, mountApp, type SignOutResult, unmountApp } from "./ui/app.ts";
import { confirmSignOut } from "./ui/confirmSignOut.ts";
import { button, h } from "./ui/dom.ts";
import { isBusy, reloadOnPurpose } from "./ui/leaving.ts";
import { pageTheme } from "./ui/theme.ts";
import { isIosDevice } from "./upload/device.ts";
import { mountUploader } from "./upload/uploadPanel.ts";

const app = document.querySelector<HTMLElement>("#app");
/** 편집한 모습을 그리는 곳은 하나다. WebGL2 문맥 하나를 돌려 쓴다(docs/PHOTO_EDIT.md 4-2). */
const { draw: drawEdit } = createEditRenderer();
if (app === null) throw new Error("index.html에 #app이 없어요");
// 첫 그리기 전의 테마는 theme-boot.js가 걸었다. 여기서는 다른 탭에서 바꾸는 것을 받기 시작한다.
pageTheme();

/**
 * 이 브라우저에 남긴 사진 정보가 어느 서버의 것인지. 배포한 웹은 출처(Pages 프로젝트)마다 서버가 하나라 출처로 가리고,
 * 개발 서버는 같은 출처에서 넘겨 주는 로컬 api를 바꿀 수 있어 그 주소까지 본다. 다르면 남긴 것을 지운다.
 */
const SERVER = `${location.origin}|${import.meta.env.DEV ? __LOCAL_API__ : "pages"}`;

/** 탭이 보이는 동안 뒤에서 바뀐 것을 받는 간격. 앱의 5-1 원칙 4와 같다. */
const REFRESH_EVERY_MS = 5 * 60 * 1000;

// 저장소를 쓸 수 없으면(사생활 보호 창, 용량 부족) 둘 다 `null`이고 지금처럼 남기지 않고 돈다.
const store = await openBrowserStore();
const keep = await openThumbKeep(store);
/** 로그아웃, 세션이 풀린 401, 로그인 화면에서 남긴 것을 모두 지운다. 실패하면 던진다. */
const forget = () => forgetBrowserData(store, () => clearThumbs());
/** 다른 탭에 로그아웃을 알린다. 받은 탭은 다시 불러와 로그인 화면으로 간다(BroadcastChannel이 없는 브라우저는 다음 요청의 401로 간다). */
const signOutChannel = typeof BroadcastChannel === "undefined" ? null : new BroadcastChannel("chaenpics-session");

// 가짜 로그인은 개발 빌드에만 넣는다. 배포 빌드에서는 이 분기가 통째로 빠지고 scripts/check-dist.ts가 확인한다.
if (import.meta.env.DEV) {
  const { devSession } = await import("./auth/devLogin.ts");
  document.body.append(h("p", { class: "dev-badge", text: devSession.label }));
  const client = createClient({ headers: devSession.headers });
  const files = createFileLoader({ headers: devSession.headers, drawEdit, keep });
  const exportDeps: ExportDeps = { readLists: () => readLists(client), headers: devSession.headers };
  const screen = wire(client);
  load(screen, files, exportDeps);
  mountUploaderUnlessIos(client, () => void screen.source.refresh());
} else {
  startSignedInOrLogin(app);
}

/** 화면에 그린 앱과 그 목록을 맞추는 곳. 맞춘 목록이 바뀌면 보던 자리를 지키며 다시 그린다. */
type Screen = { client: Client; source: LibrarySource; mounted: MountedApp | null };

function wire(client: Client): Screen {
  const screen: Screen = {
    client,
    mounted: null,
    source: createLibrarySource({
      client,
      store,
      readLists: () => readLists(client),
      server: SERVER,
      discard: async () => {
        await store?.clear({ keepWriting: true });
        await keep?.empty();
      },
      onChange: (lists) => screen.mounted?.replace(buildLibrary(lists)),
    }),
  };
  return screen;
}

/** 아이폰과 아이패드에서는 올리기를 달지 않는다(upload/device.ts). 파일을 창에 놓아도 브라우저가 그 파일을 열지 않게만 막는다. */
function mountUploaderUnlessIos(client: Client, onReload: () => void) {
  if (!isIosDevice(navigator)) return mountUploader(document.body, client, onReload);
  for (const type of ["dragover", "drop"] as const) {
    window.addEventListener(type, (event) => {
      if (event.dataTransfer?.types.includes("Files") === true) event.preventDefault();
    });
  }
}

/**
 * 배포한 웹. 세션은 JS가 읽을 수 없는 쿠키라 로그인했는지는 서버에 물어서만 안다.
 * 목록을 받다가 401이면 로그인 화면을 띄운다. 로그인, 로그아웃, 쓰는 중에 풀린 세션은 페이지를 다시 불러 처음부터 한다.
 * 올리기와 내보내기, 받아 둔 썸네일이 이전 세션의 것으로 남지 않고, 로그인 화면에서 받은 Apple 스크립트도 남지 않는다.
 * 다시 불러올 때는 브라우저의 "떠날까요?" 창을 띄우지 않는다(ui/leaving.ts). 묻는 것은 앱 안에서 먼저 한다.
 */
function startSignedInOrLogin(root: HTMLElement) {
  const plainFetch = globalThis.fetch.bind(globalThis);
  let signedIn = false;
  let leaving = false;
  /** 첫 화면을 그리기 전에 다른 탭이 로그아웃했다. 그리는 대신 다시 불러온다. */
  let signedOutElsewhere = false;
  const reload = () => {
    leaving = true;
    reloadOnPurpose();
  };
  /**
   * 로그인한 뒤 어느 요청이든 401이면 "로그인이 풀렸어요"와 함께 로그인 화면으로 간다.
   * 올리거나 내보내는 중이어도 묻지 않는다. 세션이 없어 남은 요청은 모두 401로 실패하고, 머물러도 할 수 있는 것이 없다.
   * 올리지 못한 사진은 맥에 그대로 있고, 다시 올리면 이미 올라간 것은 "이미 있어요"로 건너뛴다.
   * 남긴 사진 정보는 떠나기 전에 지운다. 지우지 못해도 다시 불러온 로그인 화면이 한 번 더 지우고, 그것도 실패하면 알린다.
   */
  const expire = () => {
    if (!signedIn || leaving) return;
    leaving = true;
    rememberExpired(sessionStorage);
    void forget()
      .catch((error: unknown) => console.error("남긴 사진 정보를 지우지 못했어요", error))
      .finally(reloadOnPurpose);
  };
  const send = watchUnauthorized(plainFetch, expire);
  const client = createClient({ fetch: send });
  const files = createFileLoader({ fetch: send, drawEdit, keep });
  const exportDeps: ExportDeps = { readLists: () => readLists(client), headers: () => ({}), fetch: send };
  const screen = wire(client);
  // 다른 탭이 로그아웃했다. 쿠키는 이미 없으니 다시 불러와 로그인 화면으로 간다.
  signOutChannel?.addEventListener("message", (event) => {
    if (event.data !== "signed-out" || leaving) return;
    if (signedIn) reload();
    else signedOutElsewhere = true;
  });

  const session: Session = {
    onLoaded: () => {
      if (leaving) return false;
      if (signedOutElsewhere) {
        reload();
        return false;
      }
      if (signedIn) return true;
      signedIn = true;
      mountUploaderUnlessIos(client, () => void screen.source.refresh());
      return true;
    },
    onUnauthorized: () => {
      if (signedIn) return expire();
      if (leaving) return;
      // 로그인하지 않은 브라우저다. 지난 세션이 남긴 것이 있으면 로그인 화면을 띄우기 전에 지운다.
      const expired = takeExpired(sessionStorage);
      forget().then(
        () => mountLoginScreen(root, { notice: expired ? "expired" : null, onSignedIn: reload, fetch: plainFetch }),
        (error: unknown) => {
          console.error("남긴 사진 정보를 지우지 못했어요", error);
          mountLoginScreen(root, { notice: "leftover", onSignedIn: reload, fetch: plainFetch });
        },
      );
    },
    onSignOut: async () => {
      // 올리거나 내보내는 중이면 쿠키를 지우기 전에 묻는다. 그만두면 세션도 화면도 그대로다.
      if (isBusy() && !(await confirmSignOut())) return "canceled";
      // 남긴 것을 먼저 지운다. 지우지 못하면 로그아웃하지 않고 알린다. 로그아웃만 되고 정보가 남는 일을 만들지 않는다.
      try {
        await forget();
      } catch (error) {
        console.error("남긴 사진 정보를 지우지 못했어요", error);
        return "not_cleared";
      }
      // 401은 이미 풀린 세션이라 watchUnauthorized를 거치지 않는다. "풀렸어요" 없이 로그인 화면으로 간다.
      if (!(await signOut(plainFetch))) return "failed";
      // 지운 뒤 쿠키를 지우기 전에 다른 탭이 새로 열리면 그 탭은 아직 로그인이라 다시 채울 수 있다. 쿠키가 없어진 지금 한 번 더 지운다.
      // 이번에는 실패해도 로그아웃은 끝났다. 다음에 로그인 화면을 띄울 때 다시 지운다.
      await forget().catch((error: unknown) => console.error("로그아웃 뒤 한 번 더 지우지 못했어요", error));
      signOutChannel?.postMessage("signed-out");
      reload();
      return "done";
    },
  };
  load(screen, files, exportDeps, session);
}

/** 배포한 웹에서만 있다. 로컬의 가짜 로그인에는 없다. */
type Session = { onLoaded: () => boolean; onUnauthorized: () => void; onSignOut: () => Promise<SignOutResult> };

/**
 * 목록을 같은 시점으로 모두 받는다. 하나라도 받지 못하면 던진다.
 * 일부만 받은 채로 찾으면 빠진 사진을 없는 사진으로 보여주게 된다.
 * 순서는 api/README.md "앱이 지킬 것"대로 가리키는 목록 먼저, `/folders`를 마지막에 둔다.
 * 내보내기도 시작할 때 이것으로 다시 받는다.
 */
async function readLists(client: Client): Promise<LibraryLists> {
  const [photoTags, memos, links, hidden, tags, photos, folders] = await client.readSnapshot([
    PHOTO_TAGS,
    MEMOS,
    LINKS,
    HIDDEN_PEOPLE,
    TAGS,
    PHOTOS,
    FOLDERS,
  ]);
  return { folders, photos, tags, photoTags, memos, links, hidden };
}

/**
 * 목록을 받아 그린다. 받아 둔 목록이 있으면 서버가 `/sync`에 답한 뒤 바뀐 것을 넣어 그리고, 없으면 전체를 받는다(library/librarySource.ts).
 * `full`이면 받아 둔 것을 쓰지 않고 전체를 받는다(휴지통 보내기가 "목록을 새로 읽어 주세요"라고 할 때).
 */
async function load(screen: Screen, files: FileLoader, exportDeps: ExportDeps, session?: Session, full = false) {
  if (app === null) return;
  unmountApp();
  screen.mounted = null;
  app.replaceChildren(
    h("div", { class: "page-state" }, h("p", { class: "status", text: "사진 정보를 불러오는 중이에요", attrs: { role: "status" } })),
  );
  try {
    const lists = await (full ? screen.source.reloadAll() : screen.source.start());
    // 그리기 전에 로그인한 것으로 둔다. 썸네일을 받다 401이 오면 로그인 화면으로 가야 한다.
    // 그사이 다른 탭이 로그아웃했거나 떠나는 중이면 그리지 않는다.
    if (session?.onLoaded() === false) return;
    const trash = {
      client: screen.client,
      reload: () => load(screen, files, exportDeps, session, true),
      wrote: screen.source.wrote,
    };
    screen.mounted = mountApp(app, buildLibrary(lists), files, exportDeps, trash, session?.onSignOut);
    performance.mark("chaenpics:first-screen");
    watchVisibility(screen.source);
  } catch (error) {
    if (session && error instanceof ApiError && error.status === 401) {
      session.onUnauthorized();
      return;
    }
    // 오류에는 서버 주소만 있고 서명된 주소나 토큰은 없다(api/client.ts는 /api 주소만 부른다).
    console.error(error);
    const message =
      error instanceof SnapshotUnstableError
        ? "받는 동안 사진이 계속 바뀌었어요. 잠시 뒤 다시 시도해 주세요"
        : "사진 정보를 불러오지 못했어요";
    app.replaceChildren(
      h(
        "div",
        { class: "page-state" },
        h("p", { class: "status", text: message, attrs: { role: "alert" } }),
        button("다시 시도", () => load(screen, files, exportDeps, session, full)),
      ),
    );
  }
}

let watching = false;

/** 탭이 다시 보일 때와, 보이는 동안 5분마다 바뀐 것을 받는다. 숨은 탭은 받지 않는다. 한 번만 단다. */
function watchVisibility(source: LibrarySource) {
  if (watching) return;
  watching = true;
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") void source.refresh();
  });
  setInterval(() => {
    if (document.visibilityState === "visible") void source.refresh();
  }, REFRESH_EVERY_MS);
}
