/**
 * 서버에 닿는 길은 이 파일 하나다. 요청은 모두 `request`를 지나고, `request`는 `ROUTES`에 있는 길만 보낸다.
 *
 *   bulk.ts ─→ openClient(서버, 쿠키) ─→ request("GET /photos") ─→ fetch(서버 주소 + 길)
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
 * 부를 수 있는 길. 지금은 견주기에 쓰는 읽기 넷뿐이다.
 * 올리기 조각에서 `POST /folders`, `POST /uploads`, `POST /photos`를 더한다. 그 밖의 길(휴지통, 비우기, 고치기, 원본 받기)은 더하지 않는다.
 */
export const ROUTES = ["GET /folders", "GET /folders/inbox", "GET /photos", "GET /photos/trash"] as const;
export type Route = (typeof ROUTES)[number];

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

  constructor(message: string, status: number | null = null, code: string | null = null) {
    super(message);
    this.status = status;
    this.code = code;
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
  request(route: Route, query?: Record<string, string>): Promise<unknown>;
};

export type FetchLike = (url: URL, init: RequestInit) => Promise<Response>;

/** `Set-Cookie` 한 줄에서 세션 값. 다른 쿠키이거나 비우는 값이면 `null`. */
function renewedSession(setCookie: string): string | null {
  const [pair] = setCookie.split(";");
  const index = pair?.indexOf("=") ?? -1;
  if (pair === undefined || index < 0 || pair.slice(0, index).trim() !== SESSION_COOKIE) return null;
  return sessionValue(pair.slice(index + 1));
}

export function openClient(server: Server, cookie: string, fetchImpl: FetchLike = fetch): Client {
  if (sessionValue(cookie) !== cookie) throw new ServerError(`${SESSION_COOKIE} 값의 모양이 맞지 않아요`);
  let session = cookie;

  async function request(route: Route, query: Record<string, string> = {}): Promise<unknown> {
    // 타입으로도 막지만, 문자열을 만들어 넘기는 코드가 생겨도 여기서 한 번 더 막는다.
    if (!(ROUTES as readonly string[]).includes(route)) throw new ServerError(`이 스크립트가 부르지 않는 길이에요: ${String(route)}`);
    const [method, path] = route.split(" ") as [string, string];
    const url = new URL(`${server.base}${path}`);
    for (const [name, value] of Object.entries(query)) url.searchParams.set(name, value);
    if (url.origin !== server.origin) throw new ServerError(`정한 서버 밖의 주소예요: ${url.origin}`);

    let response: Response;
    try {
      response = await fetchImpl(url, {
        method,
        headers: { cookie: `${SESSION_COOKIE}=${session}`, accept: "application/json" },
        // 따라가면 쿠키가 다른 곳으로 갈 수 있다. 서버는 이 길들에서 리다이렉트하지 않는다.
        redirect: "manual",
      });
    } catch (error) {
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
    const text = await response.text();
    let body: unknown;
    try {
      body = JSON.parse(text);
    } catch {
      throw new ServerError(
        `서버의 답이 JSON이 아니에요(${route}, ${response.status}). API 주소가 맞는지 봐 주세요. 웹 뷰어 주소라면 끝에 /api를 붙여요`,
        response.status,
      );
    }
    if (!response.ok) {
      const code = typeof (body as { error?: unknown })?.error === "string" ? (body as { error: string }).error : null;
      throw new ServerError(`서버가 거절했어요(${route}, ${response.status}${code === null ? "" : ` ${code}`})`, response.status, code);
    }
    return body;
  }

  return { server, request };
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
export async function readAll(client: Client, route: "GET /folders" | "GET /photos" | "GET /photos/trash", onPage?: (pages: number) => void): Promise<List> {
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
