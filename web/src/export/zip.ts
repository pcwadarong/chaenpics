/**
 * 압축하지 않고 묶기만 하는 ZIP을 조금씩 쓴다. 앱의 `ZipWriter.swift`와 같은 모양이다.
 *
 * - 사진과 영상은 이미 압축돼 있어서 묶기만 한다(docs/PLAN.md "로그인·오프라인·ZIP").
 * - 이름이 UTF-8이라는 표시(11번 비트)를 남겨 애플이 아닌 곳에서도 한글 이름이 깨지지 않는다.
 * - 4GB를 넘는 파일과 위치는 ZIP64로 적는다.
 *
 * 파일 하나를 쓰는 순서: 머리말(확인 값 CRC는 0) → 내용 → 머리말의 CRC를 고쳐 쓰기(`keep`) 또는 머리말부터 잘라 내기(`drop`).
 * 내용 뒤에 CRC를 붙이는 방식(data descriptor)을 쓰지 않는 것은, 받은 원본이 서버의 SHA-256과 다르면 그 파일을 ZIP에서
 * 통째로 빼야 하기 때문이다. 어차피 자르려면 되돌아가 쓸 수 있어야 하고, 그러면 머리말을 고쳐 쓰는 편이 압축 프로그램마다 덜 갈린다.
 */
import { createCRC32, type IHasher } from "hash-wasm";

/** ZIP을 받아 적는 곳. 앞에서 쓴 바이트를 고쳐 쓰고 잘라 낼 수 있어야 한다. */
export type Sink = {
  write(bytes: Uint8Array): Promise<void>;
  /** `at`부터 `bytes` 길이만큼 고쳐 쓴다. 쓴 범위 안이어야 한다. */
  overwrite(at: number, bytes: Uint8Array): Promise<void>;
  /** `size` 뒤를 버린다. 다음 `write`는 `size`부터 쓴다. */
  truncate(size: number): Promise<void>;
  /** 이 앞은 다시 고치지 않는다. 메모리에 모으는 곳은 여기서 덩어리를 합친다. */
  seal(): Promise<void>;
};

const MAX32 = 0xffff_ffff;
const UTF8_NAMES = 1 << 11;
const VERSION = 45;

type Entry = { name: Uint8Array; crc: number; size: number; offset: number };
type Open = { entry: Omit<Entry, "crc">; header: Uint8Array; crc: IHasher; written: number };

export class ZipWriter {
  private readonly sink: Sink;
  private readonly dosTime: number;
  private readonly dosDate: number;
  private readonly entries: Entry[] = [];
  private open: Open | null = null;
  /** 파일마다 새로 만들지 않고 하나를 다시 쓴다. 2만 장이면 4만 개가 된다. */
  private crc: IHasher | null = null;
  private finished = false;
  /** 지금까지 쓴 바이트 수. 다음에 쓸 자리이기도 하다. */
  offset = 0;

  /** `date`는 ZIP에 적히는 파일의 수정 시각이다. ZIP에는 시간대가 없어 이 맥의 시계로 적는다(앱과 같다). */
  constructor(sink: Sink, date: Date) {
    this.sink = sink;
    const year = Math.min(Math.max(date.getFullYear() - 1980, 0), 127);
    this.dosTime = (date.getHours() << 11) | (date.getMinutes() << 5) | Math.floor(date.getSeconds() / 2);
    this.dosDate = (year << 9) | ((date.getMonth() + 1) << 5) | date.getDate();
  }

  get count(): number {
    return this.entries.length;
  }

  /**
   * 파일 하나를 쓰기 시작한다. `size`는 머리말에 적을 크기라, 실제로 쓴 크기와 다르면 `keep`이 거절한다.
   * `keep`이나 `drop`으로 끝내기 전에는 다른 파일을 시작할 수 없다.
   */
  async begin(path: string, size: number): Promise<void> {
    if (this.open !== null || this.finished) throw new Error("이전 파일을 끝내지 않았어요");
    const entry = { name: new TextEncoder().encode(path), size, offset: this.offset };
    const header = this.localHeader(entry.name, 0, size);
    this.crc ??= await createCRC32();
    this.crc.init();
    this.open = { entry, header, crc: this.crc, written: 0 };
    await this.write(header);
  }

  /** 시작한 파일의 내용. */
  async append(bytes: Uint8Array): Promise<void> {
    const open = this.requireOpen();
    open.crc.update(bytes);
    open.written += bytes.length;
    await this.write(bytes);
  }

