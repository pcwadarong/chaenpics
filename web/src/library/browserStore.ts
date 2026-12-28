/**
 * 이 브라우저에 남기는 사진 정보(docs/CACHING.md 7절 "웹"). 목록 7개와 `/sync` 토큰, 작은 썸네일의 색인을 IndexedDB 하나에 둔다.
 * 썸네일 바이트는 Cache Storage에 있고(files/thumbKeep.ts), 여기에는 무엇이 얼마나 있고 언제 봤는지만 적는다.
 *
 * 지우기는 DB를 지우지(deleteDatabase) 않고 이 탭의 연결로 안의 것만 비운다. DB 지우기는 다른 탭이 연결을 놓을 때까지 기다려서,
 * 다른 탭이 열려 있으면 로그아웃이 끝나지 않는다.
 *
 * 비운 뒤에 다른 탭(또는 이 탭)에서 늦게 끝난 받기가 다시 채우지 않게 "세대"를 둔다. 탭은 처음 열 때 읽은 세대를 들고 있고,
 * 쓸 때마다 같은 트랜잭션에서 세대가 그대로인지 본다. 비우기는 새 세대를 적어서, 그 전에 연 탭의 쓰기는 모두 버려진다.
 */
import type { LibraryLists } from "./library.ts";

const DB_NAME = "chaenpics";
const DB_VERSION = 1;
const STATE = "state";
const THUMBS = "thumbs";
const META_KEY = "meta";
const LISTS_KEY = "lists";

/**
 * 남긴 목록의 모양. 목록의 칸이나 넣는 규칙이 바뀌면 올린다. 다르면 남긴 것을 버리고 전체를 받는다.
 * IndexedDB의 버전(`DB_VERSION`)은 저장소 모양이라 따로 둔다.
 */
export const CACHE_VERSION = 1;

/** 목록과 함께 적는 작은 값. 켤 때 이것만 먼저 읽어 `/sync`를 보내고, 큰 목록은 그동안 읽는다. */
export type StoredMeta = {
  version: number;
  /** 어느 서버의 것인지(`serverKey`). 다르면 쓰지 않고 지운다. */
  server: string;
  token: string;
  /** 마지막으로 전체를 받은 때(ms). 24시간이 지나면 다시 전체를 받는다. */
  fullAt: number;
};

/** 썸네일 색인 한 줄. `key`는 Cache Storage의 주소와 같다. */
export type ThumbEntry = { key: string; bytes: number; seen: number };

/** 비우기가 적는 세대. 처음 만든 DB에는 없다(`undefined`). */
type Epoch = string | undefined;
type MetaRecord = Partial<StoredMeta> & { epoch?: string };

export type BrowserStore = {
  readMeta(): Promise<StoredMeta | null>;
  readLists(): Promise<LibraryLists | null>;
  /** 목록과 토큰을 한 트랜잭션에 쓴다. 세대가 바뀌었으면(그사이 비웠으면) 쓰지 않고 거짓이다. */
  save(meta: StoredMeta, lists: LibraryLists): Promise<boolean>;
  /** 바뀐 것이 없을 때 토큰만 바꾼다. */
  saveToken(token: string): Promise<boolean>;
  /** 썸네일 색인. 세대가 바뀌었으면 쓰지 않고 거짓이다. */
  putThumbs(entries: readonly ThumbEntry[]): Promise<boolean>;
  /** 마지막으로 본 때가 오래된 것부터 `limit` 바이트를 넘는 만큼 색인에서 빼고 그 키를 준다. */
  evictThumbs(limit: number): Promise<string[]>;
  /**
   * 안의 것을 모두 비우고 세대를 바꾼다. 실패하면 던진다.
   * 로그아웃과 풀린 세션은 이 탭도 그 뒤로 쓰지 않는다. `keepWriting`이면(다른 서버, 다른 모양) 이 탭은 새 세대로 계속 쓴다.
   */
  clear(options?: { keepWriting?: boolean }): Promise<void>;
};

const request = <T>(req: IDBRequest<T>) =>
  new Promise<T>((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });

const done = (tx: IDBTransaction) =>
  new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
    tx.onabort = () => reject(tx.error ?? new DOMException("트랜잭션을 그만뒀어요", "AbortError"));
  });

function open(factory: IDBFactory): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = factory.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains(STATE)) db.createObjectStore(STATE);
      if (!db.objectStoreNames.contains(THUMBS)) db.createObjectStore(THUMBS, { keyPath: "key" }).createIndex("seen", "seen");
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
    // 다른 탭이 옛 버전으로 붙잡고 있다. 기다리지 않고 저장소 없이 돈다.
    req.onblocked = () => reject(new DOMException("다른 탭이 저장소를 붙잡고 있어요", "InvalidStateError"));
  });
}

/**
 * 저장소를 연다. 사생활 보호 창처럼 IndexedDB를 쓸 수 없으면 `null`이고, 화면은 지금처럼 남기지 않고 돈다.
 * 연 때의 세대를 기억한다. 이 탭의 쓰기는 이 세대일 때만 들어간다.
 */
