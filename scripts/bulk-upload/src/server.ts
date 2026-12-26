/**
 * 서버(API)에 닿는 길은 이 파일 하나다. 요청은 모두 `call`을 지나고, `call`은 `ROUTES`에 있는 길만 보낸다.
 * R2에 사진을 보내는 일은 `r2.ts`가 따로 맡는다. 그쪽에는 쿠키가 없다.
 *
 *   bulk.ts ─→ openClient(서버, 쿠키) ─→ request("GET /photos") / send("POST /photos", 값) ─→ fetch(서버 주소 + 길)
 *                                           ├ ROUTES 밖이면 보내지 않고 오류
 *                                           ├ 3xx는 따라가지 않고 오류(쿠키가 다른 곳으로 가지 않게)
 *                                           └ Set-Cookie로 새 값이 오면 메모리의 값만 바꾼다
 *
 * 로그인은 웹 뷰어의 `__Host-session` 쿠키 값이다(소유자 결정 2026-12-26, 올리기 전용 열쇠는 만들지 않는다).
 * 이 값은 휴지통, 비우기까지 할 수 있는 전체 권한이라 메모리에만 두고 파일, 로그, 오류 글에 넣지 않는다.
 * 오류 글은 길과 상태 코드, 서버의 오류 코드로만 만든다.
 */

/** 웹 세션 쿠키 이름. `api/src/auth/session.ts`의 `SESSION_COOKIE`와 같다. */
export const SESSION_COOKIE = "__Host-session";

/**
 * 부를 수 있는 길. 목록 읽기 넷과 새 사진 올리기에 쓰는 셋(폴더 만들기, 올릴 주소 받기, 사진 기록)이다.
 * 그 밖의 길(휴지통, 되살리기, 비우기, 고치기, 원본 받기)은 더하지 않는다. 이미 있는 사진은 건드리지 않는다.
 */
export const ROUTES = [
  "GET /folders",
  "GET /folders/inbox",
  "GET /photos",
  "GET /photos/trash",
  "POST /folders",
  "POST /uploads",
  "POST /photos",
] as const;
export type Route = (typeof ROUTES)[number];
export type ReadRoute = Extract<Route, `GET ${string}`>;
export type WriteRoute = Extract<Route, `POST ${string}`>;

const LOCAL_HOSTS = new Set(["localhost", "127.0.0.1", "[::1]"]);

export type ServerKind = "local" | "staging" | "prod";

export type Server = {
  /** 끝에 `/`가 없는 API 주소. 길을 그대로 뒤에 붙인다. */
  base: string;
  origin: string;
  kind: ServerKind;
};

export const KIND_LABEL: Record<ServerKind, string> = { local: "로컬", staging: "STAGING", prod: "PROD" };

/**
 * 소유자가 넣은 API 주소를 확인한다. https만 받고, 이 컴퓨터(localhost)만 http를 받는다.
 * 주소에 `staging`이 없으면 prod로 본다(설계 4.6). 잘못 본 쪽이 prod여야 더 조심하게 된다.
 */
export function parseServer(input: string): Server | { error: string } {
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return { error: `서버 주소로 읽을 수 없어요: ${input}` };
  }
  const local = LOCAL_HOSTS.has(url.hostname);
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    return { error: "서버 주소는 https://로 시작해야 해요. 이 컴퓨터의 시험 서버(localhost)만 http를 받아요" };
  }
  if (url.username !== "" || url.password !== "") return { error: "서버 주소에 아이디나 비밀번호를 넣지 말아 주세요" };
  if (url.search !== "" || url.hash !== "") return { error: "서버 주소에서 ? 와 # 뒤를 빼 주세요" };
  const base = `${url.origin}${url.pathname.replace(/\/+$/, "")}`;
  const kind: ServerKind = local ? "local" : url.hostname.toLowerCase().includes("staging") ? "staging" : "prod";
  return { base, origin: url.origin, kind };
}

/**
 * 붙여 넣은 글에서 쿠키 값만 꺼낸다. `__Host-session=값`, 따옴표, 앞뒤 공백, 붙여 넣기 표시(ESC 글자)를 허락한다.
 * 서버의 토큰은 base64url 두 덩어리를 점으로 이은 모양이라 그 밖의 글자가 있으면 거절한다. 헤더에 줄바꿈이 끼어들 수도 없다.
 */
export function sessionValue(pasted: string): string | null {
  // 이스케이프 시퀀스 끝 글자(@~)는 의도한 범위라 `no-control-regex` 류 검사를 피해 RegExp로 만든다.
  let text = pasted.replace(new RegExp("\\u001b\\[[0-9;]*[@-~]", "g"), "").trim();
  text = text.replace(/^cookie:\s*/i, "");
  if (text.startsWith(`${SESSION_COOKIE}=`)) text = text.slice(SESSION_COOKIE.length + 1);
  text = text.replace(/;.*$/s, "").trim().replace(/^"(.*)"$/s, "$1");
  return /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(text) ? text : null;
}

