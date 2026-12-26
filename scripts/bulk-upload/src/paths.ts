/**
 * 경로 다루기. 실제 실행은 그 컴퓨터의 `path`를 쓰고, 시험은 맥에서도 `path.win32`를 넘겨 윈도우 경로를 그대로 본다.
 */
import path from "node:path";

export type PathApi = typeof path.posix | typeof path.win32;

export const hostPath: PathApi = path;

/**
 * 고른 맨 위 폴더를 절대 경로로 맞춘다. 윈도우의 긴 경로 표기(`\\?\D:\…`, `\\?\UNC\서버\공유\…`)는 보통 경로로 되돌린다.
 * Node는 파일을 열 때 긴 경로를 알아서 다시 붙이므로(`toNamespacedPath`) 여기서는 사람이 읽는 모양으로 둔다.
 */
export function normalizeRoot(p: PathApi, root: string): string {
  let given = root.trim();
  if (p === path.win32) {
    if (/^\\\\\?\\UNC\\/i.test(given)) given = `\\\\${given.slice(8)}`;
    else if (given.startsWith("\\\\?\\")) given = given.slice(4);
  }
  return p.resolve(given);
}

/** `inner`가 `outer`와 같거나 그 안에 있는지. 윈도우에서는 대소문자를 가리지 않는다(`path.win32.relative`). */
export function isInside(p: PathApi, outer: string, inner: string): boolean {
  const relative = p.relative(outer, inner);
  return relative === "" || (!relative.startsWith("..") && !p.isAbsolute(relative));
}
