import "./styles/tokens.css";
import "./styles/app.css";
import { type Client, createClient, SnapshotUnstableError } from "./api/client.ts";
import { FOLDERS, HIDDEN_PEOPLE, LINKS, MEMOS, PHOTO_TAGS, PHOTOS, TAGS } from "./api/types.ts";
import type { ExportDeps } from "./export/exportPanel.ts";
import { createFileLoader, type FileLoader } from "./files/fileLoader.ts";
import { buildLibrary, type LibraryLists } from "./library/library.ts";
import { mountApp } from "./ui/app.ts";
import { button, h } from "./ui/dom.ts";
import { mountUploader } from "./upload/uploadPanel.ts";

const app = document.querySelector<HTMLElement>("#app");
if (app === null) throw new Error("index.html에 #app이 없어요");

// 가짜 로그인은 개발 빌드에만 넣는다. 배포 빌드에서는 이 분기가 통째로 빠지고 scripts/check-dist.ts가 확인한다.
if (import.meta.env.DEV) {
  const { devSession } = await import("./auth/devLogin.ts");
  document.body.append(h("p", { class: "dev-badge", text: devSession.label }));
  const client = createClient({ headers: devSession.headers });
  const files = createFileLoader({ headers: devSession.headers });
  const exportDeps: ExportDeps = { readLists: () => readLists(client), headers: devSession.headers };
  load(client, files, exportDeps);
  mountUploader(document.body, client, () => load(client, files, exportDeps));
} else {
  app.replaceChildren(h("p", { class: "status", text: "로그인을 아직 만들지 않아서 볼 수 없어요." }));
}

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
async function load(client: Client, files: FileLoader, exportDeps: ExportDeps) {
  if (app === null) return;
  app.replaceChildren(h("p", { class: "status", text: "사진 정보를 불러오는 중이에요" }));
  try {
    mountApp(app, buildLibrary(await readLists(client)), files, exportDeps);
  } catch (error) {
    // 오류에는 서버 주소만 있고 서명된 주소나 토큰은 없다(api/client.ts는 /api 주소만 부른다).
    console.error(error);
    const message =
      error instanceof SnapshotUnstableError
        ? "받는 동안 사진이 계속 바뀌었어요. 잠시 뒤 다시 시도해 주세요"
        : "사진 정보를 불러오지 못했어요";
    app.replaceChildren(
      h("p", { class: "status", text: message }),
      button("다시 시도", () => load(client, files, exportDeps)),
    );
  }
}
