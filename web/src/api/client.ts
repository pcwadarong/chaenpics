/**
 * api를 읽는 클라이언트. 나눠 받기와 목록끼리 시점 맞추기는 api/README.md "나눠 받기"의 규칙을 그대로 따른다.
 */

/** 브라우저가 부르는 주소. 개발 서버가 로컬 api로 넘긴다(vite.config.ts). */
export const API_BASE = "/api";

/**
 * 전체를 처음부터 다시 받는 최대 횟수. README는 "몇 번 안에 끝나지 않으면 전에 받은 캐시를 그대로 두고 나중에 다시 한다"고만 적었다.
 * 받는 동안 사진이 바뀐 게 연달아 세 번이면 그사이 다른 기기가 계속 고치고 있는 것이라, 더 붙잡지 않고 사용자에게 다시 시도를 맡긴다.
 */
export const MAX_SNAPSHOT_ATTEMPTS = 3;

/** 서버의 `{ items, next_cursor, revision }`. `next_cursor`는 서버가 준 그대로 다시 보내고 만들거나 저장하지 않는다. */
type Page<T> = { items: T[]; next_cursor: string | null; revision: string };

/** 목록의 주소와 그 항목의 타입. 타입은 `readSnapshot`의 결과에 붙이려고만 둔다. */
export type ListPath<T> = string & { readonly __item?: T };
export const listPath = <T>(path: string) => path as ListPath<T>;

type ItemsOf<Paths extends readonly ListPath<unknown>[]> = {
  -readonly [K in keyof Paths]: Paths[K] extends ListPath<infer T> ? T[] : never;
};

/** 서버가 `{"error": "..."}`로 거절한 요청. `code`로 구분한다. */
export class ApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly body: Record<string, unknown>;

  constructor(status: number, code: string, body: Record<string, unknown>) {
    super(`${status} ${code}`);
    this.name = "ApiError";
    this.status = status;
    this.code = code;
    this.body = body;
  }
}

/** 다시 받아도 정해진 횟수 안에 같은 시점의 목록을 모으지 못했다. 받아 둔 것은 바꾸지 않는다. */
export class SnapshotUnstableError extends Error {
  constructor() {
    super(`목록이 받는 동안 ${MAX_SNAPSHOT_ATTEMPTS}번 연달아 바뀌었어요`);
    this.name = "SnapshotUnstableError";
  }
}

export type ClientOptions = {
  fetch?: typeof fetch;
  /** 요청마다 붙일 헤더. 로그인(#18)이 생기면 여기로 토큰이 들어온다. */
  headers?: () => Record<string, string>;
};

export function createClient({ fetch: send = globalThis.fetch.bind(globalThis), headers = () => ({}) }: ClientOptions = {}) {
  const getJson = <T>(path: string) => request<T>(path, { headers: { accept: "application/json", ...headers() } });

  /** 쓰는 요청. 본문은 JSON만 보낸다(api/README.md). */
  const postJson = <T>(path: string, body: unknown) =>
    request<T>(path, {
      method: "POST",
      headers: { accept: "application/json", "content-type": "application/json", ...headers() },
      body: JSON.stringify(body),
    });

  async function request<T>(path: string, init: RequestInit): Promise<T> {
    const response = await send(`${API_BASE}${path}`, init);
    const body: unknown = await response.json().catch(() => undefined);
    if (response.ok && body !== undefined) return body as T;
    const error = typeof body === "object" && body !== null ? (body as Record<string, unknown>) : {};
    throw new ApiError(response.status, typeof error.error === "string" ? error.error : "unreadable_response", error);
  }

  /**
   * 한 목록을 `next_cursor`가 없을 때까지 받는다. 같은 목록의 장끼리는 서버가 시점을 맞추고, 다르면 409 `list_changed`를 준다.
   * README는 모든 응답의 `revision`을 비교하라고 하므로 서버의 409만 믿지 않고 장마다 첫 장과 견준다. 다르면 서버의 409와 같게 다룬다.
   */
  async function readList<T>(path: string): Promise<{ items: T[]; revision: string }> {
    const first = await getJson<Page<T>>(path);
    const items = [...first.items];
    let cursor = first.next_cursor;
    while (cursor !== null) {
      const separator = path.includes("?") ? "&" : "?";
      const page = await getJson<Page<T>>(`${path}${separator}cursor=${encodeURIComponent(cursor)}`);
      if (page.revision !== first.revision) throw new ApiError(409, "list_changed", { error: "list_changed" });
      items.push(...page.items);
      cursor = page.next_cursor;
    }
    return { items, revision: first.revision };
  }

  /**
   * 여러 목록을 같은 시점으로 받는다. `paths`는 받는 순서이고, README대로 가리키는 목록을 먼저, `/folders`를 마지막에 둔다.
   *
   * 목록끼리 `revision`이 다르거나 409 `list_changed`를 받으면 받은 것을 모두 버리고 처음부터 다시 받는다.
   * 비교하지 않으면 `/photos`를 받은 뒤 복구한 사진이 `/photos/trash`에도 없어서 빠진다.
   * 그 밖의 오류는 다시 받아도 같으므로 바로 던진다.
   */
  async function readSnapshot<const Paths extends readonly ListPath<unknown>[]>(paths: Paths): Promise<ItemsOf<Paths>> {
    for (let attempt = 1; attempt <= MAX_SNAPSHOT_ATTEMPTS; attempt++) {
      const lists = await readListsAtOneRevision(paths);
      if (lists !== null) return lists as ItemsOf<Paths>;
    }
    throw new SnapshotUnstableError();
  }

  /** 받는 동안 사진이 바뀌었으면 `null`. */
  async function readListsAtOneRevision(paths: readonly string[]): Promise<unknown[][] | null> {
    const lists: unknown[][] = [];
    let revision: string | undefined;
    for (const path of paths) {
      try {
        const list = await readList<unknown>(path);
        revision ??= list.revision;
        if (list.revision !== revision) return null;
        lists.push(list.items);
      } catch (error) {
        if (error instanceof ApiError && error.status === 409 && error.code === "list_changed") return null;
        throw error;
      }
    }
    return lists;
  }

  return { getJson, postJson, readList, readSnapshot };
}

export type Client = ReturnType<typeof createClient>;
