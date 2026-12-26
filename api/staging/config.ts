import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { experimental_readRawConfig } from "wrangler";
import { checkCorsRules } from "./cors.ts";
import { fillStagingConfig } from "./fill.ts";

/**
 * staging 배포에 쓸 wrangler 설정을 만든다. 원격에는 아무것도 하지 않는다.
 *
 *   node staging/config.ts          환경 변수의 실제 값으로 wrangler.staging.local.jsonc를 만든다(커밋하지 않음)
 *   node staging/config.ts --check  가짜 값으로 채운 설정을 `wrangler deploy --dry-run`으로 검사하고 지운다.
 *                                   R2 CORS 규칙 파일(`r2-cors.json`)이 WEB_ORIGIN 하나와 내려받기, 올리기만 허용하는지도 본다
 *
 * 받는 환경 변수:
 *   CHAENPICS_STAGING_D1_ID   `wrangler d1 create`가 준 database_id
 *   CHAENPICS_STAGING_BUCKET  staging R2 버킷 이름
 */

const API = join(import.meta.dirname, "..");
// main 같은 상대 경로가 설정 파일 위치를 기준으로 풀려서 wrangler.jsonc와 같은 폴더에 둔다. .gitignore에 있다.
const OUT = join(API, "wrangler.staging.local.jsonc");
const CHECK_OUT = join(API, "wrangler.staging-check.local.jsonc");

const { check } = parseArgs({ options: { check: { type: "boolean", default: false } } }).values;
const source = readFileSync(join(API, "wrangler.jsonc"), "utf8");

try {
  if (check) {
    // 이 값들은 어디에도 없는 가짜다. 설정의 모양과 번들만 확인한다.
    writeFileSync(CHECK_OUT, fillStagingConfig(source, { d1Id: "00000000-0000-4000-8000-000000000000", bucket: "chaenpics-staging-check" }));
    const outdir = mkdtempSync(join(tmpdir(), "chaenpics-staging-check-"));
    try {
      execFileSync(join(API, "node_modules/.bin/wrangler"), ["deploy", "--dry-run", "--env", "staging", "--config", CHECK_OUT, "--outdir", outdir], {
        cwd: API,
        stdio: "inherit",
        // wrangler는 기본값으로 사용 통계를 Cloudflare에 보낸다. 이 검사는 원격에 아무것도 보내지 않아야 한다.
        env: { ...process.env, WRANGLER_SEND_METRICS: "false" },
      });
    } finally {
      rmSync(outdir, { recursive: true, force: true });
    }
    const webOrigin = String(experimental_readRawConfig({ config: join(API, "wrangler.jsonc") }).rawConfig.env?.staging?.vars?.WEB_ORIGIN);
    const problems = checkCorsRules(JSON.parse(readFileSync(join(API, "staging/r2-cors.json"), "utf8")), webOrigin);
    if (problems.length > 0) throw new Error(`staging/r2-cors.json이 어긋나요:\n- ${problems.join("\n- ")}`);
    console.log("staging 설정과 R2 CORS 규칙을 원격에 올리지 않고 검사했어요.");
  } else {
    const d1Id = process.env.CHAENPICS_STAGING_D1_ID ?? "";
    const bucket = process.env.CHAENPICS_STAGING_BUCKET ?? "";
    const missing = [!d1Id && "CHAENPICS_STAGING_D1_ID", !bucket && "CHAENPICS_STAGING_BUCKET"].filter(Boolean);
    if (missing.length > 0) throw new Error(`환경 변수를 채워 주세요: ${missing.join(" ")}`);
    writeFileSync(OUT, fillStagingConfig(source, { d1Id, bucket }));
    console.log(`${OUT}을 만들었어요. 커밋하지 않아요.`);
    console.log("wrangler 명령에는 --config wrangler.staging.local.jsonc --env staging을 함께 붙여요(docs/STAGING.md).");
  }
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
} finally {
  if (check) rmSync(CHECK_OUT, { force: true });
}
