import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { blobBytes, readZip } from "../testing/readZip.ts";
import { memorySink } from "./sinks.ts";
import { type Sink, ZipWriter } from "./zip.ts";

const text = (value: string) => new TextEncoder().encode(value);
const date = new Date(2026, 11, 21, 14, 37, 10);

describe("ZipWriter", () => {
  it("한글 이름을 UTF-8 표시와 함께 쓰고, 버린 파일은 흔적 없이 빠진다", async () => {
    const sink = memorySink();
    const zip = new ZipWriter(sink, date);
    await zip.add("여행/2026.10 제주/20261002_1437.jpg", text("첫째"));
    const before = zip.offset;
    await zip.begin("여행/버릴 파일.jpg", 6);
    await zip.append(text("반만"));
    await zip.drop();
    expect(zip.offset).toBe(before);
    expect(sink.size).toBe(before);
    await zip.add("둘째.mov", text("둘째 내용"));
    await zip.finish();

    const files = await readZip(await blobBytes(sink.blob("application/zip")));
    expect(files.map((file) => [file.name, new TextDecoder().decode(file.bytes), file.utf8])).toEqual([
      ["여행/2026.10 제주/20261002_1437.jpg", "첫째", true],
      ["둘째.mov", "둘째 내용", true],
    ]);
  });

  it("머리말에 적은 크기와 다르게 쓰면 남기지 않는다", async () => {
    const zip = new ZipWriter(memorySink(), date);
    await zip.begin("a.jpg", 10);
    await zip.append(text("짧음"));
    await expect(zip.keep()).rejects.toThrow("크기");
  });

  it("앞 파일을 끝내지 않고 다음 파일을 시작하지 않는다", async () => {
    const zip = new ZipWriter(memorySink(), date);
    await zip.begin("a.jpg", 1);
    await expect(zip.begin("b.jpg", 1)).rejects.toThrow();
  });

  it("맥의 압축 풀기 도구가 읽는다", async () => {
    const sink = memorySink();
    const zip = new ZipWriter(sink, date);
    await zip.add("폴더/사진.jpg", text("hello"));
    await zip.add("이름 없음.json", text("{}"));
    await zip.finish();
    const directory = mkdtempSync(join(tmpdir(), "chaenpics-zip-"));
    try {
      const file = join(directory, "a.zip");
      writeFileSync(file, await blobBytes(sink.blob("application/zip")));
      // unzip -t는 모든 파일의 CRC를 확인한다. 맥과 리눅스에 기본으로 있다.
      const out = execFileSync("unzip", ["-t", file], { encoding: "utf8" });
      expect(out).toContain("No errors detected");
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });

  it("4GB를 넘는 파일은 ZIP64로 적는다", async () => {
    // 내용은 버리고 머리말만 남기는 곳. 4GB를 메모리에 두지 않는다.
    const headers = new Map<number, Uint8Array>();
    let size = 0;
    const sink: Sink = {
      async write(bytes) {
        if (bytes.length < 1024) headers.set(size, bytes.slice());
        size += bytes.length;
      },
      async overwrite(at, bytes) {
        headers.set(at, bytes.slice());
      },
      async truncate(to) {
        size = to;
      },
      async seal() {},
    };
    const zip = new ZipWriter(sink, date);
    const big = 0x1_0000_0000 + 5;
    await zip.begin("큰 영상.mov", big);
    // 같은 1MB 조각을 되풀이해 쓴다. CRC는 실제로 계산한다.
    const chunk = new Uint8Array(1 << 20);
    for (let left = big; left > 0; left -= chunk.length) await zip.append(left >= chunk.length ? chunk : chunk.subarray(0, left));
    await zip.keep();
    await zip.add("뒤.json", text("{}"));
    await zip.finish();

    const local = headers.get(0);
    if (local === undefined) throw new Error("머리말이 없어요");
    const view = new DataView(local.buffer);
    expect(view.getUint32(18, true)).toBe(0xffff_ffff);
    expect(view.getUint32(22, true)).toBe(0xffff_ffff);
    // 이름 뒤의 ZIP64 칸에 실제 크기가 있다.
    const extra = 30 + view.getUint16(26, true);
    expect(view.getUint16(extra, true)).toBe(1);
    expect(view.getBigUint64(extra + 4, true)).toBe(BigInt(big));
    // 둘째 파일은 4GB 뒤에서 시작해서 목차에 ZIP64 위치가 붙고, 끝에 ZIP64 끝 기록이 있다.
    const tail = [...headers.entries()].filter(([at, bytes]) => at > big && bytes.length >= 4);
    expect(tail.some(([, bytes]) => new DataView(bytes.buffer).getUint32(0, true) === 0x0606_4b50)).toBe(true);
  }, 60_000);
});
