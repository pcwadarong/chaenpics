import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import type { Photo } from "../api/types.ts";
import { buildLibrary, folderIdsUnder, type LibraryLists } from "../library/library.ts";
import { mockLists } from "../testing/mockLibrary.ts";
import { blobBytes, readZip, type ZipFile } from "../testing/readZip.ts";
import { type Destination, exportZip, FolderGoneError, type Progress, type Scope } from "./exporter.ts";
import { MANIFEST_NAME } from "./info.ts";
import { retryAfterMs, SessionError } from "./originals.ts";
import { memorySink } from "./sinks.ts";

/** 사진마다 다른 가짜 원본과 라이브 영상. 실제 사진은 쓰지 않는다(AGENTS.md 0-8). */
const contentOf = (id: string) => new TextEncoder().encode(`원본:${id}:`.repeat(40));
const videoOf = (id: string) => new TextEncoder().encode(`영상:${id}:`.repeat(30));
const sha = (bytes: Uint8Array) => createHash("sha256").update(bytes).digest("hex");
const liveKey = (bytes: Uint8Array) => `live/${sha(bytes)}.mov`;

/** 목데이터의 SHA-256과 크기, 영상 키는 지어낸 값이라(api/README.md "시드") 가짜 원본과 영상의 값으로 바꾼다. */
function lists(change: (lists: LibraryLists) => void = () => {}): LibraryLists {
  const value = mockLists();
  value.photos = value.photos.map((photo) => {
    const bytes = contentOf(photo.id);
    const live = photo.live_video_key == null ? {} : { live_video_key: liveKey(videoOf(photo.id)) };
    return { ...photo, sha256: sha(bytes), bytes: bytes.length, ...live };
  });
  change(value);
  return value;
}

/** `status` 0은 네트워크 오류, `cut`은 앞 절반만 주고 끊기. */
type Reply = { status: number; type?: string; bytes?: Uint8Array; cut?: boolean; retryAfter?: string };

/**
 * `/api/photos/:id/original`과 `/api/photos/:id/live_video`에 답하는 가짜 서버. 파일은 두 조각으로 나눠 준다.
 * `replies`의 키는 원본이면 사진 id, 영상이면 `<사진 id>/live_video`다.
 */
function fakeFetch(replies: Record<string, Reply[]> = {}) {
  const requested: string[] = [];
  const send = async (input: RequestInfo | URL) => {
    const url = String(input);
    requested.push(url);
    const [, encoded = "", file] = /^\/api\/photos\/([^/]+)\/(original|live_video)$/.exec(url) ?? [];
    const id = decodeURIComponent(encoded);
    const key = file === "live_video" ? `${id}/live_video` : id;
    const reply = replies[key]?.shift() ?? { status: 200, bytes: file === "live_video" ? videoOf(id) : contentOf(id) };
    if (reply.status === 0) throw new TypeError("Failed to fetch");
    if (reply.status !== 200)
      return new Response("<Error/>", {
        status: reply.status,
        headers: {
          "content-type": reply.type ?? "application/xml",
          ...(reply.retryAfter === undefined ? {} : { "retry-after": reply.retryAfter }),
        },
      });
    const bytes = reply.bytes ?? new Uint8Array();
    const half = Math.floor(bytes.length / 2);
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(bytes.slice(0, half));
        if (reply.cut === true) {
          controller.error(new TypeError("network error"));
          return;
        }
        controller.enqueue(bytes.slice(half));
        controller.close();
      },
    });
    return new Response(body, { status: 200 });
  };
  return { fetch: send as typeof fetch, requested };
}

/** 메모리에 묶음을 모으는 곳. 사파리와 같은 방식이다. */
function memoryDestination(partLimit: number | null = null) {
  const parts: Blob[] = [];
  let aborted = false;
  const destination: Destination = {
    partLimit,
    async open() {
      const sink = memorySink();
      return { sink, close: async () => void parts.push(sink.blob("application/zip")) };
    },
    async abort() {
      aborted = true;
    },
  };
  return { destination, parts, aborted: () => aborted };
}

async function run(
  scope: Scope,
  options: {
    lists?: LibraryLists;
    replies?: Record<string, Reply[]>;
    partLimit?: number;
    rateLimitDelays?: readonly number[];
    headers?: () => Record<string, string>;
  } = {},
) {
  const server = fakeFetch(options.replies);
  const output = memoryDestination(options.partLimit ?? null);
  const value = options.lists ?? lists();
  const progress: Progress[] = [];
  const result = await exportZip({
    scope,
    readLists: async () => value,
    destination: output.destination,
    original: { fetch: server.fetch, headers: options.headers },
    retryDelays: [0, 0],
    rateLimitDelays: options.rateLimitDelays ?? [0, 0, 0],
    now: () => new Date(2026, 11, 21, 10, 0, 0),
    onProgress: (each) => void progress.push(each),
  });
  const zips = await Promise.all(output.parts.map(async (part) => readZip(await blobBytes(part))));
  return { result, zips, files: zips.flat(), requested: server.requested, lists: value, progress };
}