export class ServerError extends Error {
  readonly status: number | null;
  readonly code: string | null;
  /** 서버가 `Retry-After`로 기다리라고 한 시간. 없으면 `null`. */
  readonly retryAfterMs: number | null;

  constructor(message: string, status: number | null = null, code: string | null = null, retryAfterMs: number | null = null) {
    super(message);
    this.status = status;
    this.code = code;
    this.retryAfterMs = retryAfterMs;
  }

  /**
   * 잠깐 뒤 같은 요청을 다시 보내면 될 수 있는 오류. 닿지 못함(인터넷), 5xx, 429다.
   * Cloudflare의 하루 한도(오류 1027)와 D1 쓰기 한도도 여기에 든다. 우리 Worker는 D1 한도를 500으로만 답한다(설계 5.6).
   */
  get temporary(): boolean {
    return this.status === null || this.status === 429 || this.status >= 500;
  }
}

/** 401. 쿠키가 틀렸거나 만료됐다. 다시 붙여 넣으면 된다. */
export class SignedOut extends ServerError {
  constructor(route: Route) {
    super(`로그인이 안 됐어요(${route}, 401). 웹 뷰어에서 다시 로그인한 뒤 ${SESSION_COOKIE} 값을 새로 복사해 붙여 넣어 주세요`, 401, "unauthorized");
  }
}

export type Client = {
  readonly server: Server;
  /** 읽기. 성공한 답의 본문을 준다. */
  request(route: ReadRoute, query?: Record<string, string>): Promise<unknown>;
  /** 쓰기. 새로 만들었는지(201) 이미 있던 것인지(200)를 가를 수 있게 상태 코드도 준다. */
  send(route: WriteRoute, body: unknown): Promise<{ status: number; body: unknown }>;
};

export type FetchLike = (url: URL, init: RequestInit) => Promise<Response>;

/** `Set-Cookie` 한 줄에서 세션 값. 다른 쿠키이거나 비우는 값이면 `null`. */
function renewedSession(setCookie: string): string | null {
  const [pair] = setCookie.split(";");
  const index = pair?.indexOf("=") ?? -1;
  if (pair === undefined || index < 0 || pair.slice(0, index).trim() !== SESSION_COOKIE) return null;
  return sessionValue(pair.slice(index + 1));
}

/** 서버 요청 하나를 기다리는 시간. 답과 본문이 작아 넉넉하다. 목록 한 쪽(GET)도 이 안에 온다. */
export const REQUEST_TIMEOUT_MS = 120_000;

