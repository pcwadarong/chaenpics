/**
 * 테스트에서 만든 ZIP을 읽는다. 목차(central directory)와 파일마다의 머리말이 서로 맞는지, CRC가 내용과 맞는지까지 본다.
 * 압축하지 않은 ZIP만 읽는다. 내보내기가 압축하지 않기 때문이다.
 */
import { crc32 } from "hash-wasm";

export type ZipFile = { name: string; bytes: Uint8Array; utf8: boolean };

export async function readZip(zip: Uint8Array): Promise<ZipFile[]> {
  const view = new DataView(zip.buffer, zip.byteOffset, zip.byteLength);
  const u16 = (at: number) => view.getUint16(at, true);
  const u32 = (at: number) => view.getUint32(at, true);
  const end = zip.length - 22;
  if (u32(end) !== 0x0605_4b50) throw new Error("끝 기록이 없어요");
  const count = u16(end + 10);
  let at = u32(end + 16);
  const files: ZipFile[] = [];
  for (let index = 0; index < count; index++) {
    if (u32(at) !== 0x0201_4b50) throw new Error(`${index}번째 목차가 깨졌어요`);
    const flags = u16(at + 8);
    const crc = u32(at + 16);
    const size = u32(at + 24);
    const nameLength = u16(at + 28);
    const extraLength = u16(at + 30);
    const commentLength = u16(at + 32);
    const local = u32(at + 42);
    const name = new TextDecoder().decode(zip.subarray(at + 46, at + 46 + nameLength));
    at += 46 + nameLength + extraLength + commentLength;

    if (u32(local) !== 0x0403_4b50) throw new Error(`${name}의 머리말이 없어요`);
    if (u32(local + 14) !== crc || u32(local + 22) !== size) throw new Error(`${name}의 머리말과 목차가 달라요`);
    const dataAt = local + 30 + u16(local + 26) + u16(local + 28);
    const bytes = zip.subarray(dataAt, dataAt + size);
    if (Number.parseInt(await crc32(bytes), 16) !== crc) throw new Error(`${name}의 CRC가 내용과 달라요`);
    files.push({ name, bytes, utf8: (flags & (1 << 11)) !== 0 });
  }
  if (at !== end) throw new Error("목차 뒤에 모르는 바이트가 있어요");
  return files;
}

export const blobBytes = async (blob: Blob) => new Uint8Array(await blob.arrayBuffer());
