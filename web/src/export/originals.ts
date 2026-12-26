/**
 * 원본을 조각으로 받는다. 규칙은 썸네일(`files/fileLoader.ts`)과 같다(api/README.md "파일 내려받기").
 *
 * 서명된 주소는 fetch가 따라가는 넘기기 안에만 있다. 응답의 `url`을 읽지 않고, 오류에는 상태 코드만 담는다.
 * 원본은 몇 GB일 수 있어 `arrayBuffer()`로 한 번에 받지 않고 `body`의 조각을 그대로 넘긴다.
 */
import { API_BASE } from "../api/client.ts";
import { FileLoadError, problemOf } from "../files/fileLoader.ts";

/**
 * 로그인 헤더를 만들지 못했거나 서버가 401로 답했다. 사진 한 장의 문제가 아니라 다음 장도 같으니 내보내기 전체를 멈춘다.
 * 사진마다 "받지 못함"으로 빼고 성공으로 끝내면 빈 ZIP이 백업처럼 남는다.
 */
export class SessionError extends Error {
  constructor(cause?: unknown) {
    super("로그인이 풀려 원본을 받을 수 없어요", { cause });
    this.name = "SessionError";
  }
}

/** 서버가 429로 답했다. `retryAfter`는 `Retry-After`가 알려 준 기다릴 시간(ms)이고, 없거나 읽지 못하면 null이다. */
export class RateLimitedError extends FileLoadError {
  constructor(readonly retryAfter: number | null) {
    super("failed", 429);
    this.name = "RateLimitedError";
  }
}

/** `Retry-After`는 초 수이거나 HTTP 날짜다(RFC 9110 10.2.3). 지난 날짜는 0이다. */
export function retryAfterMs(value: string | null, now: number = Date.now()): number | null {
  if (value === null) return null;
  const text = value.trim();
  if (/^\d+$/.test(text)) return Number(text) * 1_000;
  const date = Date.parse(text);
  return Number.isNaN(date) ? null : Math.max(0, date - now);
}

export type OriginalOptions = {
  fetch?: typeof fetch;
  headers?: () => Record<string, string>;
  signal?: AbortSignal;
};

/** 원본이나 라이브 영상의 바이트를 조각으로. 받은 것이 없거나 받다가 끊기면 던진다. */
export async function* originalChunks(
  photoId: string,
  { fetch: send = globalThis.fetch.bind(globalThis), headers = () => ({}), signal }: OriginalOptions = {},
  file: "original" | "live_video" = "original",
): AsyncGenerator<Uint8Array> {
  const serverPath = `${API_BASE}/photos/${encodeURIComponent(photoId)}/${file}`;
  for (let attempt = 1; ; attempt++) {
    const response = await send(serverPath, { headers: sessionHeaders(headers), cache: "no-store", credentials: "same-origin", signal });
    if (response.ok && response.body !== null) {
      const reader = response.body.getReader();
      try {
        for (;;) {
          const { done, value } = await reader.read();
          if (done) return;
          yield value;
        }
      } finally {
        // 중간에 그만두면(다른 사진으로 넘어가거나 취소) 나머지를 받지 않는다.
        await reader.cancel().catch(() => {});
      }
    }
    if (response.status === 401) throw new SessionError();
    if (response.status === 429) throw new RateLimitedError(retryAfterMs(response.headers.get("retry-after")));
    const problem = response.ok ? "failed" : problemOf(response);
    // 만료된 서명된 주소는 다시 써도 403이라 서버 주소부터 한 번 더 부른다.
    if (problem === "expired" && attempt < 2) continue;
    throw new FileLoadError(problem, response.status);
  }
}

function sessionHeaders(headers: () => Record<string, string>): Record<string, string> {
  try {
    return headers();
  } catch (error) {
    throw new SessionError(error);
  }
}