const byName = (files: ZipFile[]) => new Map(files.map((file) => [file.name, file]));
const json = (file: ZipFile | undefined) => JSON.parse(new TextDecoder().decode(file?.bytes));

describe("전체 빼내기", () => {
  it("서버 목록의 모든 사진을 원본과 정보 JSON으로 담고, 장 수와 SHA-256이 서버와 같다", async () => {
    const server = lists();
    const { result, files } = await run({ kind: "all", seen: server.photos }, { lists: server });
    expect(result.total).toBe(server.photos.length);
    expect(result.included).toHaveLength(server.photos.length);
    expect(result.excluded).toEqual([]);

    const zip = byName(files);
    const list = json(zip.get(MANIFEST_NAME));
    expect(list.counts).toEqual({
      seen: server.photos.length,
      added: 0,
      server: server.photos.length,
      included: server.photos.length,
      excluded: 0,
      live_videos: { total: 2, included: 2, excluded: 0 },
    });
    // ZIP 안의 원본마다 실제 SHA-256을 다시 재서 서버 목록의 그 사진과 견준다.
    const serverSha = new Map(server.photos.map((photo) => [photo.id, photo.sha256]));
    for (const entry of list.photos) {
      const original = zip.get(entry.path);
      expect(original, entry.path).toBeDefined();
      expect(sha(original?.bytes ?? new Uint8Array())).toBe(serverSha.get(entry.id));
      expect(json(zip.get(entry.info_path)).id).toBe(entry.id);
    }
    expect(new Set(list.photos.map((entry: { id: string }) => entry.id))).toEqual(new Set(serverSha.keys()));
    // 원본, 사진마다 JSON 하나, 라이브 영상 두 개, 목록 하나.
    expect(files).toHaveLength(server.photos.length * 2 + 2 + 1);
  });

  it("폴더 구조대로 묶고, 사진 JSON에 날짜 수정, 태그, 메모, 링크, 롤 정보가 있다", async () => {
    const server = lists();
    const { files } = await run({ kind: "all", seen: server.photos }, { lists: server });
    const film = server.photos.find((photo) => photo.film_stock !== null && photo.roll_no !== null);
    if (film === undefined) throw new Error("목데이터에 필름 사진이 없어요");
    const list = json(byName(files).get(MANIFEST_NAME));
    const entry = list.photos.find((each: { id: string }) => each.id === film.id);
    const info = json(byName(files).get(entry.info_path));
    expect(entry.path.split("/").slice(0, -1)).toEqual(info.folder_path);
    expect(info).toMatchObject({ film_stock: film.film_stock, roll_no: film.roll_no, sha256: film.sha256 });

    const tagged = server.photoTags[0];
    const memo = server.memos.find((each) => each.target_kind === "photo");
    const link = server.links[0];
    if (tagged === undefined || memo === undefined || link === undefined) throw new Error("목데이터에 태그, 메모, 링크가 없어요");
    const infoOf = (id: string) => json(byName(files).get(`${list.photos.find((each: { id: string }) => each.id === id).path}.json`));
    expect(infoOf(tagged.photo_id).tags.map((tag: { id: string }) => tag.id)).toContain(tagged.tag_id);
    expect(infoOf(memo.target_id).memos.map((each: { body: string }) => each.body)).toContain(memo.body);
    expect(infoOf(link.photo_id).links.map((each: { url: string }) => each.url)).toContain(link.url);
    expect(list.day_memos.length).toBe(server.memos.filter((each) => each.target_kind === "day").length);
  });

  it("chaenpics.json에 쓰이지 않는 태그까지 태그 전체와 숨긴 인물 목록이 있다", async () => {
    const server = lists((each) => {
      each.tags.push({ id: "tag-안씀", kind: "mood", name: "안 쓴 태그", status: "temporary" });
      const person = each.tags.find((tag) => tag.kind === "person");
      if (person !== undefined) each.hidden.push({ kind: "hidden_person", target_id: person.id });
    });
    const { files } = await run({ kind: "all", seen: server.photos }, { lists: server });
    const list = json(byName(files).get(MANIFEST_NAME));
    expect(list.tags).toHaveLength(server.tags.length);
    expect(list.tags).toContainEqual(expect.objectContaining({ id: "tag-안씀", kind: "mood", status: "temporary" }));
    const person = server.tags.find((tag) => tag.kind === "person");
    expect(list.hidden).toEqual([{ kind: "hidden_person", target_id: person?.id, name: person?.name }]);
  });

  it("바꾼 날짜는 원본을 고치지 않고 JSON에만 적는다", async () => {
    const value = lists((each) => {
      const first = each.photos[0];
      if (first !== undefined) first.taken_at_override = "2026-01-02T03:04:00Z";
    });
    const first = value.photos[0] as Photo;
    const { files } = await run({ kind: "all", seen: value.photos }, { lists: value });
    const list = json(byName(files).get(MANIFEST_NAME));
    const entry = list.photos.find((each: { id: string }) => each.id === first.id);
    expect(byName(files).get(entry.path)?.bytes).toEqual(contentOf(first.id));
    expect(json(byName(files).get(entry.info_path))).toMatchObject({
      taken_at_original: first.taken_at_original,
      taken_at_override: "2026-01-02T03:04:00Z",
    });
  });

  it("편집한 사진은 원본 바이트 그대로 담고 편집은 JSON의 edit에 서버 글자 그대로 적는다(docs/PHOTO_EDIT.md 3절)", async () => {
    const editJson = '{"v":1,"turns":1,"color":{"warmth":40}}';
    // 웹이 모르는 버전도 고치지 않고 남긴다.
    const unknown = '{"v":2,"curve":[0,1]}';
    const value = lists((each) => {
      const [first, second, third] = each.photos;
      if (first !== undefined) first.edit_json = editJson;
      if (second !== undefined) Object.assign(second, { edit_json: unknown, edited_from_id: first?.id ?? null });
      if (third !== undefined) delete third.edit_json;
    });
    const [first, second, third] = value.photos as [Photo, Photo, Photo];
    const { files } = await run({ kind: "all", seen: value.photos }, { lists: value });
    const list = json(byName(files).get(MANIFEST_NAME));
    const infoOf = (photo: Photo) => {
      const entry = list.photos.find((each: { id: string }) => each.id === photo.id);
      expect(byName(files).get(entry.path)?.bytes).toEqual(contentOf(photo.id));
      return json(byName(files).get(entry.info_path));
    };
    expect(infoOf(first)).toMatchObject({ edit: editJson, edited_from_id: null });
    expect(infoOf(second)).toMatchObject({ edit: unknown, edited_from_id: first.id });
    expect(infoOf(third)).toMatchObject({ edit: null, edited_from_id: null });
  });
});

