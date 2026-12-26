// 한 환경의 Pages에 올린다. `npm run deploy:staging`, `npm run deploy:prod`가 빌드(와 .pages-prod 만들기) 뒤에 부른다.
// `wrangler pages deploy`를 손으로 치면 `--branch main`을 빠뜨리거나 `--project-name`으로 이름만 바꿀 수 있다.
// 이름만 바꾸면 바인딩은 그 폴더의 설정을 따라 prod 화면이 staging Worker에 붙는다. 그래서 인자를 받지 않고,
// 올리기 직전에 wrangler가 읽을 그 폴더의 wrangler.jsonc가 이 환경인지 다시 본다(web/README "prod에 올리기").
//   node scripts/pages-deploy.ts <staging|prod> [--dry-run]   --dry-run은 검사만 하고 부를 명령을 보여 준다
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { checkAllPagesConfigs, checkPagesConfig, type PagesEnv, parseJsonc } from "./pagesConfig.ts";

const WEB = fileURLToPath(new URL("..", import.meta.url));
const WRANGLER = join(WEB, "../api/node_modules/.bin/wrangler");
/** wrangler가 설정과 functions/를 찾는 폴더. 명령은 이 폴더에서 돈다. */
const DEPLOY_DIRS: Record<PagesEnv, string> = { staging: WEB, prod: join(WEB, ".pages-prod") };

function fail(message: string): never {
  console.error(`${message}\n올리지 않았어요.`);
  process.exit(1);
}

const [env, ...rest] = process.argv.slice(2);
if (env !== "staging" && env !== "prod") fail("환경은 staging이나 prod예요.");
const dryRun = rest.length === 1 && rest[0] === "--dry-run";
if (rest.length > 0 && !dryRun)
  fail(`다른 인자(${rest.join(" ")})는 받지 않아요. 프로젝트 이름과 브랜치는 설정 파일과 이 스크립트가 정해요.`);

const dir = DEPLOY_DIRS[env];
const configPath = join(dir, "wrangler.jsonc");
if (!existsSync(configPath)) fail(`${configPath}가 없어요. prod는 npm run deploy:prod로 폴더부터 만들어요.`);

const problems = [...checkAllPagesConfigs(), ...checkPagesConfig(parseJsonc(readFileSync(configPath, "utf8")), env)];
if (problems.length > 0) fail(`Pages 설정이 환경과 맞지 않아요.\n${problems.join("\n")}`);
if (!existsSync(join(dir, "dist/index.html"))) fail(`${join(dir, "dist")}가 없어요. 빌드부터 해요.`);
// 없으면 wrangler가 web/을 프로젝트로 보고 web/wrangler.jsonc(staging)의 바인딩을 섞는다(pages-prod.ts).
if (env === "prod" && !existsSync(join(dir, "package.json")))
  fail(".pages-prod/package.json이 없어요. npm run deploy:prod로 다시 만들어요.");

const args = ["pages", "deploy", "--branch", "main"];
console.log(`chaenpics-web-${env} → chaenpics-api-${env}\n${dir}에서: wrangler ${args.join(" ")}`);
if (dryRun) process.exit(0);
if (!existsSync(WRANGLER)) fail("wrangler가 없어요. api/에서 npm ci를 먼저 해요.");

const result = spawnSync(WRANGLER, args, { cwd: dir, stdio: "inherit" });
process.exit(result.status ?? 1);
