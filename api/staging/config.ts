import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { experimental_readRawConfig } from "wrangler";
import { checkCorsRules, deriveCorsRules } from "./cors.ts";
import { checkDistinctD1, clearPreviousOutputs, type DeployEnv, ENVS, fillConfig } from "./fill.ts";

/**
 * staging, prod 배포에 쓸 wrangler 설정을 만든다. 원격에는 아무것도 하지 않는다. `--env`를 빼면 staging이다.
 *
 *   node staging/config.ts [--env prod]          환경 변수의 실제 값으로 wrangler.<env>.local.jsonc를 만든다(커밋하지 않음).
 *                                                prod면 버킷에 걸 R2 CORS 규칙 r2-cors.prod.local.json도 만든다(커밋하지 않음)
 *   node staging/config.ts [--env prod] --check  가짜 값으로 채운 설정을 `wrangler deploy --dry-run`으로 검사하고 지운다.
 *                                                R2 CORS 규칙이 WEB_ORIGIN 하나와 내려받기, 올리기만 허용하는지도 본다
 *
 * 받는 환경 변수(prod면 STAGING 자리에 PROD):
 *   CHAENPICS_STAGING_D1_ID   `wrangler d1 create`가 준 database_id
 *   CHAENPICS_STAGING_BUCKET  그 환경의 R2 버킷 이름
 */

const API = join(import.meta.dirname, "..");

/** staging 버킷의 CORS 규칙. prod 규칙은 이 파일에서 출처만 바꿔 만든다. 소유자가 `wrangler`로 직접 건다(docs/STAGING.md 9-1). */
const STAGING_CORS = join(API, "staging/r2-cors.json");
const PROD_CORS_OUT = join(API, "r2-cors.prod.local.json");

const { check, env: envArg } = parseArgs({
  options: { check: { type: "boolean", default: false }, env: { type: "string", default: "staging" } },
}).values;
const env = ENVS.find((name) => name === envArg);
// main 같은 상대 경로가 설정 파일 위치를 기준으로 풀려서 wrangler.jsonc와 같은 폴더에 둔다. .gitignore에 있다.
const OUT = join(API, `wrangler.${env}.local.jsonc`);
const CHECK_OUT = join(API, `wrangler.${env}-check.local.jsonc`);
const ENV_PREFIX = `CHAENPICS_${String(env).toUpperCase()}_`;
const source = readFileSync(join(API, "wrangler.jsonc"), "utf8");

/** 그 환경의 CORS 규칙을 읽거나 만들어 검사한다. 어긋나면 던진다. */
function corsRules(env: DeployEnv): unknown {
  const vars = experimental_readRawConfig({ config: join(API, "wrangler.jsonc") }).rawConfig.env;
  const stagingOrigin = String(vars?.staging?.vars?.WEB_ORIGIN);
  const staging = JSON.parse(readFileSync(STAGING_CORS, "utf8"));
  const { json, problems } =
    env === "staging"
      ? { json: staging, problems: checkCorsRules(staging, stagingOrigin) }
      : deriveCorsRules(staging, String(vars?.prod?.vars?.WEB_ORIGIN), stagingOrigin);
  if (problems.length > 0) throw new Error(`${env} R2 CORS 규칙이 어긋나요:\n- ${problems.join("\n- ")}`);
  return json;
}

try {
  if (!env) throw new Error(`--env는 ${ENVS.join(", ")} 중 하나여야 해요.`);
  if (check) {
    // 이 값들은 어디에도 없는 가짜다. 설정의 모양과 번들만 확인한다.
    writeFileSync(CHECK_OUT, fillConfig(source, env, { d1Id: "00000000-0000-4000-8000-000000000000", bucket: `chaenpics-${env}-check` }));
    const outdir = mkdtempSync(join(tmpdir(), `chaenpics-${env}-check-`));
    try {
      execFileSync(join(API, "node_modules/.bin/wrangler"), ["deploy", "--dry-run", "--env", env, "--config", CHECK_OUT, "--outdir", outdir], {
        cwd: API,
        stdio: "inherit",
        // wrangler는 기본값으로 사용 통계를 Cloudflare에 보낸다. 이 검사는 원격에 아무것도 보내지 않아야 한다.
        env: { ...process.env, WRANGLER_SEND_METRICS: "false" },
      });
    } finally {
      rmSync(outdir, { recursive: true, force: true });
    }
    const rules = corsRules(env);
    if (env === "prod") console.log(JSON.stringify(rules, null, 2));
    console.log(`${env} 설정과 R2 CORS 규칙을 원격에 올리지 않고 검사했어요.`);
  } else {
    clearPreviousOutputs(API, env);
    const d1Id = process.env[`${ENV_PREFIX}D1_ID`] ?? "";
    const bucket = process.env[`${ENV_PREFIX}BUCKET`] ?? "";
    const missing = [!d1Id && `${ENV_PREFIX}D1_ID`, !bucket && `${ENV_PREFIX}BUCKET`].filter(Boolean);
    if (missing.length > 0) throw new Error(`환경 변수를 채워 주세요: ${missing.join(" ")}`);
    checkDistinctD1(env, process.env);
    // 설정과 CORS 규칙이 둘 다 검사를 통과한 뒤에 쓴다. prod는 지난번 파일을 위에서 지웠으니 실패하면 아무 파일도 남지 않는다.
    // staging은 지우지 않아서, 실패하면 지난번 wrangler.staging.local.jsonc가 그대로 남는다.
    const config = fillConfig(source, env, { d1Id, bucket });
    const rules = corsRules(env);
    writeFileSync(OUT, config);
    console.log(`${OUT}을 만들었어요. 커밋하지 않아요.`);
    if (env === "prod") {
      const text = `${JSON.stringify(rules, null, 2)}\n`;
      writeFileSync(PROD_CORS_OUT, text);
      console.log(`${PROD_CORS_OUT}을 만들었어요. 커밋하지 않아요. staging/r2-cors.json에서 출처만 prod WEB_ORIGIN으로 바꿨어요.`);
      console.log(text);
    }
    console.log(`wrangler 명령에는 --config wrangler.${env}.local.jsonc --env ${env}을 함께 붙여요.`);
  }
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
} finally {
  if (check && env) rmSync(CHECK_OUT, { force: true });
}
