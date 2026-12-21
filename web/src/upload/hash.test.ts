import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import { HASH_CHUNK_BYTES, hashFile } from "./hash.ts";

describe("hashFile", () => {
  it("여러 조각으로 나눠 읽어도 한 번에 계산한 SHA-256, md5와 같다", async () => {
    // 조각 경계가 맞아떨어지지 않게 두 조각 반을 만든다.
    const data = new Uint8Array(HASH_CHUNK_BYTES * 2 + 12345);
    for (let index = 0; index < data.length; index++) data[index] = (index * 31 + (index >> 13)) & 0xff;
    const reads: number[] = [];

    const result = await hashFile(new Blob([data]), (read) => reads.push(read));

    expect(result).toEqual({
      sha256: createHash("sha256").update(data).digest("hex"),
      md5: createHash("md5").update(data).digest("hex"),
    });
    expect(reads).toEqual([HASH_CHUNK_BYTES, HASH_CHUNK_BYTES * 2, data.length]);
  });

  it("빈 파일도 해시를 준다", async () => {
    expect(await hashFile(new Blob([]))).toEqual({
      sha256: createHash("sha256").digest("hex"),
      md5: createHash("md5").digest("hex"),
    });
  });
});
