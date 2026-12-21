/**
 * 사진 파일(썸네일)을 받아 `blob:` 주소로 준다. 규칙은 api/README.md "파일 내려받기"와 "앱이 지킬 것"이다.
 *
 * - 서버 주소(`/api/photos/:id/thumb_sm`)에 로그인 헤더를 붙여 부르고, 서버가 넘긴 서명된 주소는 fetch가 따라간다.
 *   서명된 주소는 5분 동안 누구나 파일을 받을 수 있는 열쇠라, 이 파일 밖으로 내보내지 않는다. `<img src>`, 로그, 저장소, 화면 주소에
 *   남지 않게 받은 바이트만 `blob:` 주소로 바꿔 준다. 오류에도 주소를 담지 않는다.
 * - 403(`application/xml`, 주소 만료)이면 서명된 주소를 다시 쓰지 않고 서버 주소부터 한 번 더 부른다.
 * - 서명된 주소는 부를 때마다 달라서 브라우저 캐시로는 다시 찾을 수 없다. 그래서 사진 id와 파일 종류로 최근 것만 기억한다.
 */
import { API_BASE } from "../api/client.ts";

export type FileKind = "thumb_sm" | "thumb_lg";

/** 받지 못한 이유. 화면은 이 값으로 문구를 고른다. */
export type FileProblem = "photo_not_found" | "file_missing" | "expired" | "failed";

export class FileLoadError extends Error {
  readonly problem: FileProblem;
  readonly status: number;

  constructor(problem: FileProblem, status: number) {
    // 메시지에 주소를 넣지 않는다. 오류가 콘솔에 찍혀도 서명된 주소가 남지 않는다.
    super(`${problem} (${status})`);
    this.name = "FileLoadError";
    this.problem = problem;
    this.status = status;
  }
}

export type FileLoaderOptions = {
  fetch?: typeof fetch;
  headers?: () => Record<string, string>;
  /** 기억해 둘 파일 수. 썸네일 하나가 수십 KB라 수백 장은 메모리에 부담이 없다. */
  capacity?: number;
  /** 한꺼번에 받는 수. 그리드를 빨리 내리면 수백 장을 한 번에 부르게 되어 막는다. */
  concurrency?: number;
  createObjectURL?: (blob: Blob) => string;
  revokeObjectURL?: (url: string) => void;
};

export function createFileLoader({
  fetch: send = globalThis.fetch.bind(globalThis),
  headers = () => ({}),
  capacity = 400,
  concurrency = 6,
  createObjectURL = (blob) => URL.createObjectURL(blob),
  revokeObjectURL = (url) => URL.revokeObjectURL(url),
}: FileLoaderOptions = {}) {
  /** 키는 `사진 id/종류`. Map은 넣은 순서를 지켜서 맨 앞이 가장 오래 안 쓴 것이다. */
  const cache = new Map<string, string>();
  const pending = new Map<string, Promise<string>>();
  const queue: (() => void)[] = [];
  let running = 0;

  async function withSlot<T>(work: () => Promise<T>): Promise<T> {
    if (running >= concurrency) await new Promise<void>((resolve) => queue.push(resolve));
    running += 1;
    try {
      return await work();
    } finally {
      running -= 1;
      queue.shift()?.();
    }
  }

  /** 서버 주소부터 부른다. 서명된 주소가 만료됐으면 한 번 더 서버 주소부터. */
  async function download(photoId: string, kind: FileKind): Promise<Blob> {
    const serverPath = `${API_BASE}/photos/${encodeURIComponent(photoId)}/${kind}`;
    for (let attempt = 1; ; attempt++) {
      // 로그인 헤더는 요청마다 넣는다. 다른 출처(실제 R2)로 넘어갈 때 브라우저가 빼는 것은 Authorization 하나뿐이다(Fetch 표준).
      // 다른 이름의 헤더는 그대로 따라가 R2가 거절하거나 서명된 주소와 함께 토큰이 R2로 간다. 로그인(#18)은 Authorization만 쓰거나,
      // redirect: "manual"로 받지 말고 서버가 서명된 주소를 JSON으로 주게 해서 직접 따라가야 한다(manual로 받은 응답은 Location을 읽을 수 없다).
      // 응답의 url에는 서명된 주소가 들어 있어 읽지 않는다.
      const response = await send(serverPath, { headers: headers(), cache: "no-store", credentials: "same-origin" });
      if (response.ok) {
        // 로컬 R2는 형식을 늘 application/octet-stream으로 준다. 썸네일은 JPEG로 만들어 올린다(api/src/storage.ts).
        return new Blob([await response.arrayBuffer()], { type: "image/jpeg" });
      }
      const problem = problemOf(response);
      if (problem === "expired" && attempt < 2) continue;
      throw new FileLoadError(problem, response.status);
    }
  }

  function remember(key: string, url: string) {
    cache.set(key, url);
    while (cache.size > capacity) {
      const [oldest] = cache;
      if (oldest === undefined) break;
      cache.delete(oldest[0]);
      // 이미 화면에 그려진 그림은 주소를 풀어도 남는다. 다시 보이면 새로 받는다.
      revokeObjectURL(oldest[1]);
    }
  }

  /** 받은 파일의 `blob:` 주소. 같은 파일을 여러 곳에서 동시에 불러도 한 번만 받는다. */
  function load(photoId: string, kind: FileKind): Promise<string> {
    const key = `${photoId}/${kind}`;
    const cached = cache.get(key);
    if (cached !== undefined) {
      cache.delete(key);
      cache.set(key, cached);
      return Promise.resolve(cached);
    }
    const inFlight = pending.get(key);
    if (inFlight !== undefined) return inFlight;
    const loading = withSlot(() => download(photoId, kind))
      .then((blob) => {
        const url = createObjectURL(blob);
        remember(key, url);
        return url;
      })
      .finally(() => pending.delete(key));
    pending.set(key, loading);
    return loading;
  }

  return { load };
}

export type FileLoader = ReturnType<typeof createFileLoader>;

/** api/README.md "파일 내려받기"의 표. 서버가 답한 404는 JSON, R2가 답한 것은 XML이다. 원본 내보내기(`export/originals.ts`)도 쓴다. */
export function problemOf(response: Response): FileProblem {
  const isJson = (response.headers.get("content-type") ?? "").includes("application/json");
  if (response.status === 404) return isJson ? "photo_not_found" : "file_missing";
  if (response.status === 403 && !isJson) return "expired";
  return "failed";
}
