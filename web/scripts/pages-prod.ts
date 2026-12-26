// prod Pages(`chaenpics-web-prod`)에 올릴 폴더 .pages-prod를 만든다. `npm run pages:prod`가 빌드 뒤에 돌린다.
// `wrangler pages deploy`는 다른 설정 파일(--config)을 받지 않고 실행한 폴더의 wrangler.jsonc와 functions/만 읽는다.
// 그래서 web/의 기본 파일은 staging으로 두고, prod는 이 폴더에 설정, 빌드, Functions를 모아 그 안에서 올린다(web/README "prod에 올리기").
// 원격에는 닿지 않는다.
import { cpSync, existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkAllPagesConfigs, checkPagesConfig, PAGES_CONFIG_FILES, parseJsonc } from "./pagesConfig.ts";

const WEB = fileURLToPath(new URL("..", import.meta.url));
const OUT = join(WEB, ".pages-prod");

const problems = checkAllPagesConfigs();
if (problems.length > 0) {
  console.error(`Pages 설정이 환경과 맞지 않아요. 올리지 마세요.\n${problems.join("\n")}`);
  process.exit(1);
}
if (!existsSync(join(WEB, "dist/index.html"))) {
  console.error("dist가 없어요. npm run pages:prod로 빌드부터 하세요");
  process.exit(1);
}

// 지난번 폴더를 지워 새 빌드만 남긴다.
rmSync(OUT, { recursive: true, force: true });
cpSync(join(WEB, "dist"), join(OUT, "dist"), { recursive: true });
cpSync(join(WEB, "functions"), join(OUT, "functions"), { recursive: true });
// functions/api/[[path]].ts가 ../../src/edge/를 불러서 같은 깊이에 src를 둔다. 테스트는 Functions에 들어가지 않아 뺀다.
cpSync(join(WEB, "src"), join(OUT, "src"), { recursive: true, filter: (path) => !path.endsWith(".test.ts") });
const config = readFileSync(PAGES_CONFIG_FILES.prod, "utf8");
writeFileSync(join(OUT, "wrangler.jsonc"), config);
// wrangler는 가장 가까운 package.json의 폴더를 Pages 프로젝트로 보고 그 아래 .wrangler/tmp에 Functions를 묶는다.
// 이 파일이 없으면 web/이 프로젝트가 되어, 2026-12-26 `wrangler pages dev`(4.176.0)가 이름은 prod인데
// 바인딩은 web/wrangler.jsonc의 staging Worker로 띄웠다. 이 폴더를 따로 선 프로젝트로 만든다.
writeFileSync(join(OUT, "package.json"), `${JSON.stringify({ name: "chaenpics-web-prod-deploy", private: true }, null, 2)}\n`);

// wrangler가 실제로 읽을 파일을 다시 읽어 확인한다.
const written = checkPagesConfig(parseJsonc(readFileSync(join(OUT, "wrangler.jsonc"), "utf8")), "prod");
if (written.length > 0) {
  console.error(`만든 폴더의 설정이 prod가 아니에요.\n${written.join("\n")}`);
  process.exit(1);
}
console.log(`.pages-prod를 만들었어요. chaenpics-web-prod → chaenpics-api-prod
올리려면: cd .pages-prod && ../../api/node_modules/.bin/wrangler pages deploy --branch main`);
