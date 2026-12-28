import { describe, expect, it, vi } from "vitest";
import { ApiError } from "../api/client.ts";
import type { Photo } from "../api/types.ts";
import { mockLists } from "../testing/mockLibrary.ts";
import { type BrowserStore, CACHE_VERSION, type StoredMeta } from "./browserStore.ts";
import type { LibraryLists } from "./library.ts";
import { createLibrarySource, FULL_EVERY_MS } from "./librarySource.ts";

const SERVER = "http://localhost:5173|http://localhost:8787";
const NOW = Date.parse("2026-12-28T12:00:00Z");

const noChanges = (token: string) => ({
  token,
  photos: [],
  removed_photo_ids: [],
  days: [],
  photo_tags: [],
  memos: [],
  links: [],
  faces: [],
  similar: null,
  tags: null,
  folders: null,
  dismissed_suggestions: null,
});

/** 메모리에 두는 저장소. 세대 검사는 IndexedDB 쪽 일이라 여기서는 쓰고 지운 것만 적는다. */
function memoryStore(saved: { meta: StoredMeta; lists: LibraryLists } | null) {
  const state = { meta: saved?.meta ?? null, lists: saved?.lists ?? null, cleared: 0 };
  const store: BrowserStore = {
    readMeta: async () => state.meta,
    readLists: async () => state.lists,
    save: async (meta, lists) => {
      state.meta = meta;
      state.lists = lists;
      return true;
    },
    saveToken: async (token) => {
      if (state.meta !== null) state.meta = { ...state.meta, token };
      return true;
    },
    putThumbs: async () => true,
    evictThumbs: async () => [],
    clear: async () => {
      state.meta = null;
      state.lists = null;
      state.cleared += 1;
    },
  };
  return { store, state };
}

type Reply = unknown | ((path: string) => unknown);

/** 부른 순서대로 답한다. `Error`면 던진다. 부른 주소와 전체 받기를 차례로 적는다. */
function fakeServer(syncReplies: Reply[], fullLists: () => LibraryLists = mockLists) {
  const calls: string[] = [];
  const client = {
    getJson: async <T>(path: string): Promise<T> => {
      calls.push(path);
      const reply = syncReplies.shift();
      if (reply === undefined) throw new Error(`정해 두지 않은 요청 ${path}`);
      const value = typeof reply === "function" ? (reply as (path: string) => unknown)(path) : reply;
      if (value instanceof Error) throw value;
      return (await value) as T;
    },
  };
  const readLists = async () => {
    calls.push("full");
    return fullLists();
  };
  return { client, readLists, calls };
}

function source(
  server: ReturnType<typeof fakeServer>,
  store: BrowserStore | null,
  { now = () => NOW, discard = async () => {} }: { now?: () => number; discard?: () => Promise<void> } = {},
) {
  const changes: LibraryLists[] = [];
  const created = createLibrarySource({
    client: server.client,
    store,
    readLists: server.readLists,
    server: SERVER,
    discard,
    onChange: (lists) => changes.push(lists),
    now,
  });
  return { ...created, changes };
}

const savedMeta = (change: Partial<StoredMeta> = {}): StoredMeta => ({
  version: CACHE_VERSION,
  server: SERVER,
  token: "t1",
  fullAt: NOW - 60_000,
  ...change,
});

