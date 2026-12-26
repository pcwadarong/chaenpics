/**
 * 같은 사진(같은 SHA-256)이 컴퓨터의 여러 곳에 있을 때 어느 폴더에 넣을지. 서버는 같은 내용을 한 줄만 두고,
 * 사진은 폴더 하나에만 있어서 하나를 골라야 한다. 정하지 않으면 동시에 올리는 순서에 따라 폴더가 달라진다.
 *
 * 지금은 경로를 글자 순으로 놓아 첫 번째(docs의 설계 3절). 규칙이 바뀌면 이 함수만 바꾼다.
 */

export type Copy = {
  /** 고른 맨 위 폴더부터의 경로. 마지막이 파일 이름이다. 컴퓨터에 적힌 그대로다. */
  segments: readonly string[];
};

export function chooseHome<T extends Copy>(copies: readonly T[]): T {
  if (copies.length === 0) throw new Error("고를 사본이 없다");
  return [...copies].sort((a, b) => comparePaths(a.segments, b.segments))[0]!;
}

/**
 * 경로의 글자 순. 칸마다 NFC로 맞춘 뒤 UTF-16 단위로 비교해서, 컴퓨터의 언어 설정이나 자모가 풀린 이름에 따라 순서가 바뀌지 않는다.
 * 앞 칸이 같으면 짧은 경로(위쪽 폴더)가 먼저다.
 */
export function comparePaths(a: readonly string[], b: readonly string[]): number {
  for (let index = 0; index < Math.min(a.length, b.length); index++) {
    const left = a[index]!.normalize("NFC");
    const right = b[index]!.normalize("NFC");
    if (left !== right) return left < right ? -1 : 1;
  }
  return a.length - b.length;
}
