/**
 * 로그인 한 번에 쓰는 값. 원래 값은 서버에, SHA-256(16진수 소문자)은 Apple에 보낸다.
 * identity token에는 해시만 들어가서, 토큰만 빼 간 사람은 원래 값을 몰라 서버를 넘지 못한다(docs/APPLE.md "조각 1의 규칙").
 * 앱의 `LoginNonce`와 같은 모양이다.
 */
export type LoginNonce = { raw: string; hashed: string };

const hex = (bytes: Uint8Array) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");

/** 32바이트 난수의 16진수 64자. 서버는 16자보다 짧은 nonce를 받지 않는다. */
export const randomHex = (bytes = 32) => hex(crypto.getRandomValues(new Uint8Array(bytes)));

export async function sha256Hex(text: string): Promise<string> {
  return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))));
}

/** 로그인을 준비할 때마다 새로 만든다. 같은 값을 두 번 쓰지 않는다. */
export async function newLoginNonce(): Promise<LoginNonce> {
  const raw = randomHex();
  return { raw, hashed: await sha256Hex(raw) };
}
