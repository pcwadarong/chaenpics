/**
 * ZIP을 적는 두 곳.
 *
 * | 브라우저 | 적는 곳 | 메모리 |
 * | --- | --- | --- |
 * | 크롬, 엣지(`showSaveFilePicker`가 있음) | 고른 파일에 바로(`writableSink`) | 받는 조각 하나 |
 * | 사파리, 파이어폭스 | 정해진 크기까지 모아 한 묶음씩 내려받기(`memorySink`) | 묶음 하나 |
 *
 * 사파리에는 파일이나 폴더에 쓰는 API가 없어서, 2만 장을 한 파일로 만들려면 전부를 메모리에 모아야 한다. 그래서 묶음으로 나눈다.
 */
import type { Sink } from "./zip.ts";

/** 크롬의 저장 창이 준 파일에 바로 쓴다. 고쳐 쓰기와 잘라 내기는 브라우저가 디스크에서 한다. */
export function writableSink(stream: FileSystemWritableFileStream): Sink & { readonly size: number } {
  let size = 0;
  return {
    get size() {
      return size;
    },
    async write(bytes) {
      await stream.write({ type: "write", position: size, data: bytes as Uint8Array<ArrayBuffer> });
      size += bytes.length;
    },
    async overwrite(at, bytes) {
      if (at + bytes.length > size) throw new Error("쓴 범위 밖을 고치려고 했어요");
      await stream.write({ type: "write", position: at, data: bytes as Uint8Array<ArrayBuffer> });
    },
    async truncate(to) {
      await stream.write({ type: "truncate", size: to });
      size = to;
    },
    async seal() {},
  };
}

/**
 * 메모리에 모은다. 다 쓴 파일은 `seal`에서 `Blob` 하나로 합쳐 조각 배열을 놓는다.
 * 고쳐 쓰기는 ZIP 머리말에만 쓰므로, 그 머리말을 적은 조각과 자리와 길이가 같아야 한다.
 */
export function memorySink(): Sink & { readonly size: number; blob(type: string): Blob } {
  const sealed: Blob[] = [];
  let sealedSize = 0;
  let open: { at: number; bytes: Uint8Array }[] = [];
  let size = 0;
  return {
    get size() {
      return size;
    },
    async write(bytes) {
      open.push({ at: size, bytes });
      size += bytes.length;
    },
    async overwrite(at, bytes) {
      const index = open.findIndex((chunk) => chunk.at === at && chunk.bytes.length === bytes.length);
      if (index < 0) throw new Error("고쳐 쓸 머리말을 찾지 못했어요");
      open[index] = { at, bytes };
    },
    async truncate(to) {
      if (to < sealedSize) throw new Error("이미 합친 부분은 자를 수 없어요");
      open = open.flatMap((chunk) => {
        if (chunk.at >= to) return [];
        if (chunk.at + chunk.bytes.length <= to) return [chunk];
        return [{ at: chunk.at, bytes: chunk.bytes.subarray(0, to - chunk.at) }];
      });
      size = to;
    },
    async seal() {
      if (open.length === 0) return;
      sealed.push(new Blob(open.map((chunk) => chunk.bytes as Uint8Array<ArrayBuffer>)));
      sealedSize = size;
      open = [];
    },
    blob(type) {
      if (open.length > 0) throw new Error("합치지 않은 부분이 있어요");
      return new Blob(sealed, { type });
    },
  };
}
