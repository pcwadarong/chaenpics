/**
 * 화면이 읽는 목록을 어디서 가져올지 정한다(docs/CACHING.md 7절 "웹", 9절 "PR 9에서 정한 것").
 * 받아 둔 목록이 있으면 `/sync`로 바뀐 것만 받아 넣고, 없거나 믿을 수 없으면 지금처럼 전체를 받는다.
 *
 * 순서의 약속: 받아 둔 목록은 서버가 `/sync`에 200으로 답한 **뒤에만** 돌려준다. 세션 쿠키는 JS가 읽을 수 없어서
 * 로그인했는지는 서버에 물어야만 안다. 먼저 그리면 로그인이 풀린 브라우저에서 남은 사진 정보가 화면에 뜬다.
 */
import { ApiError, type Client } from "../api/client.ts";
import type { Photo } from "../api/types.ts";
import { type BrowserStore, CACHE_VERSION, type StoredMeta } from "./browserStore.ts";
import type { LibraryLists } from "./library.ts";
import { applyChanges, type FullRequired, hasChanges, readSyncAnswer, type SyncAnswer, SyncAnswerError } from "./syncAnswer.ts";

/** 마지막 전체 받기에서 이만큼 지나면 다시 전체를 받는다. 흐림 점수처럼 `/sync`가 잡지 못하는 값을 맞춘다(5-2). */
export const FULL_EVERY_MS = 24 * 60 * 60 * 1000;

/** 뒤에서 맞추기가 이만큼 잇달아 실패하면 받아 둔 값을 믿지 않고 전체를 받는다. */
export const MAX_SYNC_FAILURES = 3;

/**
 * 받아 둔 목록을 그려도 되는 `full_required`. 바뀐 것이 많을 뿐 같은 DB라서 먼저 보이고 뒤에서 전체로 바꾼다.
 * 나머지(`history_replaced`, `photo_rowid_reused`, 모르는 이유)는 DB를 다시 넣었거나 다른 DB일 수 있어 그리지 않고 지운다.
 */
const STALE_BUT_SAME_DB = new Set(["too_many_changes"]);

export type LibrarySourceDeps = {
  client: Pick<Client, "getJson">;
  /** 저장소를 쓸 수 없으면 `null`. 그래도 `/sync`는 메모리의 토큰으로 쓴다. */
  store: BrowserStore | null;
  /** 전체 받기(main.ts의 `readLists`). */
  readLists: () => Promise<LibraryLists>;
  /** 어느 서버의 것인지. 남긴 것과 다르면 지운다. */
  server: string;
  /** 남긴 목록과 썸네일을 버리고 이 탭은 계속 남긴다. 다른 서버, 다른 모양, 다른 DB일 때 부른다. */
  discard: () => Promise<void>;
  /** 뒤에서 맞춘 목록이 바뀌었다. 화면은 보던 자리를 지키며 다시 그린다. */
  onChange: (lists: LibraryLists) => void;
  now?: () => number;
};

const isStatus = (error: unknown, status: number) => error instanceof ApiError && error.status === status;
const isFull = (answer: SyncAnswer): answer is FullRequired => "full_required" in answer;

