/**
 * 원본 폴더를 읽는 유일한 길. 읽기만 할 수 있는 모양이라, 계획을 만드는 코드는 원본에 쓸 방법이 없다(AGENTS.md 0-4).
 * 실제 디스크(`diskSource`)와 시험용 가짜(`test/fakeSource.ts`)가 같은 모양을 따른다.
 */
import { constants } from "node:fs";
import { open, readdir, readlink, realpath, stat } from "node:fs/promises";
import type { PathApi } from "./paths.ts";

export type EntryType = "dir" | "file" | "link" | "other";
export type Entry = { name: string; type: EntryType };

export type Source = {
  list(dir: string): Promise<Entry[]>;
  stat(file: string): Promise<{ size: number; mtimeMs: number }>;
  /** 파일을 처음부터 끝까지 차례로 읽는다. */
  read(file: string, onChunk: (chunk: Uint8Array) => void): Promise<void>;
  /**
   * `list`가 "link"로 준 항목이 가리키는 곳. 진짜 링크(심볼릭 링크, 정션)면 경로, 아니면 `null`.
   * 윈도우는 OneDrive 클라우드 파일 같은 재분석 지점도 "link"로 주는데, 그런 것은 경로가 없다.
   * 링크 정보만 읽고 파일은 열지 않는다. 클라우드 파일을 열면 내려받기가 시작된다.
   */
  linkTarget(entry: string): Promise<string | null>;
};

/** 한 번에 읽는 크기. 몇 GB짜리 영상도 이만큼씩만 메모리에 올린다. */
const CHUNK_BYTES = 8 * 1024 * 1024;

export const diskSource: Source = {
  async list(dir) {
    const entries = await readdir(dir, { withFileTypes: true });
    // 바로 가기(심볼릭 링크, 윈도우의 junction)는 따라가지 않는다. 같은 사진을 두 번 세거나 고른 폴더 밖으로 나간다.
    return entries.map((entry) => ({
      name: entry.name,
      type: entry.isSymbolicLink() ? "link" : entry.isDirectory() ? "dir" : entry.isFile() ? "file" : "other",
    }));
  },
  async stat(file) {
    const { size, mtimeMs } = await stat(file);
    return { size, mtimeMs };
  },
  async read(file, onChunk) {
    // 읽기 전용으로만 연다. 다른 플래그를 받는 자리를 두지 않는다.
    const handle = await open(file, constants.O_RDONLY);
    try {
      const buffer = new Uint8Array(CHUNK_BYTES);
      for (;;) {
        const { bytesRead } = await handle.read(buffer, 0, CHUNK_BYTES, null);
        if (bytesRead === 0) return;
        onChunk(buffer.subarray(0, bytesRead));
      }
    } finally {
      await handle.close();
    }
  },
  async linkTarget(entry) {
    try {
      return await readlink(entry);
    } catch {
      return null;
    }
  },
};

/**
 * 파일을 처음부터 끝까지 읽는 흐름. R2로 보낼 때 쓴다(`r2.ts`). 몇 GB짜리 영상도 한 덩어리씩만 메모리에 올린다.
 * 읽기 전용으로만 연다. 다 읽거나 받는 쪽이 그만두면 닫고, 부른 쪽도 `close`로 닫는다(여러 번 불러도 된다).
 */
export async function readStream(file: string): Promise<{ body: ReadableStream<Uint8Array>; close(): Promise<void> }> {
  const handle = await open(file, constants.O_RDONLY);
  let closed = false;
  const close = async () => {
    if (closed) return;
    closed = true;
    await handle.close();
  };
  const body = new ReadableStream<Uint8Array>({
    async pull(controller) {
      // 받는 쪽이 덩어리를 붙잡고 있을 수 있어 덩어리마다 새 버퍼를 쓴다.
      const buffer = new Uint8Array(STREAM_CHUNK_BYTES);
      const { bytesRead } = await handle.read(buffer, 0, STREAM_CHUNK_BYTES, null);
      if (bytesRead === 0) {
        await close();
        controller.close();
      } else controller.enqueue(buffer.subarray(0, bytesRead));
    },
    cancel: close,
  });
  return { body, close };
}

/** 보낼 때 한 번에 읽는 크기. 동시에 여러 파일을 보내도 메모리를 적게 쓰게 해시 읽기보다 작게 둔다. */
const STREAM_CHUNK_BYTES = 1024 * 1024;

/** 고른 폴더를 훑을 수 있는지. 없거나 파일이면 훑기 전에 이유를 준다. */
export async function rootProblem(root: string): Promise<string | null> {
  try {
    return (await stat(root)).isDirectory() ? null : `폴더가 아니라 파일이에요: ${root}`;
  } catch {
    return `폴더를 찾지 못했어요: ${root}`;
  }
}

/** 링크를 모두 푼 실제 경로. 아직 없는 경로는 있는 가장 가까운 위 폴더까지 풀고 나머지를 붙인다. 하나도 없으면 `null`. */
export async function realPathOf(p: PathApi, target: string): Promise<string | null> {
  for (let existing = target; ; existing = p.dirname(existing)) {
    try {
      return p.join(await realpath(existing), p.relative(existing, target));
    } catch {
      if (p.dirname(existing) === existing) return null;
    }
  }
}