describe("맞지 않는 원본", () => {
  it("SHA-256이 다르거나 크기가 다른 원본은 넣지 않고 이유를 남기며, 앞뒤 사진은 그대로다", async () => {
    const server = lists();
    const [a, b, c] = server.photos as [Photo, Photo, Photo];
    const flipped = contentOf(b.id);
    flipped[0] = (flipped[0] ?? 0) ^ 1;
    const { result, files } = await run(
      { kind: "photos", photos: [a, b, c] },
      {
        lists: server,
        replies: {
          [b.id]: [{ status: 200, bytes: flipped }],
          [c.id]: [{ status: 200, bytes: new Uint8Array([...contentOf(c.id), 0]) }],
        },
      },
    );
    expect(new Map(result.excluded.map((each) => [each.photoId, each.reason]))).toEqual(
      new Map([
        [b.id, "damaged"],
        [c.id, "damaged"],
      ]),
    );
    expect(files.map((file) => sha(file.bytes))).toEqual([a.sha256]);
  });

  it("다른 사진의 원본이 오면 넣지 않는다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const { result, files } = await run(
      { kind: "photos", photos: [a, b] },
      { lists: server, replies: { [a.id]: [{ status: 200, bytes: contentOf(b.id) }] } },
    );
    expect(result.excluded).toEqual([{ photoId: a.id, fileName: a.file_name, reason: "damaged" }]);
    expect(files.map((file) => sha(file.bytes))).toEqual([b.sha256]);
  });

  it("서버가 사진이 없다고 하거나 R2에 파일이 없으면 이유를 나눠 남긴다", async () => {
    const server = lists();
    const [a, b, c] = server.photos as [Photo, Photo, Photo];
    const { result } = await run(
      { kind: "photos", photos: [a, b, c] },
      {
        lists: server,
        replies: {
          [a.id]: [{ status: 404, type: "application/json" }],
          [b.id]: [{ status: 404, type: "application/xml" }],
          [c.id]: [
            { status: 500, type: "text/plain" },
            { status: 500, type: "text/plain" },
            { status: 500, type: "text/plain" },
          ],
        },
      },
    );
    expect(new Map(result.excluded.map((each) => [each.photoId, each.reason]))).toEqual(
      new Map([
        [a.id, "photo_not_found"],
        [b.id, "file_missing"],
        [c.id, "failed"],
      ]),
    );
    expect(result.included).toEqual([]);
  });

  it("네트워크 오류, 받다 끊김, 5xx는 두 번까지 다시 받아 담는다", async () => {
    const server = lists();
    const [a, b, c] = server.photos as [Photo, Photo, Photo];
    const { result, files, requested } = await run(
      { kind: "photos", photos: [a, b, c] },
      {
        lists: server,
        replies: {
          [a.id]: [{ status: 0 }],
          [b.id]: [
            { status: 200, bytes: contentOf(b.id), cut: true },
            { status: 503, type: "text/plain" },
          ],
          [c.id]: [{ status: 0 }, { status: 0 }, { status: 0 }],
        },
      },
    );
    expect(result.included.map((each) => each.photo.id).toSorted()).toEqual([a.id, b.id].toSorted());
    expect(result.excluded).toEqual([{ photoId: c.id, fileName: c.file_name, reason: "failed" }]);
    expect(requested.filter((url) => url === `/api/photos/${c.id}/original`)).toHaveLength(3);
    expect(files.map((file) => sha(file.bytes)).toSorted()).toEqual([a.sha256, b.sha256].toSorted());
  });

  it("429는 네트워크 오류와 따로 세어 정한 횟수까지 다시 받고, 끝내 안 되면 이유를 남기고 뺀다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const busy: Reply = { status: 429, type: "application/json" };
    const { result, requested } = await run(
      { kind: "photos", photos: [a, b] },
      {
        lists: server,
        // a: 429 세 번 뒤에 네트워크 오류 두 번. 두 횟수를 섞어 세면 빠진다.
        replies: { [a.id]: [busy, busy, busy, { status: 0 }, { status: 0 }], [b.id]: [busy, busy, busy, busy] },
      },
    );
    expect(result.included.map((each) => each.photo.id)).toEqual([a.id]);
    expect(result.excluded).toEqual([{ photoId: b.id, fileName: b.file_name, reason: "failed" }]);
    expect(requested.filter((url) => url.includes(`/${a.id}/`))).toHaveLength(6);
    expect(requested.filter((url) => url.includes(`/${b.id}/`))).toHaveLength(4);
  });

  it("429의 Retry-After가 정한 간격보다 길면 그만큼 기다렸다 다시 받는다", async () => {
    const server = lists();
    const [a] = server.photos as [Photo];
    const started = Date.now();
    const { result } = await run(
      { kind: "photos", photos: [a] },
      { lists: server, replies: { [a.id]: [{ status: 429, retryAfter: "1" }] }, rateLimitDelays: [0] },
    );
    expect(Date.now() - started).toBeGreaterThanOrEqual(950);
    expect(result.included.map((each) => each.photo.id)).toEqual([a.id]);
  });

  it("Retry-After는 초 수와 HTTP 날짜를 읽고, 읽지 못하면 null이다", () => {
    const now = Date.UTC(2026, 11, 22, 0, 0, 0);
    expect(retryAfterMs("120", now)).toBe(120_000);
    expect(retryAfterMs("Tue, 22 Dec 2026 00:00:30 GMT", now)).toBe(30_000);
    expect(retryAfterMs("Mon, 21 Dec 2026 00:00:00 GMT", now)).toBe(0);
    expect(retryAfterMs("곧", now)).toBeNull();
    expect(retryAfterMs(null, now)).toBeNull();
  });

  it("로그인 헤더를 만들지 못하면 사진마다 빼지 않고 내보내기 전체를 멈춘다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const output = memoryDestination();
    const fake = fakeFetch();
    const promise = exportZip({
      scope: { kind: "photos", photos: [a, b] },
      readLists: async () => server,
      destination: output.destination,
      original: {
        fetch: fake.fetch,
        headers: () => {
          throw new Error("세션 없음");
        },
      },
      retryDelays: [0, 0],
    });
    await expect(promise).rejects.toBeInstanceOf(SessionError);
    expect(fake.requested).toEqual([]);
    expect(output.aborted()).toBe(true);
    expect(output.parts).toEqual([]);
  });

  it("서버가 401로 답하면 다시 받지 않고 내보내기 전체를 멈춘다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const output = memoryDestination(1);
    const fake = fakeFetch({ [b.id]: [{ status: 401, type: "application/json" }] });
    const promise = exportZip({
      scope: { kind: "photos", photos: [a, b] },
      readLists: async () => server,
      destination: output.destination,
      original: { fetch: fake.fetch },
      retryDelays: [0, 0],
    });
    await expect(promise).rejects.toBeInstanceOf(SessionError);
    expect(fake.requested.filter((url) => url.includes(`/${b.id}/`))).toHaveLength(1);
    expect(output.aborted()).toBe(true);
  });

  it("SHA-256이 다른 원본은 다시 받지 않는다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const { requested } = await run(
      { kind: "photos", photos: [a] },
      { lists: server, replies: { [a.id]: [{ status: 200, bytes: contentOf(b.id) }] } },
    );
    expect(requested).toEqual([`/api/photos/${a.id}/original`]);
  });

  it("주소가 만료되면 서버 주소부터 한 번 더 받는다", async () => {
    const server = lists();
    const [a] = server.photos as [Photo];
    const { result, requested } = await run({ kind: "photos", photos: [a] }, { lists: server, replies: { [a.id]: [{ status: 403 }] } });
    expect(result.included.map((each) => each.photo.id)).toEqual([a.id]);
    expect(requested).toEqual([`/api/photos/${a.id}/original`, `/api/photos/${a.id}/original`]);
  });

  it("내보내기 전에 휴지통으로 간 사진은 받지 않고 알린다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const fresh = lists((each) => {
      each.photos = each.photos.filter((photo) => photo.id !== b.id);
    });
    const { result, requested } = await run({ kind: "photos", photos: [a, b] }, { lists: fresh });
    expect(result.total).toBe(2);
    expect(result.excluded).toEqual([{ photoId: b.id, fileName: b.file_name, reason: "gone" }]);
    expect(requested).toEqual([`/api/photos/${a.id}/original`]);
  });

  it("받은 원본이 모두 맞지 않으면 빈 ZIP을 넘기지 않는다", async () => {
    const server = lists();
    const [a, b] = server.photos as [Photo, Photo];
    const { result, zips } = await run(
      { kind: "photos", photos: [a, b] },
      { lists: server, replies: { [a.id]: [{ status: 200, bytes: contentOf(b.id) }], [b.id]: [{ status: 200, bytes: contentOf(a.id) }] } },
    );
    expect(result.parts).toBe(0);
    expect(result.excluded.map((each) => each.reason)).toEqual(["damaged", "damaged"]);
    expect(zips).toEqual([]);
  });

  it("고른 사진이 모두 없어졌으면 ZIP을 만들지 않는다", async () => {
    const output = memoryDestination();
    const result = await exportZip({
      scope: { kind: "photos", photos: [{ id: "photo-없음", file_name: "x.jpg" }] },
      readLists: async () => lists(),
      destination: output.destination,
    });
    expect(result.parts).toBe(0);
    expect(output.parts).toEqual([]);
    expect(output.aborted()).toBe(true);
  });
});

