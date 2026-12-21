import { createMD5, createSHA256 } from "hash-wasm";

/**
 * 한 번에 읽는 크기. 몇 GB짜리 영상도 이만큼씩만 메모리에 올린다.
 * `crypto.subtle.digest`는 파일 전체를 한 버퍼로 받아야 해서 큰 영상에서 쓸 수 없고, md5는 아예 없다.
 */
export const HASH_CHUNK_BYTES = 8 * 1024 * 1024;

export type FileHashes = { sha256: string; md5: string };

/**
 * SHA-256(R2 키와 중복 확인)과 md5(api가 R2에 올라간 원본과 비교)를 한 번 읽으며 같이 만든다.
 * 둘 다 실제로 올리는 바로 그 `Blob`에서 계산해야 한다(api/README.md "폰의 원본을 지우기 전에 지킬 것").
 */
export async function hashFile(file: Blob, onProgress: (readBytes: number) => void = () => {}): Promise<FileHashes> {
  const [sha256, md5] = await Promise.all([createSHA256(), createMD5()]);
  sha256.init();
  md5.init();
  for (let start = 0; start < file.size; start += HASH_CHUNK_BYTES) {
    const chunk = new Uint8Array(await file.slice(start, start + HASH_CHUNK_BYTES).arrayBuffer());
    sha256.update(chunk);
    md5.update(chunk);
    onProgress(Math.min(file.size, start + HASH_CHUNK_BYTES));
  }
  return { sha256: sha256.digest("hex"), md5: md5.digest("hex") };
}