export function createLibrarySource({ client, store, readLists, server, discard, onChange, now = Date.now }: LibrarySourceDeps) {
  /** 지금 화면이 보는 목록과 그 시점의 토큰. 토큰이 `null`이면 `/sync`가 없는 옛 서버라 매번 전체를 받는다. */
  let current: LibraryLists | null = null;
  let token: string | null = null;
  let fullAt = 0;
  let failures = 0;
  /** 화면이 쓴 횟수. 받는 동안 바뀌면 그 받기의 답은 쓰기 전의 값일 수 있어 넣지 않는다. */
  let writes = 0;
  let running: Promise<void> | null = null;

  const sync = async (since: string) => readSyncAnswer(await client.getJson<unknown>(`/sync?since=${encodeURIComponent(since)}`));

  /** `since` 없이 부르면 서버는 지금의 토큰만 준다(`{ token }`). */
  async function currentToken(): Promise<string> {
    const body = await client.getJson<{ token?: unknown }>("/sync");
    if (typeof body?.token !== "string" || body.token === "") throw new SyncAnswerError("token");
    return body.token;
  }

  /** 남기기는 실패해도(용량 부족) 화면은 그대로다. 다음 켤 때 남긴 토큰과 목록이 서로 맞는 한 문제가 없다. */
  async function keep(write: (store: BrowserStore) => Promise<boolean>) {
    if (store === null) return;
    try {
      await write(store);
    } catch (error) {
      console.warn("사진 정보를 이 브라우저에 남기지 못했어요", error);
    }
  }

  const metaOf = (): StoredMeta => ({ version: CACHE_VERSION, server, token: token as string, fullAt });

  /**
   * 전체를 받는다. 토큰을 **먼저** 받아야 전체를 받는 동안 바뀐 것이 다음 `/sync`에 온다(5-2 "이어 붙이는 순서").
   * `/sync`가 404인 옛 서버면 토큰 없이 받고 남기지 않는다.
   */
  async function full(given: string | null): Promise<LibraryLists> {
    let next = given;
    if (next === null) {
      try {
        next = await currentToken();
      } catch (error) {
        if (isStatus(error, 401)) throw error;
        if (!isStatus(error, 404)) console.warn("토큰을 받지 못해 이번에는 남기지 않아요", error);
      }
    }
    const startedAt = writes;
    let lists = await readLists();
    token = next;
    fullAt = now();
    failures = 0;
    // 받는 동안 화면이 썼으면 받은 목록에 그 쓰기가 없을 수 있다. 토큰 뒤의 것을 한 번 더 넣는다.
    // 이 받기가 실패해도 받은 목록과 토큰은 서로 맞다. 다음 `/sync`가 그 쓰기를 가져온다.
    if (token !== null && writes !== startedAt) {
      try {
        const answer = await sync(token);
        if (!isFull(answer)) {
          lists = applyChanges(lists, answer);
          token = answer.token;
        }
      } catch (error) {
        if (isStatus(error, 401)) throw error;
        console.warn("전체 받기 뒤의 바뀐 것을 받지 못했어요", error);
      }
    }
    current = lists;
    if (token !== null) await keep((s) => s.save(metaOf(), lists));
    // 저장하는 동안 화면이 쓴 것(`wrote`)은 `current`에만 들어 있다. 받은 목록이 아니라 그것을 돌려준다.
    return current;
  }

  /** 뒤에서 하는 전체 받기. 화면은 받아 둔 목록을 보이는 중이라 실패하면 다음에 다시 한다. */
  function fullLater(given: string | null) {
    return queue(async () => {
      try {
        onChange(await full(given));
      } catch (error) {
        if (!isStatus(error, 401)) console.warn("뒤에서 전체를 받지 못했어요", error);
      }
    });
  }

  /** 한 번에 하나씩. 맞추는 중에 또 부르면 그 맞추기를 기다린다. */
  function queue(work: () => Promise<void>): Promise<void> {
    const previous = running ?? Promise.resolve();
    const next = previous.then(work).finally(() => {
      if (running === next) running = null;
    });
    running = next;
    return next;
  }

  /**
   * 처음 그릴 목록. 401이면 그대로 던진다(main.ts가 남긴 것을 지우고 로그인 화면을 띄운다).
   * 그 밖에 받아 둔 목록을 믿을 수 없는 모든 경우(풀기 실패, 404, 다른 서버, 다른 DB)는 지금처럼 전체를 받는다.
   */
  async function start(): Promise<LibraryLists> {
    let meta: StoredMeta | null = null;
    try {
      meta = (await store?.readMeta()) ?? null;
    } catch (error) {
      console.warn("남긴 사진 정보를 읽지 못했어요", error);
    }
    if (meta !== null && (meta.version !== CACHE_VERSION || meta.server !== server)) {
      // 버리지 못하면 남긴 것을 쓰지 않고 지금처럼 돈다. 다음에 켤 때 다시 버린다.
      await discard().catch((error: unknown) => console.warn("남긴 사진 정보를 버리지 못했어요", error));
      meta = null;
    }
    if (meta === null || store === null) return full(null);

    // 큰 목록은 `/sync`를 기다리는 동안 읽는다. 다만 돌려주는 것은 서버가 답한 뒤다.
    const saved = store.readLists().catch((error: unknown) => {
      console.warn("남긴 목록을 읽지 못했어요", error);
      return null;
    });
    let answer: SyncAnswer;
    try {
      answer = await sync(meta.token);
    } catch (error) {
      if (isStatus(error, 401)) throw error;
      // 404(옛 서버), 풀 수 없는 답, 5xx, 닿지 못함. 지금처럼 전체를 받는다. 닿지 못했으면 전체 받기도 실패해 오류 화면이 뜬다.
      console.warn("바뀐 것을 받지 못해 전체를 받아요", error);
      return full(null);
    }
    const lists = validLists(await saved);
    if (isFull(answer)) {
      if (lists !== null && STALE_BUT_SAME_DB.has(answer.full_required)) {
        current = lists;
        token = meta.token;
        fullAt = meta.fullAt;
        void fullLater(answer.token);
        return lists;
      }
      await discard().catch((error: unknown) => console.warn("남긴 사진 정보를 버리지 못했어요", error));
      return full(answer.token);
    }
    if (lists === null) return full(answer.token);
    try {
      current = applyChanges(lists, answer);
    } catch (error) {
      console.warn("바뀐 것을 넣지 못해 전체를 받아요", error);
      return full(answer.token);
    }
    token = answer.token;
    fullAt = meta.fullAt;
    const shown = current;
    await keep((s) => (hasChanges(answer) ? s.save(metaOf(), shown) : s.saveToken(answer.token)));
    if (now() - fullAt > FULL_EVERY_MS) void fullLater(token);
    return shown;
  }

  /**
   * 뒤에서 바뀐 것을 받는다. 탭이 다시 보일 때, 보이는 동안 5분마다, 올리기가 끝났을 때 부른다.
   * 바뀐 것이 있으면 `onChange`. 401은 main.ts의 fetch가 이미 로그인 화면으로 보낸다.
   */
  function refresh(): Promise<void> {
    return queue(async () => {
      if (current === null) return;
      // `/sync`가 없는 옛 서버. 탭이 다시 보일 때 받던 것이 없었으니 그대로 둔다.
      if (token === null) return;
      const startedAt = writes;
      let answer: SyncAnswer;
      try {
        answer = await sync(token);
      } catch (error) {
        if (isStatus(error, 401)) return;
        failures += 1;
        console.warn(`바뀐 것을 받지 못했어요 (${failures}번째)`, error);
        if (failures >= MAX_SYNC_FAILURES) await fullAndShow(null);
        return;
      }
      failures = 0;
      // 받는 동안 화면이 썼다. 이 답은 그 쓰기 전의 값일 수 있어 버리고 다음 받기에 맡긴다.
      if (writes !== startedAt) return void refresh();
      if (isFull(answer)) {
        if (!STALE_BUT_SAME_DB.has(answer.full_required)) {
          await discard().catch((error: unknown) => console.warn("남긴 사진 정보를 버리지 못했어요", error));
        }
        return fullAndShow(answer.token);
      }
      if (!hasChanges(answer)) {
        token = answer.token;
        await keep((s) => s.saveToken(answer.token));
      } else {
        try {
          current = applyChanges(current, answer);
        } catch (error) {
          console.warn("바뀐 것을 넣지 못해 전체를 받아요", error);
          return fullAndShow(null);
        }
        token = answer.token;
        const shown = current;
        // 화면을 먼저 바꾼다. 저장(1만 6천 장이면 수백 ms)을 기다리는 동안 화면과 이 목록이 달라지지 않게 한다.
        onChange(shown);
        await keep((s) => s.save(metaOf(), shown));
      }
      if (now() - fullAt > FULL_EVERY_MS) await fullAndShow(token);
    });
  }

  async function fullAndShow(given: string | null) {
    try {
      onChange(await full(given));
    } catch (error) {
      if (!isStatus(error, 401)) console.warn("전체를 받지 못했어요", error);
    }
  }

  /** 사용자가 "다시 읽기"를 눌렀다. 전체를 받는다. */
  const reloadAll = () =>
    new Promise<LibraryLists>((resolve, reject) => {
      void queue(async () => {
        try {
          resolve(await full(null));
        } catch (error) {
          reject(error);
        }
      });
    });

  /**
   * 화면이 서버에 쓰고 답을 받았다(휴지통 보내기, 되돌리기). 바뀐 사진만 이 목록에 넣는다.
   * 화면의 사진 목록을 통째로 받지 않는다. 화면이 아직 옛 목록일 때(맞춘 목록을 저장하는 중) 답이 오면,
   * 그 옛 목록이 맞춘 목록을 덮어 다른 기기의 변경이 사라진다.
   * 남긴 목록은 고치지 않는다. 그 쓰기는 다음 `/sync`에 다시 오고, 같은 값을 넣을 뿐이다.
   */
  function wrote(change: LocalWrite) {
    writes += 1;
    if (current !== null) current = { ...current, photos: withWrite(current.photos, change) };
  }

  return { start, refresh, reloadAll, wrote };
}

export type LibrarySource = ReturnType<typeof createLibrarySource>;

/** 화면이 쓴 것. 휴지통에 보낸 사진 id, 또는 되돌려 휴지통에서 나온 사진의 지금 값. */
export type LocalWrite = { trashed: readonly string[] } | { restored: readonly Photo[] };

/** 쓴 것을 사진 목록에 넣은 새 목록. 화면(ui/app.ts)과 이 목록이 같은 규칙으로 고친다. */
export function withWrite(photos: readonly Photo[], change: LocalWrite): Photo[] {
  if ("trashed" in change) {
    const gone = new Set(change.trashed);
    return photos.filter((photo) => !gone.has(photo.id));
  }
  const back = new Map(change.restored.map((photo) => [photo.id, photo]));
  return [...photos.filter((photo) => !back.has(photo.id)), ...back.values()];
}

/** 남긴 목록이 쓸 수 있는 모양인지. 모양이 틀리면 버리고 전체를 받는다. */
function validLists(value: LibraryLists | null): LibraryLists | null {
  if (value === null || typeof value !== "object") return null;
  const keys = ["folders", "photos", "tags", "photoTags", "memos", "links", "hidden"] as const;
  return keys.every((key) => Array.isArray(value[key])) ? value : null;
}