describe("시트를 연 뒤 바뀐 목록", () => {
  it("전체 빼내기: 그사이 휴지통으로 간 사진은 이유와 함께 결과와 chaenpics.json에 남는다", async () => {
    const seen = lists();
    const [gone] = seen.photos as [Photo];
    const fresh = lists((each) => {
      each.photos = each.photos.filter((photo) => photo.id !== gone.id);
    });
    const { result, files } = await run({ kind: "all", seen: seen.photos }, { lists: fresh });
    expect(result.total).toBe(seen.photos.length);
    expect(result.excluded).toEqual([{ photoId: gone.id, fileName: gone.file_name, reason: "gone" }]);
    const list = json(byName(files).get(MANIFEST_NAME));
    expect(list.counts).toEqual({
      seen: seen.photos.length,
      added: 0,
      server: fresh.photos.length,
      included: fresh.photos.length,
      excluded: 1,
      live_videos: expect.objectContaining({ excluded: 0 }),
    });
    expect(list.excluded).toEqual([expect.objectContaining({ id: gone.id, reason: "gone" })]);
  });

  it("폴더: 휴지통으로 간 사진은 gone, 다른 폴더로 옮겨진 사진은 moved로 남고, 새로 들어온 사진은 담고 센다", async () => {
    const server = lists();
    const library = buildLibrary(server);
    const parent = server.folders.find((each) => server.folders.some((child) => child.parent_id === each.id));
    const outside = server.folders.find((each) => !folderIdsUnder(library, parent?.id ?? "").has(each.id));
    if (parent === undefined || outside === undefined) throw new Error("목데이터에 폴더가 모자라요");
    const under = folderIdsUnder(library, parent.id);
    const seen = server.photos.filter((photo) => under.has(photo.folder_id));
    const [trashed, moved] = seen as [Photo, Photo];
    const newcomer = server.photos.find((photo) => !under.has(photo.folder_id)) as Photo;
    const fresh = lists((each) => {
      each.photos = each.photos
        .filter((photo) => photo.id !== trashed.id)
        .map((photo) =>
          photo.id === moved.id
            ? { ...photo, folder_id: outside.id }
            : photo.id === newcomer.id
              ? { ...photo, folder_id: parent.id }
              : photo,
        );
    });
    const { result } = await run({ kind: "folder", folderId: parent.id, seen }, { lists: fresh });
    expect(new Map(result.excluded.map((each) => [each.photoId, each.reason]))).toEqual(
      new Map([
        [trashed.id, "gone"],
        [moved.id, "moved"],
      ]),
    );
    expect(result.included.map((each) => each.photo.id)).toContain(newcomer.id);
    expect(result.added).toBe(1);
    expect(result.total).toBe(result.included.length + result.excluded.length);
  });
});