export async function openBrowserStore(factory: IDBFactory | undefined = globalThis.indexedDB): Promise<BrowserStore | null> {
  if (factory === undefined) return null;
  let db: IDBDatabase;
  try {
    db = await open(factory);
  } catch (error) {
    console.warn("IndexedDB를 열지 못해 사진 정보를 남기지 않아요", error);
    return null;
  }
  // 나중에 DB 모양을 올리면 다른 탭의 새 버전이 이 연결을 기다린다. 놓고 이 탭은 더 쓰지 않는다.
  let closed = false;
  db.onversionchange = () => {
    closed = true;
    db.close();
  };
  let epoch: Epoch;
  try {
    const tx = db.transaction(STATE, "readonly");
    epoch = ((await request(tx.objectStore(STATE).get(META_KEY))) as MetaRecord | undefined)?.epoch;
  } catch (error) {
    console.warn("IndexedDB를 읽지 못해 사진 정보를 남기지 않아요", error);
    db.close();
    return null;
  }

  /** 세대가 같을 때만 `write`를 하는 쓰기 트랜잭션. 다르면 아무것도 쓰지 않고 거짓이다. */
  async function guarded(stores: string[], write: (tx: IDBTransaction, meta: MetaRecord) => void): Promise<boolean> {
    if (closed) return false;
    const tx = db.transaction(stores, "readwrite");
    const finished = done(tx);
    const meta = ((await request(tx.objectStore(STATE).get(META_KEY))) as MetaRecord | undefined) ?? {};
    if (meta.epoch !== epoch) {
      tx.abort();
      await finished.catch(() => {});
      return false;
    }
    write(tx, meta);
    await finished;
    return true;
  }

  return {
    async readMeta() {
      if (closed) return null;
      const meta = (await request(db.transaction(STATE, "readonly").objectStore(STATE).get(META_KEY))) as MetaRecord | undefined;
      if (meta?.token === undefined || meta.server === undefined || meta.fullAt === undefined || meta.version === undefined) return null;
      return { version: meta.version, server: meta.server, token: meta.token, fullAt: meta.fullAt };
    },
    async readLists() {
      if (closed) return null;
      return ((await request(db.transaction(STATE, "readonly").objectStore(STATE).get(LISTS_KEY))) as LibraryLists | undefined) ?? null;
    },
    save: (meta, lists) =>
      guarded([STATE], (tx, old) => {
        tx.objectStore(STATE).put({ ...meta, epoch: old.epoch }, META_KEY);
        tx.objectStore(STATE).put(lists, LISTS_KEY);
      }),
    saveToken: (token) =>
      guarded([STATE], (tx, old) => {
        if (old.token !== undefined) tx.objectStore(STATE).put({ ...old, token }, META_KEY);
      }),
    putThumbs: (entries) =>
      guarded([STATE, THUMBS], (tx) => {
        for (const entry of entries) tx.objectStore(THUMBS).put(entry);
      }),
    async evictThumbs(limit) {
      if (closed) return [];
      const keys: string[] = [];
      await guarded([STATE, THUMBS], (tx) => {
        // 가장 최근에 본 것부터 더해 가다 한도를 넘는 것부터 지운다.
        let total = 0;
        const cursorRequest = tx.objectStore(THUMBS).index("seen").openCursor(null, "prev");
        cursorRequest.onsuccess = () => {
          const cursor = cursorRequest.result;
          if (cursor === null) return;
          const entry = cursor.value as ThumbEntry;
          total += entry.bytes;
          if (total > limit) {
            keys.push(entry.key);
            cursor.delete();
          }
          cursor.continue();
        };
      });
      return keys;
    },
    async clear({ keepWriting = false } = {}) {
      // 로그아웃이면 이 탭의 늦은 쓰기도 막는다. 비운 뒤에는 다시 불러오거나 로그인 화면으로 간다.
      if (!keepWriting) closed = true;
      const next = crypto.randomUUID();
      const tx = db.transaction([STATE, THUMBS], "readwrite");
      tx.objectStore(STATE).clear();
      tx.objectStore(THUMBS).clear();
      tx.objectStore(STATE).put({ epoch: next } satisfies MetaRecord, META_KEY);
      await done(tx);
      if (keepWriting) epoch = next;
    },
  };
}

/**
 * 이 브라우저에 남긴 사진 정보를 모두 지운다. 로그아웃, 세션이 풀린 401, 로그인 화면을 띄울 때 부른다. 실패하면 던진다.
 * 저장소를 열지 못한 탭(`store`가 `null`)이면 DB를 통째로 지운다. 다른 탭이 붙잡고 있으면 기다리지 않고 실패로 본다.
 */
export async function forgetBrowserData(
  store: BrowserStore | null,
  clearThumbs: () => Promise<void>,
  factory: IDBFactory | undefined = globalThis.indexedDB,
): Promise<void> {
  if (store !== null) await store.clear();
  else if (factory !== undefined) await deleteDatabase(factory);
  await clearThumbs();
}

function deleteDatabase(factory: IDBFactory): Promise<void> {
  return new Promise((resolve, reject) => {
    const req = factory.deleteDatabase(DB_NAME);
    req.onsuccess = () => resolve();
    req.onerror = () => reject(req.error);
    req.onblocked = () => reject(new DOMException("다른 탭이 저장소를 붙잡고 있어요", "InvalidStateError"));
  });
}
