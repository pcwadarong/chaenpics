/**
 * 원본을 조각으로 받는다. 규칙은 썸네일(`files/fileLoader.ts`)과 같다(api/README.md "파일 내려받기").
 *
 * 서명된 주소는 fetch가 따라가는 넘기기 안에만 있다. 응답의 `url`을 읽지 않고, 오류에는 상태 코드만 담는다.
 * 원본은 몇 GB일 수 있어 `arrayBuffer()`로 한 번에 받지 않고 `body`의 조각을 그대로 넘긴다.
 */
import { API_BASE } from "../api/client.ts";
import { FileLoadError, problemOf } from "../files/fileLoader.ts";

export type OriginalOptions = {
  fetch?: typeof fetch;
  headers?: () => Record<string, string>;
  signal?: AbortSignal;
};

/** 원본의 바이트를 조각으로. 받은 것이 없거나 받다가 끊기면 던진다. */
export async function* originalChunks(
  photoId: string,
  { fetch: send = globalThis.fetch.bind(globalThis), headers = () => ({}), signal }: OriginalOptions = {},
): AsyncGenerator<Uint8Array> {
  const serverPath = `${API_BASE}/photos/${encodeURIComponent(photoId)}/original`;
  for (let attempt = 1; ; attempt++) {
    const response = await send(serverPath, { headers: headers(), cache: "no-store", credentials: "same-origin", signal });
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
    const problem = response.ok ? "failed" : problemOf(response);
    // 만료된 서명된 주소는 다시 써도 403이라 서버 주소부터 한 번 더 부른다.
    if (problem === "expired" && attempt < 2) continue;
    throw new FileLoadError(problem, response.status);
  }
}
