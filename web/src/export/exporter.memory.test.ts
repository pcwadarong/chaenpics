/**
 * 큰 원본을 내보낼 때 메모리가 원본 크기만큼 늘지 않는지 본다. 가짜 원본은 조각마다 새로 만들어 흘려 주고 어디에도 모아 두지 않는다.
 * 크롬 경로(파일에 바로 쓰기)는 2.5GB 한 장을, 사파리 경로(묶음)는 묶음 한도와 받기를 기다리는 동안 쥐고 있는 양을 잰다.
 */
import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import type { LibraryLists } from "../library/library.ts";
import { mockLists } from "../testing/mockLibrary.ts";
import { type Destination, exportZip } from "./exporter.ts";
import { memorySink, writableSink } from "./sinks.ts";

const CHUNK = 1 << 20;

/** `index`번째 조각. 매번 새 버퍼라 fetch가 주는 조각과 같다. */
function chunkAt(seed: number, index: number, length: number): Uint8Array {
  const bytes = new Uint8Array(length);
  bytes.fill((seed * 31 + index) & 0xff);
  bytes[0] = index & 0xff;
  return bytes;
}

function* chunks(seed: number, size: number) {
  for (let at = 0, index = 0; at < size; at += CHUNK, index++) yield chunkAt(seed, index, Math.min(CHUNK, size - at));
}

function shaOf(seed: number, size: number): string {
  const hash = createHash("sha256");
  for (const chunk of chunks(seed, size)) hash.update(chunk);
  return hash.digest("hex");
}

/** 목데이터 첫 폴더에 큰 가짜 원본 `sizes.length`장만 둔다. */
function bigLists(sizes: number[]): LibraryLists {
  const lists = mockLists();
  const base = lists.photos[0];
  if (base === undefined) throw new Error("목데이터에 사진이 없어요");
  lists.photos = sizes.map((size, seed) => ({
    ...base,
    id: `big-${seed}`,
    sha256: shaOf(seed, size),
    bytes: size,
    r2_key: `originals/big-${seed}.mov`,
    taken_at_original: `2026-12-0${seed + 1}T00:00:00Z`,
  }));
  return lists;
}

const streamingFetch = (lists: LibraryLists) =>
  (async (input: RequestInfo | URL) => {
    const id = /\/photos\/([^/]+)\/original$/.exec(String(input))?.[1];
    const seed = lists.photos.findIndex((photo) => photo.id === id);
    const photo = lists.photos[seed];
    if (photo === undefined) return new Response("{}", { status: 404, headers: { "content-type": "application/json" } });
    const source = chunks(seed, photo.bytes);
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        const next = source.next();
        if (next.done) controller.close();
        else controller.enqueue(next.value);
      },
    });
    return new Response(body);
  }) as typeof fetch;

const megabytes = (bytes: number) => Math.round(bytes / 1_000_000);

describe("큰 원본의 메모리", () => {
  it("크롬 경로: 2.5GB 원본을 받아 써도 메모리가 원본 크기만큼 늘지 않는다", async () => {
    const size = 2_500_000_000;
    const lists = bigLists([size]);
    // 디스크에 쓰는 대신 크기만 세는 FileSystemWritableFileStream.
    let fileSize = 0;
    const stream = {
      async write(command: { type: string; position?: number; size?: number; data?: Uint8Array }) {
        if (command.type === "truncate") fileSize = command.size ?? 0;
        else fileSize = Math.max(fileSize, (command.position ?? 0) + (command.data?.length ?? 0));
      },
    } as unknown as FileSystemWritableFileStream;
    const sink = writableSink(stream);
    const destination: Destination = { partLimit: null, open: async () => ({ sink, close: async () => {} }), abort: async () => {} };

    const before = process.memoryUsage().rss;
    let peak = before;
    const result = await exportZip({
      scope: { kind: "all", seen: lists.photos },
      readLists: async () => lists,
      destination,
      original: { fetch: streamingFetch(lists) },
      onProgress: () => {
        peak = Math.max(peak, process.memoryUsage().rss);
      },
    });
    peak = Math.max(peak, process.memoryUsage().rss);
    expect(result.included).toHaveLength(1);
    expect(fileSize).toBeGreaterThan(size);
    console.info(`크롬 경로: 원본 ${megabytes(size)}MB, 늘어난 메모리 ${megabytes(peak - before)}MB`);
    expect(peak - before).toBeLessThan(300_000_000);
  }, 120_000);

  it("사파리 경로: 묶음은 한도를 넘지 않고, 쥐고 있는 것은 받기를 기다리는 묶음과 만드는 묶음뿐이다", async () => {
    const limit = 100_000_000;
    const sizes = [40_000_000, 40_000_000, 40_000_000, 150_000_000, 30_000_000];
    const lists = bigLists(sizes);
    const held: { size: number }[] = [];
    let peakHeld = 0;
    const partSizes: number[] = [];
    const destination: Destination = {
      partLimit: limit,
      async open() {
        const sink = memorySink();
        held.push(sink);
        return {
          sink,
          close: async () => {
            partSizes.push(sink.blob("application/zip").size);
            // 이 묶음을 넘기면 화면이 앞 묶음을 놓는다(exportPanel.ts). 이 묶음은 받는 중일 수 있어 다음 묶음을 넘길 때까지 쥐고 있다.
            if (held.length > 1) held.shift();
          },
        };
      },
      abort: async () => {},
    };
    await exportZip({
      scope: { kind: "all", seen: lists.photos },
      readLists: async () => lists,
      destination,
      original: { fetch: streamingFetch(lists) },
      onProgress: () => {
        peakHeld = Math.max(
          peakHeld,
          held.reduce((sum, sink) => sum + sink.size, 0),
        );
      },
    });
    // 40+40 / 40 / 150(한도보다 큰 한 장은 그 장만) / 30과 목록
    expect(partSizes.map((part) => Math.round(part / 10_000_000))).toEqual([8, 4, 15, 3]);
    // 가장 많이 쥔 때는 40MB 묶음을 받기를 기다리며 150MB 묶음을 만들 때다.
    console.info(`사파리 경로: 원본 ${megabytes(sizes.reduce((a, b) => a + b))}MB, 쥐고 있던 최대 ${megabytes(peakHeld)}MB`);
    expect(peakHeld).toBeLessThan(150_000_000 + limit + 1_000_000);
  }, 120_000);
});
