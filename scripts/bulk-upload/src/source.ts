/**
 * 원본 폴더를 읽는 유일한 길. 읽기만 할 수 있는 모양이라, 계획을 만드는 코드는 원본에 쓸 방법이 없다(AGENTS.md 0-4).
 * 실제 디스크(`diskSource`)와 시험용 가짜(`test/fakeSource.ts`)가 같은 모양을 따른다.
 */
import { constants } from "node:fs";
import { open, readdir, stat } from "node:fs/promises";

export type EntryType = "dir" | "file" | "link" | "other";
export type Entry = { name: string; type: EntryType };

export type Source = {
  list(dir: string): Promise<Entry[]>;
  stat(file: string): Promise<{ size: number; mtimeMs: number }>;
  /** 파일을 처음부터 끝까지 차례로 읽는다. */
  read(file: string, onChunk: (chunk: Uint8Array) => void): Promise<void>;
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
};