describe("폴더와 묶음", () => {
  it("폴더를 고르면 하위 폴더의 사진까지 담고, 정보 JSON은 넣지 않는다", async () => {
    const server = lists();
    const parent = server.folders.find((each) => server.folders.some((child) => child.parent_id === each.id));
    if (parent === undefined) throw new Error("목데이터에 하위 폴더가 없어요");
    const under = folderIdsUnder(buildLibrary(server), parent.id);
    const { result, files } = await run(
      { kind: "folder", folderId: parent.id, seen: server.photos.filter((photo) => under.has(photo.folder_id)) },
      { lists: server },
    );
    const expected = server.photos.filter((photo) => under.has(photo.folder_id));
    expect(result.included.map((each) => each.photo.id).toSorted()).toEqual(expected.map((photo) => photo.id).toSorted());
    expect(files.every((file) => !file.name.endsWith(".json"))).toBe(true);
    expect(files.every((file) => file.name.startsWith(`${parent.name}/`))).toBe(true);
  });

  it("없어진 폴더는 시작하지 않는다", async () => {
    await expect(run({ kind: "folder", folderId: "folder-없음", seen: [] })).rejects.toBeInstanceOf(FolderGoneError);
  });

  it("묶음 한도를 넘으면 나눠 담고, 묶음끼리 이름이 겹치지 않으며 목록은 마지막 묶음에 있다", async () => {
    const limit = 5_000;
    const server = lists();
    const { result, zips } = await run({ kind: "all", seen: server.photos }, { lists: server, partLimit: limit });
    expect(result.parts).toBeGreaterThan(1);
    expect(zips).toHaveLength(result.parts);
    const names = zips.flat().map((file) => file.name.toLowerCase());
    expect(new Set(names).size).toBe(names.length);
    expect(zips.at(-1)?.some((file) => file.name === MANIFEST_NAME)).toBe(true);
    const list = json(zips.at(-1)?.find((file) => file.name === MANIFEST_NAME));
    for (const entry of list.photos) expect(zips[entry.part - 1]?.some((file) => file.name === entry.path)).toBe(true);
    expect(list.photos).toHaveLength(server.photos.length);
  });

  it("취소하면 만들던 묶음을 버린다", async () => {
    const controller = new AbortController();
    const output = memoryDestination();
    const server = fakeFetch();
    const promise = exportZip({
      scope: { kind: "all", seen: lists().photos },
      readLists: async () => lists(),
      destination: output.destination,
      original: { fetch: server.fetch },
      signal: controller.signal,
      onProgress: ({ done }) => {
        if (done === 2) controller.abort();
      },
    });
    await expect(promise).rejects.toThrow();
    expect(output.aborted()).toBe(true);
    expect(output.parts).toEqual([]);
  });

  it("다시 받기를 기다리는 동안 취소해도 바로 멈춘다", async () => {
    const controller = new AbortController();
    const output = memoryDestination();
    const [a] = lists().photos as [Photo];
    const server = fakeFetch({ [a.id]: [{ status: 0 }] });
    const started = Date.now();
    const promise = exportZip({
      scope: { kind: "photos", photos: [a] },
      readLists: async () => lists(),
      destination: output.destination,
      original: {
        fetch: (async (input: RequestInfo | URL) => {
          try {
            return await server.fetch(input);
          } finally {
            setTimeout(() => controller.abort(), 0);
          }
        }) as typeof fetch,
      },
      retryDelays: [60_000],
      signal: controller.signal,
    });
    await expect(promise).rejects.toThrow();
    expect(Date.now() - started).toBeLessThan(1_000);
    expect(server.requested).toHaveLength(1);
    expect(output.aborted()).toBe(true);
  });

  it("디스크 쓰기 실패는 다시 받지 않고 내보내기를 멈춘다", async () => {
    const output = memoryDestination();
    const [a, b] = lists().photos as [Photo, Photo];
    const server = fakeFetch();
    const destination: Destination = {
      ...output.destination,
      async open(part) {
        const opened = await output.destination.open(part);
        let writes = 0;
        const write = opened.sink.write.bind(opened.sink);
        opened.sink.write = async (bytes) => {
          writes += 1;
          if (writes === 2) throw new DOMException("disk full", "QuotaExceededError");
          await write(bytes);
        };
        return opened;
      },
    };
    const promise = exportZip({
      scope: { kind: "photos", photos: [a, b] },
      readLists: async () => lists(),
      destination,
      original: { fetch: server.fetch },
      retryDelays: [0, 0],
    });
    await expect(promise).rejects.toThrow("disk full");
    expect(server.requested).toEqual([`/api/photos/${a.id}/original`]);
    expect(output.aborted()).toBe(true);
  });
});

