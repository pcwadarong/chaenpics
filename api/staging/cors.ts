/**
 * staging R2 버킷의 CORS 규칙(`r2-cors.json`)이 넓어지지 않았는지 본다. 원격에는 아무것도 하지 않는다.
 * 규칙은 소유자가 wrangler로 직접 건다(명령은 docs/STAGING.md 9-1).
 *
 * 웹이 R2로 직접 보내는 요청은 둘뿐이다.
 * - 내려받기: 서명된 주소로 원본을 읽는다. 헤더를 직접 붙이지 않는다.
 * - 올리기: 서명된 주소로 원본을 보낸다. 서명에 든 `if-none-match`, `x-amz-checksum-sha256`(api/src/storage.ts)과,
 *   브라우저가 Blob의 형식으로 붙이는 `content-type`.
 * 웹은 R2 응답 헤더를 읽지 않아서(ETag 포함) 노출 헤더는 없다.
 */

export const ALLOWED_METHODS = ["GET", "PUT"];
export const ALLOWED_HEADERS = ["content-type", "if-none-match", "x-amz-checksum-sha256"];

/** 문제를 모두 돌려준다. 비어 있으면 통과. `webOrigin`은 `api/wrangler.jsonc`의 `env.staging.vars.WEB_ORIGIN`. */
export function checkCorsRules(json: unknown, webOrigin: string): string[] {
  const problems: string[] = [];
  const rules = (json as { rules?: unknown } | null)?.rules;
  if (!Array.isArray(rules) || rules.length === 0) return ["rules가 비어 있어요."];

  for (const [index, rule] of rules.entries()) {
    const at = `rules[${index}]`;
    const allowed = (rule as { allowed?: Record<string, unknown> } | null)?.allowed;
    const origins = allowed?.origins;
    const methods = allowed?.methods;
    const headers = allowed?.headers;
    const expose = (rule as { exposeHeaders?: unknown }).exposeHeaders ?? [];

    if (!isStrings(origins) || !isStrings(methods) || !isStrings(headers) || !isStrings(expose)) {
      problems.push(`${at}: allowed의 origins, methods, headers와 exposeHeaders는 문자열 목록이어야 해요.`);
      continue;
    }
    if (origins.length !== 1 || origins[0] !== webOrigin) {
      problems.push(`${at}: 허용 출처는 WEB_ORIGIN(${webOrigin}) 하나여야 해요. 지금은 ${JSON.stringify(origins)}.`);
    }
    if (origins.some((o) => o.includes("*"))) problems.push(`${at}: 출처에 와일드카드를 쓸 수 없어요.`);
    const extraMethods = methods.filter((m) => !ALLOWED_METHODS.includes(m.toUpperCase()));
    if (extraMethods.length > 0) problems.push(`${at}: 메서드는 ${ALLOWED_METHODS.join(", ")}만 허용해요. ${JSON.stringify(extraMethods)}는 안 돼요.`);
    const extraHeaders = headers.filter((h) => !ALLOWED_HEADERS.includes(h.toLowerCase()));
    if (extraHeaders.length > 0) problems.push(`${at}: 웹이 보내지 않는 요청 헤더가 있어요 ${JSON.stringify(extraHeaders)}. 와일드카드도 안 돼요.`);
    if (expose.length > 0) problems.push(`${at}: 웹은 R2 응답 헤더를 읽지 않아서 exposeHeaders는 비워 둬요. 읽게 되면 이 검사와 문서를 같이 고쳐요.`);
  }
  return problems;
}

function isStrings(value: unknown): value is string[] {
  return Array.isArray(value) && value.every((v) => typeof v === "string");
}
