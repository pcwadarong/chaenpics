/**
 * 작은 썸네일 바이트를 이 브라우저에 남긴다(docs/CACHING.md 7절 "웹"). 새로고침해도 본 썸네일을 다시 받지 않는다.
 *
 * - 바이트는 Cache Storage에, 크기와 마지막으로 본 때는 IndexedDB의 색인(library/browserStore.ts)에 둔다.
 *   Cache Storage는 크기도 본 때도 알려주지 않아서 색인이 따로 있어야 오래 안 본 것부터 지울 수 있다.
 * - 키는 서버 주소와 원본의 sha256이다. 같은 id에 다른 사진이 오면(로컬 서버를 다시 채울 때) 키가 달라 옛 그림을 쓰지 않는다.
 * - 서명된 주소, 큰 썸네일, 원본은 남기지 않는다. 서명된 주소는 5분 동안 누구나 파일을 받을 수 있는 열쇠다.
 */
import type { BrowserStore, ThumbEntry } from "../library/browserStore.ts";

export const THUMB_CACHE = "chaenpics-thumbs-v1";

/** 남기는 바이트의 한도. 1만 6천 장의 작은 썸네일이 300MB 남짓이라(한 장 약 20KB, 어림) 자주 보는 것만 남는다. */
export const THUMB_LIMIT_BYTES = 200 * 1024 * 1024;

/** 이만큼 새로 넣을 때마다 한도를 넘는지 본다. 넣을 때마다 색인 전체를 훑지 않으려는 것이다. */
const EVICT_EVERY_BYTES = 8 * 1024 * 1024;

/** 본 때를 적는 것은 모아서 한 번에 한다. 그리드를 내리면 한 번에 수백 장을 본다. */
const TOUCH_DELAY_MS = 2_000;

export type ThumbKeep = {
  get(photoId: string, sha256: string): Promise<Blob | null>;
  put(photoId: string, sha256: string, blob: Blob): Promise<void>;
  /** 남긴 바이트를 모두 지우고 계속 쓴다. 색인은 `BrowserStore.clear`가 비운다. 다른 서버의 것을 버릴 때 쓴다. */
  empty(): Promise<void>;
};

/** 캐시 키. 실제로 부르는 주소가 아니고 서버 주소에 sha256을 붙인 이름이다. */
export const thumbKey = (photoId: string, sha256: string) =>
  `/api/photos/${encodeURIComponent(photoId)}/thumb_sm?sha256=${encodeURIComponent(sha256)}`;

/**
 * Cache Storage를 연다. 쓸 수 없으면(오래된 브라우저, 사생활 보호 창, 저장소 없음) `null`이고 지금처럼 메모리에만 둔다.
 * 캐시는 처음 한 번만 열어 들고 있는다. 로그아웃이 캐시를 지운 뒤 이 탭의 늦은 쓰기는 이름 없는 옛 캐시에 들어가고 다시 생기지 않는다.
 */
export async function openThumbKeep(
  maybeStore: BrowserStore | null,
  storage: CacheStorage | undefined = globalThis.caches,
  now: () => number = Date.now,
): Promise<ThumbKeep | null> {
  if (maybeStore === null || storage === undefined) return null;
  const store = maybeStore;
  let cache: Cache;
  try {
    cache = await storage.open(THUMB_CACHE);
  } catch (error) {
    console.warn("Cache Storage를 열지 못해 썸네일을 남기지 않아요", error);
    return null;
  }
  const touched = new Map<string, ThumbEntry>();
  let flushing = false;
  let addedSinceEvict = 0;
  let evicting = false;

  function touch(entry: ThumbEntry) {
    touched.set(entry.key, entry);
    if (flushing) return;
    flushing = true;
    setTimeout(flush, TOUCH_DELAY_MS);
  }

  async function flush() {
    flushing = false;
    const entries = [...touched.values()];
    touched.clear();
    if (entries.length === 0) return;
    try {
      if (!(await store.putThumbs(entries))) {
        // 그사이 로그아웃으로 비웠다. 넣은 바이트도 지운다.
        await Promise.all(entries.map((entry) => cache.delete(entry.key)));
      }
    } catch (error) {
      console.warn("썸네일 색인을 적지 못했어요", error);
    }
  }

  async function evict() {
    if (evicting) return;
    evicting = true;
    try {
      await flush();
      const keys = await store.evictThumbs(THUMB_LIMIT_BYTES);
      await Promise.all(keys.map((key) => cache.delete(key)));
    } catch (error) {
      console.warn("오래된 썸네일을 지우지 못했어요", error);
    } finally {
      evicting = false;
    }
  }

  // 켤 때 한 번 본다. 지난번에 한도 근처에서 닫았으면 여기서 줄어든다. 첫 화면을 그리는 동안은 미룬다.
  setTimeout(evict, 10_000);

  return {
    async get(photoId, sha256) {
      const key = thumbKey(photoId, sha256);
      try {
        const response = await cache.match(key);
        if (response === undefined) return null;
        const blob = new Blob([await response.arrayBuffer()], { type: "image/jpeg" });
        // 색인이 없는 것(색인을 적기 전에 닫힘)도 여기서 다시 적힌다.
        touch({ key, bytes: blob.size, seen: now() });
        return blob;
      } catch (error) {
        console.warn("남긴 썸네일을 읽지 못했어요", error);
        return null;
      }
    },
    async put(photoId, sha256, blob) {
      const key = thumbKey(photoId, sha256);
      try {
        await cache.put(key, new Response(blob, { headers: { "content-type": "image/jpeg" } }));
      } catch (error) {
        // 용량이 모자라면 남기지 못할 뿐 화면은 그대로다. 오래된 것을 지워 자리를 만든다.
        console.warn("썸네일을 남기지 못했어요", error);
        void evict();
        return;
      }
      touch({ key, bytes: blob.size, seen: now() });
      addedSinceEvict += blob.size;
      if (addedSinceEvict >= EVICT_EVERY_BYTES) {
        addedSinceEvict = 0;
        void evict();
      }
    },
    async empty() {
      touched.clear();
      for (const request of await cache.keys()) await cache.delete(request);
    },
  };
}

/** 남긴 썸네일 바이트를 모두 지운다. 색인은 `BrowserStore.clear`가 비운다. 실패하면 던진다. */
export async function clearThumbs(storage: CacheStorage | undefined = globalThis.caches): Promise<void> {
  if (storage === undefined) return;
  await storage.delete(THUMB_CACHE);
}