export function openClient(server: Server, cookie: string, fetchImpl: FetchLike = fetch): Client {
  if (sessionValue(cookie) !== cookie) throw new ServerError(`${SESSION_COOKIE} 값의 모양이 맞지 않아요`);
  let session = cookie;

  async function call(route: Route, query: Record<string, string>, body?: unknown): Promise<{ status: number; body: unknown }> {
    // 타입으로도 막지만, 문자열을 만들어 넘기는 코드가 생겨도 여기서 한 번 더 막는다.
    if (!(ROUTES as readonly string[]).includes(route)) throw new ServerError(`이 스크립트가 부르지 않는 길이에요: ${String(route)}`);
    const [method, path] = route.split(" ") as [string, string];
    const url = new URL(`${server.base}${path}`);
    for (const [name, value] of Object.entries(query)) url.searchParams.set(name, value);
    if (url.origin !== server.origin) throw new ServerError(`정한 서버 밖의 주소예요: ${url.origin}`);

    const headers: Record<string, string> = { cookie: `${SESSION_COOKIE}=${session}`, accept: "application/json" };
    // 웹 쿠키로 온 쓰기 요청은 Origin이 웹 뷰어의 출처여야 받는다(`requireWebOrigin`). API 주소는 웹 뷰어 주소 + /api라 그 출처다.
    if (method === "POST") Object.assign(headers, { "content-type": "application/json", origin: server.origin });
    let response: Response;
    try {
      response = await fetchImpl(url, {
        method,
        headers,
        ...(method === "POST" ? { body: JSON.stringify(body) } : {}),
        // 따라가면 쿠키가 다른 곳으로 갈 수 있다. 서버는 이 길들에서 리다이렉트하지 않는다.
        redirect: "manual",
        // 잠든 뒤 깨어나 죽은 연결을 붙들고 멈추지 않게 한다. 시간이 지나면 잠깐의 오류(status null)로 다시 보낸다.
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
    } catch (error) {
      if (error instanceof Error && error.name === "TimeoutError") throw new ServerError(`서버가 ${REQUEST_TIMEOUT_MS / 1000}초 동안 답하지 않았어요(${route}). 인터넷 연결을 봐 주세요`);
      const cause = error instanceof Error && error.cause instanceof Error ? error.cause.message : error instanceof Error ? error.message : "";
      throw new ServerError(`서버에 닿지 못했어요(${route}). 주소와 인터넷 연결을 봐 주세요${cause === "" ? "" : ` (${cause})`}`);
    }

    // 실패한 응답에 온 새 쿠키도 진짜 서버가 준 값이다. 값은 메모리에만 둔다.
    for (const line of response.headers.getSetCookie()) {
      const renewed = renewedSession(line);
      if (renewed !== null) session = renewed;
    }
    if (response.status >= 300 && response.status < 400) {
      await response.body?.cancel();
      const location = response.headers.get("location");
      const where = location === null ? "" : ` → ${URL.canParse(location, url) ? new URL(location, url).origin : "알 수 없는 곳"}`;
      throw new ServerError(`서버가 다른 주소로 보내려 해서 멈췄어요(${route}, ${response.status}${where}). API 주소가 맞는지 봐 주세요`, response.status);
    }
    if (response.status === 401) {
      await response.body?.cancel();
      throw new SignedOut(route);
    }
    const retryAfterMs = retryAfter(response.headers.get("retry-after"));
    let text: string;
    try {
      text = await response.text();
    } catch {
      throw new ServerError(`서버의 답을 받다가 끊겼어요(${route}). 인터넷 연결을 봐 주세요`);
    }
    let answer: unknown;
    try {
      answer = JSON.parse(text);
    } catch {
      // Cloudflare의 한도 오류(1027)나 장애 화면은 HTML이다. 상태 코드로 다시 시도할지 정한다.
      throw new ServerError(
        `서버의 답이 JSON이 아니에요(${route}, ${response.status}). API 주소가 맞는지 봐 주세요. 웹 뷰어 주소라면 끝에 /api를 붙여요`,
        response.status,
        null,
        retryAfterMs,
      );
    }
    if (!response.ok) {
      const code = typeof (answer as { error?: unknown })?.error === "string" ? (answer as { error: string }).error : null;
      throw new ServerError(`서버가 거절했어요(${route}, ${response.status}${code === null ? "" : ` ${code}`})`, response.status, code, retryAfterMs);
    }
    return { status: response.status, body: answer };
  }

  return {
    server,
    request: async (route, query = {}) => (await call(route, query)).body,
    send: (route, body) => call(route, {}, body),
  };
}

/** `Retry-After`의 초(또는 날짜). 한 시간이 넘으면 한 시간으로 줄인다. */
function retryAfter(header: string | null): number | null {
  if (header === null) return null;
  const seconds = /^\d+$/.test(header.trim()) ? Number(header.trim()) : (Date.parse(header) - Date.now()) / 1000;
  return Number.isFinite(seconds) ? Math.min(Math.max(0, seconds), 3600) * 1000 : null;
}

/** 목록이 받는 중에 바뀌면 서버가 409 `list_changed`를 준다. 처음부터 다시 받는 횟수. */
export const LIST_ATTEMPTS = 3;

/** 목록 한 쪽의 모양. 서버의 `Page`와 같다(`api/src/page.ts`). */
type Page = { items: unknown[]; next_cursor: string | null; revision: string };

function isPage(body: unknown): body is Page {
  const page = body as Page | null;
  return Array.isArray(page?.items) && (page.next_cursor === null || typeof page.next_cursor === "string") && typeof page.revision === "string";
}

/**
 * 끝까지 받은 목록과 그 시점. 서버는 사진이 바뀔 때마다 달라지는 `revision`을 쪽마다 준다.
 * 한 목록 안에서는 쪽마다 같다(다르면 서버가 409 `list_changed`를 준다). 여러 목록끼리 시점을 맞출 때 견준다.
 */
export type List = { items: unknown[]; revision: string };

/**
 * 나눠 주는 목록을 끝까지 받는다. 중간에 하나라도 실패하면 받은 것을 버리고 오류를 던진다.
 * 반쯤 받은 목록으로 견주면 이미 있는 사진을 "새로 올림"으로 세게 된다.
 */
export async function readAll(client: Client, route: Exclude<ReadRoute, "GET /folders/inbox">, onPage?: (pages: number) => void): Promise<List> {
  for (let attempt = 1; ; attempt++) {
    const items: unknown[] = [];
    let cursor: string | null = null;
    let revision: string | null = null;
    // 서버가 같은 다음 쪽을 다시 주면 끝없이 돈다. 그때는 멈춘다.
    const seen = new Set<string>();
    let pages = 0;
    try {
      do {
        const body = await client.request(route, cursor === null ? {} : { cursor });
        if (!isPage(body)) throw new ServerError(`서버의 목록 모양이 예상과 달라요(${route})`);
        items.push(...body.items);
        revision ??= body.revision;
        cursor = body.next_cursor;
        if (cursor !== null) {
          if (seen.has(cursor)) throw new ServerError(`서버가 같은 쪽을 다시 줘서 멈췄어요(${route})`);
          seen.add(cursor);
        }
        onPage?.(++pages);
      } while (cursor !== null);
      return { items, revision: revision! };
    } catch (error) {
      // 폰이 사진을 고치는 중이면 목록이 바뀐다. 처음부터 다시 받으면 된다.
      if (error instanceof ServerError && error.code === "list_changed" && attempt < LIST_ATTEMPTS) continue;
      throw error;
    }
  }
}
