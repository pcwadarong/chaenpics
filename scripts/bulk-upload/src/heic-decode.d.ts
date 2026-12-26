/** heic-decode 2.1.0에는 타입이 없어 쓰는 모양만 적는다(`node_modules/heic-decode/lib.js`). */
declare module "heic-decode" {
  type Decoded = { width: number; height: number; data: Uint8ClampedArray };
  type Image = { width: number; height: number; decode(): Promise<Decoded> };
  type All = ((input: { buffer: Uint8Array }) => Promise<Image[] & { dispose(): void }>);
  const decode: ((input: { buffer: Uint8Array }) => Promise<Decoded>) & { all: All };
  export default decode;
}
