/**
 * 브라우저마다 ZIP을 내놓는 곳(`sinks.ts`의 표).
 *
 * - 크롬: 저장 창에서 고른 파일 하나에 바로 쓴다. 다 쓴 뒤 파일 크기가 쓴 바이트 수와 같은지 다시 본다
 *   (docs/PLAN.md "사본을 만들면 설정과 상관없이 다시 열어 봐요").
 * - 사파리: `PART_LIMIT`까지 메모리에 모아 한 묶음을 만들고, 사용자가 "받기"를 누르면 내려받게 한다.
 *   누를 때까지 다음 묶음을 만들지 않아 메모리에는 받는 중인 묶음과 만드는 묶음만 있다.
 */
import type { Destination } from "./exporter.ts";
import { memorySink, writableSink } from "./sinks.ts";

/**
 * 사파리에서 한 묶음의 크기. 받기를 누른 묶음은 다음 묶음을 넘길 때까지 놓지 않으므로 가장 많이 쥐는 양은 이것의 두 배쯤이다.
 * 크게 잡으면 누르는 횟수가 줄고 메모리가 는다. 2만 장(약 100GB)이면 100번쯤 눌러야 해서 전체 빼내기는 크롬을 권한다.
 */
export const PART_LIMIT = 1_000_000_000;

type SaveFilePicker = (options: {
  suggestedName: string;
  types: { description: string; accept: Record<string, string[]> }[];
}) => Promise<FileSystemFileHandle>;

/** 크롬과 엣지에만 있다. 사파리와 파이어폭스는 없다. */
export const savePicker = (): SaveFilePicker | null =>
  (globalThis as { showSaveFilePicker?: SaveFilePicker }).showSaveFilePicker?.bind(globalThis) ?? null;

/** 저장 창을 띄운다. 누른 직후(사용자의 동작 안)에 불러야 한다. 창을 닫으면 `null`. */
export async function pickZipFile(picker: SaveFilePicker, suggestedName: string): Promise<FileSystemFileHandle | null> {
  try {
    return await picker({ suggestedName, types: [{ description: "ZIP", accept: { "application/zip": [".zip"] } }] });
  } catch (error) {
    if (error instanceof DOMException && error.name === "AbortError") return null;
    throw error;
  }
}

export class SavedSizeError extends Error {
  constructor() {
    super("저장된 파일의 크기가 쓴 것과 달라요");
    this.name = "SavedSizeError";
  }
}

export function fileDestination(handle: FileSystemFileHandle): Destination {
  let stream: FileSystemWritableFileStream | null = null;
  return {
    partLimit: null,
    async open() {
      const opened = await handle.createWritable();
      stream = opened;
      const sink = writableSink(opened);
      return {
        sink,
        async close() {
          await opened.close();
          stream = null;
          if ((await handle.getFile()).size !== sink.size) throw new SavedSizeError();
        },
      };
    },
    async abort() {
      await stream?.abort();
      stream = null;
    },
  };
}

/** 묶음 하나가 다 됐다. 화면은 사용자가 받기를 누르면 `deliver`의 약속을 푼다. */
export type Delivery = (part: number, zip: Blob) => Promise<void>;

export function partsDestination(deliver: Delivery, limit = PART_LIMIT): Destination {
  return {
    partLimit: limit,
    async open(part) {
      const sink = memorySink();
      return { sink, close: () => deliver(part, sink.blob("application/zip")) };
    },
    async abort() {},
  };
}