  /** 시작한 파일을 ZIP에 남긴다. 쓴 크기가 머리말의 크기와 다르면 남기지 않고 던진다. */
  async keep(): Promise<void> {
    const open = this.requireOpen();
    if (open.written !== open.entry.size) throw new Error(`머리말의 크기(${open.entry.size})와 쓴 크기(${open.written})가 달라요`);
    const crc = Number.parseInt(open.crc.digest("hex"), 16);
    await this.sink.overwrite(open.entry.offset, this.localHeader(open.entry.name, crc, open.entry.size));
    await this.sink.seal();
    this.entries.push({ ...open.entry, crc });
    this.open = null;
  }

  /** 시작한 파일을 머리말부터 없앤다. ZIP은 그 파일을 시작하기 전과 바이트까지 같아진다. */
  async drop(): Promise<void> {
    const open = this.requireOpen();
    await this.sink.truncate(open.entry.offset);
    this.offset = open.entry.offset;
    this.open = null;
  }

  /** 작은 파일(사진 정보 JSON)을 한 번에 쓴다. */
  async add(path: string, bytes: Uint8Array): Promise<void> {
    await this.begin(path, bytes.length);
    await this.append(bytes);
    await this.keep();
  }

  /** 목차를 쓴다. 이 뒤로는 쓰지 않는다. */
  async finish(): Promise<void> {
    if (this.open !== null) throw new Error("끝내지 않은 파일이 있어요");
    const start = this.offset;
    for (const entry of this.entries) await this.write(this.centralHeader(entry));
    const size = this.offset - start;
    const count = this.entries.length;

    if (count >= 0xffff || size >= MAX32 || start >= MAX32) {
      const end = this.offset;
      const record = new Bytes();
      record.u32(0x0606_4b50).u64(44).u16(VERSION).u16(VERSION).u32(0).u32(0);
      for (const value of [count, count, size, start]) record.u64(value);
      record.u32(0x0706_4b50).u32(0).u64(end).u32(1);
      await this.write(record.done());
    }
    const record = new Bytes();
    record.u32(0x0605_4b50).u32(0);
    for (let index = 0; index < 2; index++) record.u16(Math.min(count, 0xffff));
    record.u32(Math.min(size, MAX32)).u32(Math.min(start, MAX32)).u16(0);
    await this.write(record.done());
    await this.sink.seal();
    this.finished = true;
  }

  private requireOpen(): Open {
    if (this.open === null) throw new Error("시작한 파일이 없어요");
    return this.open;
  }

  private async write(bytes: Uint8Array): Promise<void> {
    await this.sink.write(bytes);
    this.offset += bytes.length;
  }

  private localHeader(name: Uint8Array, crc: number, size: number): Uint8Array {
    const extra = size >= MAX32 ? new Bytes().u16(1).u16(16).u64(size).u64(size).done() : new Uint8Array();
    return this.common(new Bytes().u32(0x0403_4b50), name, crc, size, extra).raw(name).raw(extra).done();
  }

  private centralHeader(entry: Entry): Uint8Array {
    const values = [...(entry.size >= MAX32 ? [entry.size, entry.size] : []), ...(entry.offset >= MAX32 ? [entry.offset] : [])];
    const extra = new Bytes();
    if (values.length > 0) {
      extra.u16(1).u16(values.length * 8);
      for (const value of values) extra.u64(value);
    }
    const extraBytes = extra.done();
    return (
      this.common(new Bytes().u32(0x0201_4b50).u16(VERSION), entry.name, entry.crc, entry.size, extraBytes)
        // 설명 길이, 디스크 번호, 내부 속성, 외부 속성, 머리말 위치
        .u16(0)
        .u16(0)
        .u16(0)
        .u32(0)
        .u32(Math.min(entry.offset, MAX32))
        .raw(entry.name)
        .raw(extraBytes)
        .done()
    );
  }

  /** 두 머리말에 같은 자리로 들어가는 값. */
  private common(header: Bytes, name: Uint8Array, crc: number, size: number, extra: Uint8Array): Bytes {
    return header
      .u16(VERSION)
      .u16(UTF8_NAMES)
      .u16(0)
      .u16(this.dosTime)
      .u16(this.dosDate)
      .u32(crc)
      .u32(Math.min(size, MAX32))
      .u32(Math.min(size, MAX32))
      .u16(name.length)
      .u16(extra.length);
  }
}

/** 작은 리틀 엔디언 버퍼. */
class Bytes {
  private readonly parts: number[] = [];

  u16(value: number) {
    this.parts.push(value & 0xff, (value >>> 8) & 0xff);
    return this;
  }

  u32(value: number) {
    return this.u16(value & 0xffff).u16(Math.floor(value / 0x1_0000) & 0xffff);
  }

  u64(value: number) {
    return this.u32(value % 0x1_0000_0000).u32(Math.floor(value / 0x1_0000_0000));
  }

  raw(bytes: Uint8Array) {
    for (const byte of bytes) this.parts.push(byte);
    return this;
  }

  done() {
    return Uint8Array.from(this.parts);
  }
}
