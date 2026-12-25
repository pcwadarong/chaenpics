// Cloudflare Pages Functions에서 돈다(functions/api/[[path]].ts). 브라우저 번들에는 들어가지 않는다.
// 웹과 api를 같은 출처로 두려는 것이다. 세션 쿠키가 웹 주소에 붙고, api에 CORS를 더하지 않는다(docs/APPLE.md "정한 것").

/** Pages의 서비스 바인딩. 인터넷을 거치지 않고 같은 계정의 Worker를 부른다. */
export type ApiBinding = { fetch(request: Request): Promise<Response> };

const PREFIX = "/api";

/**
 * `/api/photos/1?x=1` → `/photos/1?x=1`. 출처(Host)는 바꾸지 않는다.
 * 로컬에서 띄운 api는 Host가 localhost일 때만 로그인 없이 받아서(api/src/auth/session.ts의 isLocalDev), 개발 서버의 프록시와 같게 둔다.
 * `/api`로 시작하지 않으면 `null`이다. `/apis`처럼 앞만 같은 경로도 넘기지 않는다.
 */
export function toApiUrl(url: string): URL | null {
  const target = new URL(url);
  if (target.pathname !== PREFIX && !target.pathname.startsWith(`${PREFIX}/`)) return null;
  target.pathname = target.pathname.slice(PREFIX.length) || "/";
  return target;
}

const errorResponse = (status: number, error: string) =>
  new Response(JSON.stringify({ error }), { status, headers: { "content-type": "application/json" } });

/**
 * 요청을 메서드, 본문, 헤더(Cookie, Origin, Authorization 포함) 그대로 api에 넘기고, 응답도 고치지 않고 돌려준다.
 *
 * - `Set-Cookie`를 고치지 않는다. api가 주는 `__Host-session`은 `Path=/`, `Secure`, `Domain` 없음이라
 *   브라우저가 웹 출처의 쿠키로 받고, 다음 `/api` 요청에 다시 붙인다.
 * - `Origin`을 고치지 않는다. api가 쓰기 요청의 `Origin`을 `WEB_ORIGIN`(웹 주소)과 견준다.
 * - 넘기기(302)를 따라가지 않는다. 파일은 api가 R2의 서명된 주소로 넘기는데, 여기서 따라가면
 *   원본이 Pages를 거쳐 흐르고 서명된 주소의 403(만료)이 api의 응답처럼 보인다(web/README "썸네일과 서명된 주소").
 */
export async function proxyToApi(request: Request, api: ApiBinding | undefined): Promise<Response> {
  const target = toApiUrl(request.url);
  if (!target) return errorResponse(404, "not_found");
  // 바인딩을 빠뜨리고 배포하면 Pages의 500 화면 대신 api와 같은 모양의 오류를 준다.
  if (!api) return errorResponse(502, "api_unavailable");
  return api.fetch(
    new Request(target, {
      method: request.method,
      headers: request.headers,
      body: request.body,
      redirect: "manual",
      duplex: "half",
    } as RequestInit),
  );
}
