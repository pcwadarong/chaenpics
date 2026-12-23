/**
 * wrangler.jsonc의 staging 자리 표시자에 실제 값을 채운다. 레포가 공개라 실제 D1 id와 버킷 이름은 커밋하지 않고,
 * 환경 변수로 받아 커밋하지 않는 파일에만 쓴다(docs/STAGING.md).
 */

export const PLACEHOLDERS = {
  d1Id: "__CHAENPICS_STAGING_D1_ID__",
  bucket: "__CHAENPICS_STAGING_BUCKET__",
} as const;

export type StagingValues = { d1Id: string; bucket: string };

/** `wrangler d1 create`가 주는 id의 꼴. */
const D1_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** R2 버킷 이름 규칙. 소문자, 숫자, 하이픈으로 3~63자이고 하이픈으로 시작하거나 끝나지 않는다. */
const BUCKET = /^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/;

/**
 * prod 버킷을 staging 설정에 잘못 넣으면, staging의 예약 실행이 실제 사진을 휴지통 규칙대로 지운다.
 * 이름만 보고 다 막을 수는 없어서, 이름에 staging이 들어가야 받는다.
 */
const STAGING_NAME = /staging/;

export function fillStagingConfig(source: string, values: StagingValues): string {
  if (!D1_ID.test(values.d1Id)) {
    throw new Error("D1 id는 `wrangler d1 create`가 준 값(소문자 uuid)이어야 해요.");
  }
  if (!BUCKET.test(values.bucket)) {
    throw new Error("버킷 이름은 소문자, 숫자, 하이픈으로 3~63자여야 해요.");
  }
  if (!STAGING_NAME.test(values.bucket)) {
    throw new Error("staging 버킷 이름에는 staging이 들어가야 해요. prod 버킷을 잘못 넣지 않게 막아요.");
  }

  let filled = source;
  for (const key of ["d1Id", "bucket"] as const) {
    if (!filled.includes(PLACEHOLDERS[key])) throw new Error(`wrangler.jsonc에 ${PLACEHOLDERS[key]} 자리가 없어요.`);
    filled = filled.replaceAll(PLACEHOLDERS[key], values[key]);
  }
  if (filled.includes("__CHAENPICS_STAGING_")) throw new Error("채우지 못한 staging 자리 표시자가 남았어요.");
  return filled;
}
