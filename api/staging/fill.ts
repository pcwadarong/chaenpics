import { rmSync } from "node:fs";
import { join } from "node:path";

/**
 * wrangler.jsonc의 staging, prod 자리 표시자에 실제 값을 채운다. 레포가 공개라 실제 D1 id와 버킷 이름은 커밋하지 않고,
 * 환경 변수로 받아 커밋하지 않는 파일에만 쓴다(docs/STAGING.md).
 */

export const ENVS = ["staging", "prod"] as const;
export type DeployEnv = (typeof ENVS)[number];

export type DeployValues = { d1Id: string; bucket: string };

/** `__CHAENPICS_STAGING_D1_ID__`, `__CHAENPICS_PROD_BUCKET__`처럼 환경 이름이 든 자리 표시자. */
export function placeholders(env: DeployEnv) {
  const prefix = `__CHAENPICS_${env.toUpperCase()}_`;
  return { prefix, d1Id: `${prefix}D1_ID__`, bucket: `${prefix}BUCKET__` } as const;
}

/** `wrangler d1 create`가 주는 id의 꼴. 비었거나 자리 표시자 그대로면 여기서 걸린다. */
const D1_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** R2 버킷 이름 규칙. 소문자, 숫자, 하이픈으로 3~63자이고 하이픈으로 시작하거나 끝나지 않는다. */
const BUCKET = /^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/;

/**
 * 버킷 이름에 자기 환경 이름이 있고 다른 환경 이름이 없어야 받는다. 이름만 보고 다 막을 수는 없지만, 둘이 바뀌어 들어가는 건 막는다.
 * - prod 버킷이 staging 설정에 들어가면 staging의 예약 실행이 실제 사진을 휴지통 규칙대로 지운다.
 * - staging 버킷이 prod 설정에 들어가면 실제 사진이 가짜 사진과 섞이고, staging을 치울 때 같이 사라진다.
 */
function checkBucketEnv(env: DeployEnv, bucket: string) {
  if (!bucket.includes(env)) {
    throw new Error(`${env} 버킷 이름에는 ${env}가 들어가야 해요. 다른 환경의 버킷을 잘못 넣지 않게 막아요.`);
  }
  const other = ENVS.find((name) => name !== env && bucket.includes(name));
  if (other) throw new Error(`${env} 버킷 이름에 ${other}가 들어 있어요. ${other} 버킷을 ${env} 설정에 넣지 않게 막아요.`);
}

export function fillConfig(source: string, env: DeployEnv, values: DeployValues): string {
  if (!D1_ID.test(values.d1Id)) {
    throw new Error("D1 id는 `wrangler d1 create`가 준 값(소문자 uuid)이어야 해요.");
  }
  if (!BUCKET.test(values.bucket)) {
    throw new Error("버킷 이름은 소문자, 숫자, 하이픈으로 3~63자여야 해요.");
  }
  checkBucketEnv(env, values.bucket);

  const marks = placeholders(env);
  let filled = source;
  for (const key of ["d1Id", "bucket"] as const) {
    if (!filled.includes(marks[key])) throw new Error(`wrangler.jsonc에 ${marks[key]} 자리가 없어요.`);
    filled = filled.replaceAll(marks[key], values[key]);
  }
  if (filled.includes(marks.prefix)) throw new Error(`채우지 못한 ${env} 자리 표시자가 남았어요.`);
  return filled;
}

/** prod:config가 만드는 두 파일. staging은 지금처럼 두고 prod만 새로 만들기 전에 지운다. */
export const PROD_OUTPUTS = ["wrangler.prod.local.jsonc", "r2-cors.prod.local.json"] as const;

/** 만들다 실패하면 지난번 파일이 남아 그걸로 배포하게 된다. 그래서 prod는 맨 먼저 지난번 파일을 지우고 시작한다. */
export function clearPreviousOutputs(dir: string, env: DeployEnv) {
  if (env !== "prod") return;
  for (const file of PROD_OUTPUTS) rmSync(join(dir, file), { force: true });
}

/**
 * 셸에 staging과 prod의 D1 id가 둘 다 있고 같으면 거절한다. staging DB를 prod에 넣으면 실제 사진 정보가 가짜 정보와 섞인다.
 * id는 레포에 두지 않는 값이라 오류 글에 찍지 않는다. staging 변수가 없으면 견줄 수 없어서 지나간다.
 */
export function checkDistinctD1(env: DeployEnv, environ: Record<string, string | undefined>) {
  if (env !== "prod") return;
  const staging = environ.CHAENPICS_STAGING_D1_ID;
  if (staging && staging === environ.CHAENPICS_PROD_D1_ID) {
    throw new Error("CHAENPICS_PROD_D1_ID가 CHAENPICS_STAGING_D1_ID와 같아요. prod에는 prod D1의 id를 넣어요.");
  }
}
