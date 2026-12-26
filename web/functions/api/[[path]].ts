// `/api`와 그 아래 모든 경로를 api Worker로 넘긴다. 바인딩 `API`는 web/wrangler.jsonc(staging)와 web/wrangler.prod.jsonc(prod)에 있다.
// 이 폴더의 파일은 모두 주소가 되므로 로직과 테스트는 src/edge/에 둔다.
import { type ApiBinding, proxyToApi } from "../../src/edge/apiProxy.ts";

export const onRequest = ({ request, env }: { request: Request; env: { API?: ApiBinding } }) => proxyToApi(request, env.API);
