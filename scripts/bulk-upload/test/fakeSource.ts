/**
 * 메모리에 든 가짜 폴더. 윈도우 경로(`path.win32`)로 만들어 맥에서도 윈도우의 경로를 그대로 시험한다.
 * 실제 디스크처럼 읽기만 할 수 있다.
 */
import path from "node:path";
import type { Entry, Source } from "../src/source.ts";

export type FakeNode = Uint8Array | "dir" | "link" | { size: number; bytes?: Uint8Array };

export const ROOT = "D:\\사진";

/** JPEG 머리와 내용을 가르는 글자. 같은 `tag`면 같은 사진(같은 SHA-256)이다. */
export const jpeg = (tag: string) => new Uint8Array([0xff, 0xd8, 0xff, 0xe0, ...new TextEncoder().encode(tag)]);
export const heic = (tag: string) => new Uint8Array([0, 0, 0, 0x18, ...new TextEncoder().encode(`ftypheic${tag}`)]);
export const webm = () => new Uint8Array([0x1a, 0x45, 0xdf, 0xa3, 1, 2, 3, 4]);

/** `tree`의 열쇠는 `ROOT` 아래의 윈도우 경로다. 위 폴더는 알아서 만든다. */
export function fakeSource(tree: Record<string, FakeNode>, root = ROOT): Source {
  const p = path.win32;
  const nodes = new Map<string, FakeNode>([[root, "dir"]]);
  for (const [relative, node] of Object.entries(tree)) {
    const full = p.join(root, relative);
    nodes.set(full, node);
    for (let dir = p.dirname(full); dir !== root && !nodes.has(dir); dir = p.dirname(dir)) nodes.set(dir, "dir");
  }
  const bytesOf = (file: string) => {
    const node = nodes.get(file);
    if (node instanceof Uint8Array) return node;
    if (node !== undefined && typeof node === "object") return node.bytes ?? new Uint8Array(node.size);
    throw new Error(`없는 파일: ${file}`);
  };
  return {
    async list(dir) {
      if (nodes.get(dir) !== "dir") throw new Error(`없는 폴더: ${dir}`);
      const entries: Entry[] = [];
      for (const [full, node] of nodes) {
        if (full === root || p.dirname(full) !== dir) continue;
        entries.push({ name: p.basename(full), type: node === "dir" ? "dir" : node === "link" ? "link" : "file" });
      }
      return entries;
    },
    async stat(file) {
      const node = nodes.get(file);
      const size = node !== undefined && typeof node === "object" && !(node instanceof Uint8Array) ? node.size : bytesOf(file).length;
      return { size, mtimeMs: 0 };
    },
    async read(file, onChunk) {
      const bytes = bytesOf(file);
      // 두 조각으로 나눠 주어 조각을 이어 읽는 코드도 본다.
      onChunk(bytes.subarray(0, 3));
      onChunk(bytes.subarray(3));
    },
  };
}