describe("라이브 포토의 영상", () => {
  const livePhotos = (server: LibraryLists) => server.photos.filter((photo) => photo.live_video_key != null);
  const stem = (path: string) => path.slice(0, path.lastIndexOf("."));
  const videoUrl = (photo: Photo) => `/api/photos/${photo.id}/live_video`;
  /** `from`을 본떠 id만 다른 사진. 원본과 영상도 그 id의 가짜 파일이다. */
  const copyOf = (from: Photo, id: string, change: Partial<Photo> = {}): Photo => {
    const bytes = contentOf(id);
    return { ...from, id, sha256: sha(bytes), bytes: bytes.length, live_video_key: liveKey(videoOf(id)), ...change };
  };

  it("사진과 같은 폴더에 같은 이름의 .mov로 받은 바이트 그대로 넣고, 결과와 목록에 따로 센다", async () => {
    const server = lists();
    const live = livePhotos(server);
    expect(live.length).toBeGreaterThan(1);
    const { result, files, progress } = await run({ kind: "all", seen: server.photos }, { lists: server });
    const zip = byName(files);
    const list = json(zip.get(MANIFEST_NAME));
    expect(result.live.total).toBe(live.length);
    expect(result.live.included).toHaveLength(live.length);
    expect(result.live.excluded).toEqual([]);
    expect(list.counts.live_videos).toEqual({ total: live.length, included: live.length, excluded: 0 });
    expect(list.excluded_live_videos).toEqual([]);
    for (const photo of live) {
      const entry = list.photos.find((each: { id: string }) => each.id === photo.id);
      expect(entry.live_video.path).toBe(`${stem(entry.path)}.mov`);
      const video = zip.get(entry.live_video.path);
      // 받은 바이트 그대로이고, 다시 잰 SHA-256이 서버의 영상 키와 같다.
      expect(video?.bytes).toEqual(videoOf(photo.id));
      expect(liveKey(video?.bytes ?? new Uint8Array())).toBe(photo.live_video_key);
      expect(entry.live_video).toEqual({
        path: entry.live_video.path,
        sha256: sha(videoOf(photo.id)),
        bytes: videoOf(photo.id).length,
        part: 1,
      });
      expect(json(zip.get(entry.info_path)).live_video).toEqual({
        path: entry.live_video.path,
        sha256: entry.live_video.sha256,
        bytes: entry.live_video.bytes,
      });
    }
    // 원본, 사진마다 JSON 하나, 라이브 영상, 목록 하나.
    expect(files).toHaveLength(server.photos.length * 2 + live.length + 1);
    expect(progress.at(-1)).toMatchObject({ done: server.photos.length, videos: live.length, videoTotal: live.length });
  });

  it("라이브가 아닌 사진은 영상을 묻지 않고 .mov도 만들지 않는다", async () => {
    const server = lists();
    const plain = server.photos.find((photo) => photo.live_video_key == null && photo.kind === "photo");
    if (plain === undefined) throw new Error("목데이터에 보통 사진이 없어요");
    const { result, files, requested } = await run({ kind: "photos", photos: [plain] }, { lists: server });
    expect(requested).toEqual([`/api/photos/${plain.id}/original`]);
    expect(files.map((file) => file.name)).toEqual([result.included[0]?.path]);
    expect(result.live).toEqual({ total: 0, included: [], excluded: [] });
  });

  it("이름이 겹치면 영상에도 사진과 같은 번호를 붙이고, 다른 사진의 이름과도 겹치지 않는다", async () => {
    let picked: Photo[] = [];
    const server = lists((value) => {
      const [live] = value.photos.filter((photo) => photo.live_video_key != null);
      if (live === undefined) throw new Error("목데이터에 라이브 포토가 없어요");
      // 같은 폴더, 같은 시각의 라이브 포토 두 장과 동영상 한 개(.mov). 순서는 id 순이라 동영상이 가운데다.
      const twin = copyOf(live, "live-a");
      const movie = copyOf(live, "live-b-movie", { kind: "video", r2_key: "originals/movie.mov", live_video_key: null });
      const other = copyOf(live, "live-c");
      value.photos.push(twin, movie, other);
      picked = [twin, movie, other];
    });
    const { result, files } = await run({ kind: "all", seen: server.photos }, { lists: server });
    const pathOf = new Map(result.included.map(({ photo, path }) => [photo.id, path]));
    const videoOfPhoto = new Map(result.live.included.map(({ photoId, path }) => [photoId, path]));
    const [twin, movie, other] = picked.map((photo) => pathOf.get(photo.id) ?? "");
    const base = stem(twin ?? "");
    expect(twin?.endsWith(".heic") || twin?.endsWith(".jpg")).toBe(true);
    expect(videoOfPhoto.get("live-a")).toBe(`${base}.mov`);
    expect(movie).toBe(`${base}_2.mov`);
    expect(other).toBe(`${base}_3${twin?.slice(twin.lastIndexOf("."))}`);
    expect(videoOfPhoto.get("live-c")).toBe(`${base}_3.mov`);
    // ZIP 안의 이름은 모두 다르다(대소문자도 구분하지 않고).
    const names = files.map((file) => file.name.toLowerCase());
    expect(new Set(names).size).toBe(names.length);
  });

  it("영상 하나를 받지 못하면 사진은 담고, 영상은 받지 못한 사진처럼 이유와 함께 알린다", async () => {
    const server = lists();
    const [a, b] = livePhotos(server);
    if (a === undefined || b === undefined) throw new Error("목데이터에 라이브 포토가 두 장 있어야 해요");
    const { result, files, requested } = await run(
      { kind: "all", seen: server.photos },
      { lists: server, replies: { [`${a.id}/live_video`]: [{ status: 500 }, { status: 0 }, { status: 503 }] } },
    );
    expect(result.included).toHaveLength(server.photos.length);
    expect(result.excluded).toEqual([]);
    expect(result.live.excluded).toEqual([{ photoId: a.id, fileName: a.file_name, reason: "failed" }]);
    expect(result.live.included.map((video) => video.photoId)).toEqual([b.id]);
    // 다시 받기는 원본과 같은 횟수(두 번)까지다.
    expect(requested.filter((url) => url === videoUrl(a))).toHaveLength(3);

    const zip = byName(files);
    const list = json(zip.get(MANIFEST_NAME));
    const path = result.included.find((each) => each.photo.id === a.id)?.path ?? "";
    expect(zip.has(`${stem(path)}.mov`)).toBe(false);
    expect(json(zip.get(`${path}.json`)).live_video).toBeNull();
    expect(list.counts.live_videos).toEqual({ total: 2, included: 1, excluded: 1 });
    expect(list.excluded_live_videos).toEqual([
      { id: a.id, file_name: a.file_name, reason: "failed", reason_text: "라이브 영상을 받지 못했어요" },
    ]);
  });

  it("서버에 영상 파일이 없거나 다른 영상이 오면 다시 받지 않고 이유를 나눠 남긴다", async () => {
    const server = lists();
    const [a, b] = livePhotos(server);
    if (a === undefined || b === undefined) throw new Error("목데이터에 라이브 포토가 두 장 있어야 해요");
    const { result, files, requested } = await run(
      { kind: "photos", photos: [a, b] },
      {
        lists: server,
        replies: { [`${a.id}/live_video`]: [{ status: 404 }], [`${b.id}/live_video`]: [{ status: 200, bytes: videoOf(a.id) }] },
      },
    );
    expect(result.included).toHaveLength(2);
    expect(result.live.excluded).toEqual([
      { photoId: a.id, fileName: a.file_name, reason: "file_missing" },
      { photoId: b.id, fileName: b.file_name, reason: "damaged" },
    ]);
    expect(requested.filter((url) => url.endsWith("/live_video"))).toEqual([videoUrl(a), videoUrl(b)]);
    expect(files.filter((file) => file.name.endsWith(".mov"))).toEqual([]);
  });

  it("영상을 받다 끊기면 다시 받아 온전한 영상을 넣는다", async () => {
    const server = lists();
    const [a] = livePhotos(server);
    if (a === undefined) throw new Error("목데이터에 라이브 포토가 없어요");
    const { result, files } = await run(
      { kind: "photos", photos: [a] },
      { lists: server, replies: { [`${a.id}/live_video`]: [{ status: 200, bytes: videoOf(a.id), cut: true }] } },
    );
    expect(result.live.excluded).toEqual([]);
    const video = files.find((file) => file.name.endsWith(".mov"));
    expect(video?.bytes).toEqual(videoOf(a.id));
  });

  it("사진을 넣지 못하면 영상도 넣지 않고 사진 때문이라고 알린다", async () => {
    const server = lists();
    const [a] = livePhotos(server);
    if (a === undefined) throw new Error("목데이터에 라이브 포토가 없어요");
    const { result, parts } = await run(
      { kind: "photos", photos: [a] },
      { lists: server, replies: { [a.id]: [{ status: 200, bytes: contentOf("other") }] } },
    ).then((value) => ({ ...value, parts: value.zips.length }));
    expect(result.excluded).toEqual([{ photoId: a.id, fileName: a.file_name, reason: "damaged" }]);
    expect(result.live.excluded).toEqual([{ photoId: a.id, fileName: a.file_name, reason: "photo_excluded" }]);
    expect(parts).toBe(0);
  });

  it("묶음으로 나눌 때 사진과 영상을 같은 묶음에 둔다", async () => {
    const server = lists();
    const [a, b] = livePhotos(server);
    if (a === undefined || b === undefined) throw new Error("목데이터에 라이브 포토가 두 장 있어야 해요");
    // 사진 두 장과 첫 영상, 머리말까지는 들어가고 둘째 영상(약 500바이트)은 넘치는 한도. 사진 크기만 보면 한 묶음에 넣는다.
    const limit = a.bytes + videoOf(a.id).length + b.bytes + 400;
    const { result, zips } = await run({ kind: "photos", photos: [a, b] }, { lists: server, partLimit: limit });
    expect(zips).toHaveLength(2);
    for (const [index, zip] of zips.entries()) {
      const names = zip.map((file) => file.name);
      expect(names).toHaveLength(2);
      expect(stem(names[0] ?? "")).toBe(stem(names[1] ?? ""));
      expect(result.live.included[index]?.part).toBe(index + 1);
    }
  });
});
