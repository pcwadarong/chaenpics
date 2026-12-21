import "./styles/tokens.css";
import "./styles/app.css";
import { createClient, SnapshotUnstableError } from "./api/client.ts";
import { FOLDERS } from "./api/types.ts";
import { flattenFolders } from "./folders/folderTree.ts";

const app = document.querySelector<HTMLElement>("#app");
if (app === null) throw new Error("index.html에 #app이 없어요");

const element = <K extends keyof HTMLElementTagNameMap>(tag: K, className: string, text = "") =>
  Object.assign(document.createElement(tag), { className, textContent: text });

const content = element("div", "");
app.append(element("p", "app-name", "chaenpics"), element("h1", "tab-title", "folders"), content);

// 가짜 로그인은 개발 빌드에만 넣는다. 배포 빌드에서는 이 분기가 통째로 빠지고 scripts/check-dist.ts가 확인한다.
if (import.meta.env.DEV) {
  const { devSession } = await import("./auth/devLogin.ts");
  app.append(element("p", "dev-badge", devSession.label));
  showFolders(createClient({ headers: devSession.headers }));
} else {
  content.replaceChildren(element("p", "status", "로그인을 아직 만들지 않아서 볼 수 없어요."));
}

async function showFolders(client: ReturnType<typeof createClient>) {
  content.replaceChildren(element("p", "status", "폴더를 불러오는 중이에요"));
  try {
    const [folders] = await client.readSnapshot([FOLDERS]);
    const rows = flattenFolders(folders);
    if (rows.length === 0) {
      content.replaceChildren(element("p", "status", "폴더가 없어요"));
      return;
    }
    const list = element("ul", "folder-tree");
    list.setAttribute("aria-label", "폴더");
    list.append(
      ...rows.map(({ folder, depth }) => {
        const row = element("li", "", folder.name);
        row.style.setProperty("--depth", String(depth));
        return row;
      }),
    );
    content.replaceChildren(list);
  } catch (error) {
    console.error(error);
    const message =
      error instanceof SnapshotUnstableError ? "받는 동안 사진이 계속 바뀌었어요. 잠시 뒤 다시 시도해 주세요" : "폴더를 불러오지 못했어요";
    const retry = element("button", "button", "다시 시도");
    retry.addEventListener("click", () => showFolders(client));
    content.replaceChildren(element("p", "status", message), retry);
  }
}