/** 기다리던 뒤의 일을 끝낸다. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

describe("처음 켤 때 남긴 것이 없으면", () => {
  it("토큰을 먼저 받고 전체를 받아 둘 다 남겨야 한다", async () => {
    const server = fakeServer([{ token: "t0" }]);
    const { store, state } = memoryStore(null);

    const lists = await source(server, store).start();

    expect(server.calls).toEqual(["/sync", "full"]);
    expect(lists).toEqual(mockLists());
    expect(state.meta).toEqual({ version: CACHE_VERSION, server: SERVER, token: "t0", fullAt: NOW });
    expect(state.lists).toEqual(lists);
  });

  it("저장소를 쓸 수 없어도 지금처럼 전체를 받아 그려야 한다", async () => {
    const server = fakeServer([{ token: "t0" }]);

    await expect(source(server, null).start()).resolves.toEqual(mockLists());
  });

  it("옛 서버라 /sync가 404면 토큰 없이 전체를 받고 남기지 않아야 한다", async () => {
    const server = fakeServer([new ApiError(404, "route_not_found", {})]);
    const { store, state } = memoryStore(null);

    await source(server, store).start();

    expect(server.calls).toEqual(["/sync", "full"]);
    expect(state.meta).toBeNull();
  });

  it("로그인하지 않았으면(401) 전체를 받지 않고 던져야 한다", async () => {
    const server = fakeServer([new ApiError(401, "unauthorized", {})]);

    await expect(source(server, memoryStore(null).store).start()).rejects.toMatchObject({ status: 401 });
    expect(server.calls).toEqual(["/sync"]);
  });
});

describe("남긴 목록이 있으면", () => {
  it("서버가 /sync에 답하기 전에는 남긴 목록을 돌려주지 않아야 한다", async () => {
    let answer: (value: unknown) => void = () => {};
    const server = fakeServer([new Promise((resolve) => (answer = resolve))]);
    const { store } = memoryStore({ meta: savedMeta(), lists: mockLists() });
    let shown = false;

    const started = source(server, store)
      .start()
      .then(() => {
        shown = true;
      });
    await settle();
    expect(shown).toBe(false);

    answer(noChanges("t2"));
    await started;
    expect(shown).toBe(true);
    expect(server.calls).toEqual(["/sync?since=t1"]);
  });

  it("세션이 풀렸으면(401) 남긴 목록을 돌려주지 않고 던져야 한다", async () => {
    const server = fakeServer([new ApiError(401, "unauthorized", {})]);
    const { store } = memoryStore({ meta: savedMeta(), lists: mockLists() });

    await expect(source(server, store).start()).rejects.toMatchObject({ status: 401 });
    expect(server.calls).toEqual(["/sync?since=t1"]);
  });

  it("바뀐 것만 넣어 그리고 새 토큰과 함께 남겨야 한다. 전체는 받지 않는다", async () => {
    const lists = mockLists();
    const photo = lists.photos[0] as Photo;
    const server = fakeServer([{ ...noChanges("t2"), photos: [{ ...photo, favorite: !photo.favorite, deleted_at: null }] }]);
    const { store, state } = memoryStore({ meta: savedMeta(), lists });

    const shown = await source(server, store).start();

    expect(server.calls).toEqual(["/sync?since=t1"]);
    expect(shown.photos.find(({ id }) => id === photo.id)?.favorite).toBe(!photo.favorite);
    expect(state.meta?.token).toBe("t2");
    expect(state.meta?.fullAt).toBe(NOW - 60_000);
    expect(state.lists).toEqual(shown);
  });

  it("바뀐 것이 없으면 토큰만 바꿔야 한다", async () => {
    const lists = mockLists();
    const server = fakeServer([noChanges("t2")]);
    const { store, state } = memoryStore({ meta: savedMeta(), lists });
    const save = vi.spyOn(store, "save");

    await source(server, store).start();

    expect(save).not.toHaveBeenCalled();
    expect(state.meta?.token).toBe("t2");
  });

  it.each(["history_replaced", "photo_rowid_reused", "모르는_이유"])(
    "full_required가 %s면 남긴 것을 버리고, 그리지 않고, 같이 온 토큰으로 전체를 받아야 한다",
    async (reason) => {
      const server = fakeServer([{ full_required: reason, token: "t9" }]);
      const { store, state } = memoryStore({ meta: savedMeta(), lists: { ...mockLists(), photos: [] } });
      const discard = vi.fn(async () => {});

      const shown = await source(server, store, { discard }).start();

      expect(discard).toHaveBeenCalledOnce();
      expect(server.calls).toEqual(["/sync?since=t1", "full"]);
      expect(shown).toEqual(mockLists());
      expect(state.meta?.token).toBe("t9");
    },
  );

  it("full_required가 too_many_changes면 남긴 목록을 먼저 그리고 뒤에서 전체를 받아 바꿔야 한다", async () => {
    const stale = { ...mockLists(), photos: [] };
    const server = fakeServer([{ full_required: "too_many_changes", token: "t9" }]);
    const { store, state } = memoryStore({ meta: savedMeta(), lists: stale });
    const made = source(server, store);

    const shown = await made.start();
    expect(shown).toEqual(stale);
    await settle();

    expect(server.calls).toEqual(["/sync?since=t1", "full"]);
    expect(made.changes).toEqual([mockLists()]);
    expect(state.meta?.token).toBe("t9");
  });

  it.each([
    ["404(옛 서버)", new ApiError(404, "route_not_found", {})],
    ["5xx", new ApiError(503, "unavailable", {})],
    ["풀 수 없는 답", { token: "t2", photos: "?" }],
  ])("/sync가 %s면 지금처럼 전체를 받아야 한다", async (_, reply) => {
    const server = fakeServer([reply, { token: "t5" }]);
    const { store } = memoryStore({ meta: savedMeta(), lists: { ...mockLists(), photos: [] } });

    const shown = await source(server, store).start();

    expect(server.calls).toEqual(["/sync?since=t1", "/sync", "full"]);
    expect(shown).toEqual(mockLists());
  });

  it("남긴 목록을 풀 수 없으면 답의 토큰으로 전체를 받아야 한다", async () => {
    const server = fakeServer([noChanges("t2")]);
    const { store } = memoryStore({ meta: savedMeta(), lists: { photos: "깨짐" } as unknown as LibraryLists });

    await expect(source(server, store).start()).resolves.toEqual(mockLists());
    expect(server.calls).toEqual(["/sync?since=t1", "full"]);
  });

  it.each([
    ["다른 서버", { server: "https://other.pages.dev|pages" }],
    ["다른 모양", { version: CACHE_VERSION + 1 }],
  ])("%s의 것이면 /sync를 보내지 않고 버린 뒤 전체를 받아야 한다", async (_, change) => {
    const server = fakeServer([{ token: "t0" }]);
    const { store } = memoryStore({ meta: savedMeta(change), lists: mockLists() });
    const discard = vi.fn(async () => {});

    await source(server, store, { discard }).start();

    expect(discard).toHaveBeenCalledOnce();
    expect(server.calls).toEqual(["/sync", "full"]);
  });

  it("마지막 전체 받기에서 24시간이 지났으면 그린 뒤 뒤에서 전체를 받아야 한다", async () => {
    const server = fakeServer([noChanges("t2")]);
    const { store, state } = memoryStore({ meta: savedMeta({ fullAt: NOW - FULL_EVERY_MS - 1 }), lists: mockLists() });
    const made = source(server, store);

    await made.start();
    await settle();

    expect(server.calls).toEqual(["/sync?since=t1", "full"]);
    expect(made.changes).toHaveLength(1);
    expect(state.meta?.fullAt).toBe(NOW);
  });
});

describe("뒤에서 맞추기", () => {
  async function started(replies: Reply[]) {
    const server = fakeServer([noChanges("t2"), ...replies]);
    const { store, state } = memoryStore({ meta: savedMeta(), lists: mockLists() });
    const made = source(server, store);
    await made.start();
    return { server, state, made };
  }

  it("바뀐 것이 있으면 넣고 알려야 한다. 없으면 알리지 않는다", async () => {
    const lists = mockLists();
    const photo = lists.photos[0] as Photo;
    const { made, state } = await started([noChanges("t3"), { ...noChanges("t4"), removed_photo_ids: [photo.id] }]);

    await made.refresh();
    expect(made.changes).toHaveLength(0);
    expect(state.meta?.token).toBe("t3");

    await made.refresh();
    expect(made.changes).toHaveLength(1);
    expect(made.changes[0]?.photos.some(({ id }) => id === photo.id)).toBe(false);
    expect(state.meta?.token).toBe("t4");
  });

  it("3번 잇달아 실패하면 전체를 받아야 한다", async () => {
    const down = new ApiError(503, "unavailable", {});
    const { made, server } = await started([down, down, down, { token: "t8" }]);

    await made.refresh();
    await made.refresh();
    expect(server.calls).not.toContain("full");
    await made.refresh();

    expect(server.calls.slice(-2)).toEqual(["/sync", "full"]);
    expect(made.changes).toHaveLength(1);
  });

  it("받는 동안 화면이 썼으면 그 답은 버리고 다시 받아야 한다", async () => {
    const lists = mockLists();
    const photo = lists.photos[0] as Photo;
    let made: Awaited<ReturnType<typeof started>>["made"] | null = null;
    // 첫 답은 쓰기 전의 값(사진이 아직 있음)이다. 그사이 화면이 그 사진을 휴지통으로 보냈다.
    const before = (path: string) => {
      made?.wrote({ trashed: [photo.id] });
      return { ...noChanges("t3"), photos: [{ ...photo, favorite: !photo.favorite, deleted_at: null }], path };
    };
    const after = { ...noChanges("t4"), photos: [{ ...photo, deleted_at: "2026-12-28T12:00:00Z" }] };
    const result = await started([before, after]);
    made = result.made;

    await made.refresh();
    await settle();

    expect(result.server.calls.slice(1)).toEqual(["/sync?since=t2", "/sync?since=t2"]);
    expect(made.changes).toHaveLength(1);
    expect(made.changes[0]?.photos.some(({ id }) => id === photo.id)).toBe(false);
  });

  it("401이면 아무것도 바꾸지 않아야 한다. 로그인 화면은 main.ts의 fetch가 띄운다", async () => {
    const { made, server } = await started([new ApiError(401, "unauthorized", {})]);

    await made.refresh();

    expect(server.calls).not.toContain("full");
    expect(made.changes).toHaveLength(0);
  });
});

describe("저장하는 동안 화면이 쓴 것", () => {
  /** `save`를 문으로 막을 수 있는 저장소. 1만 6천 장이면 저장이 수백 ms라 그사이 휴지통 답이 올 수 있다. */
  function gatedStore(lists: LibraryLists) {
    const { store } = memoryStore({ meta: savedMeta(), lists });
    const gate = { closed: false, open: () => {} };
    const save = store.save;
    store.save = async (meta, saved) => {
      if (gate.closed) await new Promise<void>((resolve) => (gate.open = resolve));
      return save(meta, saved);
    };
    return { store, gate };
  }

  it("맞춘 목록을 저장하는 중에 온 휴지통 답이 다른 기기의 변경을 덮지 않아야 한다", async () => {
    const lists = mockLists();
    const [moved, trashed] = lists.photos as [Photo, Photo];
    const server = fakeServer([
      noChanges("t2"),
      { ...noChanges("t3"), photos: [{ ...moved, folder_id: "moved-elsewhere", deleted_at: null }] },
      // 다음 맞추기에도 바뀐 것이 있어 이 목록을 화면에 다시 알린다. 거기에 옮긴 것과 휴지통이 둘 다 있어야 한다.
      { ...noChanges("t4"), tags: lists.tags },
    ]);
    const { store, gate } = gatedStore(lists);
    const made = source(server, store);
    await made.start();

    gate.closed = true;
    const refreshing = made.refresh();
    await settle();
    // 휴지통 답이 왔다. 화면은 아직 옮기기 전의 목록이지만 바뀐 사진만 알린다.
    made.wrote({ trashed: [trashed.id] });
    gate.closed = false;
    gate.open();
    await refreshing;
    await made.refresh();

    const shown = made.changes.at(-1) as LibraryLists;
    expect(shown.photos.find(({ id }) => id === moved.id)?.folder_id).toBe("moved-elsewhere");
    expect(shown.photos.some(({ id }) => id === trashed.id)).toBe(false);
  });

  it("맞춘 목록은 저장을 기다리기 전에 화면에 알려야 한다", async () => {
    const lists = mockLists();
    const moved = lists.photos[0] as Photo;
    const server = fakeServer([
      noChanges("t2"),
      { ...noChanges("t3"), photos: [{ ...moved, favorite: !moved.favorite, deleted_at: null }] },
    ]);
    const { store, gate } = gatedStore(lists);
    const made = source(server, store);
    await made.start();

    gate.closed = true;
    const refreshing = made.refresh();
    await settle();

    expect(made.changes).toHaveLength(1);
    gate.closed = false;
    gate.open();
    await refreshing;
  });

  it("뒤에서 전체를 받아 저장하는 중에 온 휴지통 답이 화면에 남아야 한다", async () => {
    const lists = mockLists();
    const trashed = lists.photos[0] as Photo;
    const server = fakeServer([{ full_required: "too_many_changes", token: "t9" }, noChanges("t10")]);
    const { store, gate } = gatedStore({ ...lists, photos: [] });
    const made = source(server, store);
    await made.start();

    gate.closed = true;
    await settle();
    made.wrote({ trashed: [trashed.id] });
    gate.closed = false;
    gate.open();
    await settle();
    await settle();

    expect(made.changes.at(-1)?.photos.some(({ id }) => id === trashed.id)).toBe(false);
  });
});
