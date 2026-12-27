import "./styles/tokens.css";
import "./styles/app.css";
import { ApiError, type Client, createClient, SnapshotUnstableError } from "./api/client.ts";
import { FOLDERS, HIDDEN_PEOPLE, LINKS, MEMOS, PHOTO_TAGS, PHOTOS, TAGS } from "./api/types.ts";
import { rememberExpired, signOut, takeExpired, watchUnauthorized } from "./auth/login.ts";
import { mountLoginScreen } from "./auth/loginScreen.ts";
import { createEditRenderer } from "./edit/renderer.ts";
import type { ExportDeps } from "./export/exportPanel.ts";
import { createFileLoader, type FileLoader } from "./files/fileLoader.ts";
import { buildLibrary, type LibraryLists } from "./library/library.ts";
import { mountApp, type SignOutResult, unmountApp } from "./ui/app.ts";
import { confirmSignOut } from "./ui/confirmSignOut.ts";
import { button, h } from "./ui/dom.ts";
import { isBusy, reloadOnPurpose } from "./ui/leaving.ts";
import { isIosDevice } from "./upload/device.ts";
import { mountUploader } from "./upload/uploadPanel.ts";

const app = document.querySelector<HTMLElement>("#app");
/** 편집한 모습을 그리는 곳은 하나다. WebGL2 문맥 하나를 돌려 쓴다(docs/PHOTO_EDIT.md 4-2). */
const { draw: drawEdit } = createEditRenderer();
if (app === null) throw new Error("index.html에 #app이 없어요");

// 가짜 로그인은 개발 빌드에만 넣는다. 배포 빌드에서는 이 분기가 통째로 빠지고 scripts/check-dist.ts가 확인한다.
if (import.meta.env.DEV) {
  const { devSession } = await import("./auth/devLogin.ts");
  document.body.append(h("p", { class: "dev-badge", text: devSession.label }));
  const client = createClient({ headers: devSession.headers });
  const files = createFileLoader({ headers: devSession.headers, drawEdit });
  const exportDeps: ExportDeps = { readLists: () => readLists(client), headers: devSession.headers };
  load(client, files, exportDeps);
  mountUploaderUnlessIos(client, () => load(client, files, exportDeps));
} else {
  startSignedInOrLogin(app);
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
  const reload = () => {
    leaving = true;
    reloadOnPurpose();
  };
  /**
   * 로그인한 뒤 어느 요청이든 401이면 "로그인이 풀렸어요"와 함께 로그인 화면으로 간다.
   * 올리거나 내보내는 중이어도 묻지 않는다. 세션이 없어 남은 요청은 모두 401로 실패하고, 머물러도 할 수 있는 것이 없다.
   * 올리지 못한 사진은 맥에 그대로 있고, 다시 올리면 이미 올라간 것은 "이미 있어요"로 건너뛴다.
   */
  const expire = () => {
    if (!signedIn || leaving) return;
    rememberExpired(sessionStorage);
    reload();
  };
  const send = watchUnauthorized(plainFetch, expire);
  const client = createClient({ fetch: send });
  const files = createFileLoader({ fetch: send, drawEdit });
  const exportDeps: ExportDeps = { readLists: () => readLists(client), headers: () => ({}), fetch: send };

  const session: Session = {
    onLoaded: () => {
      if (signedIn) return;
      signedIn = true;
      mountUploaderUnlessIos(client, () => load(client, files, exportDeps, session));
    },
    onUnauthorized: () => {
      if (signedIn) return expire();
      if (leaving) return;
      mountLoginScreen(root, { notice: takeExpired(sessionStorage) ? "expired" : null, onSignedIn: reload, fetch: plainFetch });
    },
    onSignOut: async () => {
      // 올리거나 내보내는 중이면 쿠키를 지우기 전에 묻는다. 그만두면 세션도 화면도 그대로다.
      if (isBusy() && !(await confirmSignOut())) return "canceled";
      // 401은 이미 풀린 세션이라 watchUnauthorized를 거치지 않는다. "풀렸어요" 없이 로그인 화면으로 간다.
      if (!(await signOut(plainFetch))) return "failed";
      reload();
      return "done";
    },
  };
  load(client, files, exportDeps, session);
}

/** 배포한 웹에서만 있다. 로컬의 가짜 로그인에는 없다. */
type Session = { onLoaded: () => void; onUnauthorized: () => void; onSignOut: () => Promise<SignOutResult> };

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

/** 목록을 모두 받은 뒤에 그린다. */
async function load(client: Client, files: FileLoader, exportDeps: ExportDeps, session?: Session) {
  if (app === null) return;
  unmountApp();
  app.replaceChildren(
    h("div", { class: "page-state" }, h("p", { class: "status", text: "사진 정보를 불러오는 중이에요", attrs: { role: "status" } })),
  );
  try {
    const lists = await readLists(client);
    // 그리기 전에 로그인한 것으로 둔다. 썸네일을 받다 401이 오면 로그인 화면으로 가야 한다.
    session?.onLoaded();
    const trash = { client, reload: () => load(client, files, exportDeps, session) };
    mountApp(app, buildLibrary(lists), files, exportDeps, trash, session?.onSignOut);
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
        button("다시 시도", () => load(client, files, exportDeps, session)),
      ),
    );
  }
}
