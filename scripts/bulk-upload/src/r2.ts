/**
 * R2에 새 파일을 보내는 곳은 이 파일 하나다. 서버(`POST /uploads`)가 서명해 준 주소로만 보낸다.
 * `api/test/safety.test.ts`가 아래 세 줄(메서드, 확인 한 줄, 보내는 한 줄)을 글자 그대로 붙잡아 둔다.
 *
 *   - 덮어쓰기 금지(`if-none-match: *`)가 없는 주소는 보내지 않는다. 같은 키가 있으면 R2가 412로 거절한다(AGENTS.md 0-9).
 *   - 헤더는 서버가 준 것 그대로다. 내용 해시(`x-amz-checksum-sha256`)가 있으면 R2가 받은 바이트를 견준다.
 *   - 쿠키나 로그인 값은 보내지 않는다. 이 파일은 그 값을 모른다.
 *   - 리다이렉트는 따라가지 않는다.
 *
 * 지우기, 덮어쓰기, 이어 붙이기는 없다. 서명된 주소가 그런 일을 할 수 없게 서버가 정한다(`api/src/storage.ts`의 `signUpload`).
 */
import type { Server } from "./server.ts";

/** 서명된 주소의 메서드. `api/src/storage.ts`의 `signUpload`와 같다. 새로 만들기만 하고, 다른 메서드로는 보내지 않는다. */
export const UPLOAD_METHOD = "PUT";

/** 서버가 준 서명된 주소. `api/src/storage.ts`의 `signUpload`가 만든다. */
export type SignedTarget = { method: string; url: string; headers: Record<string, string> };

/** 서버가 붙여 주는 헤더. 이 밖의 이름이 오면 보내지 않는다. 서명에 들어가서 빼거나 바꾸면 R2가 거절한다. */
const SIGNED_HEADERS = new Set(["if-none-match", "x-amz-checksum-sha256"]);

export type R2Failure =
  /** 서명된 주소가 만료됐다. 서버에 새 주소를 받으면 된다. */
  | "expired"
  /** 받은 바이트의 해시가 키와 다르다. 보내는 동안 파일이 바뀌었다. */
  | "changed"
  /** 인터넷이 끊겼거나 R2가 5xx, 429를 줬다. 잠깐 뒤 다시 보내면 될 수 있다. */
  | "temporary"
  /** 그 밖의 거절. 다시 보내도 같다. */
  | "refused";

export class R2Error extends Error {
  readonly failure: R2Failure;
  readonly status: number | null;

  constructor(failure: R2Failure, message: string, status: number | null = null) {
    super(message);
    this.failure = failure;
    this.status = status;
  }
}

/**
 * 이만큼 동안 R2로 한 바이트도 나가지 않거나 답이 없으면 끊고 잠깐의 오류로 본다.
 * 전체 시간으로 재면 느린 회선의 큰 영상을 멀쩡한데도 끊는다. 조금씩이라도 나가면 기다린다.
 */
export const R2_IDLE_MS = 60_000;

/** 보낼 내용. 파일은 열 때마다 처음부터 읽는 흐름을 새로 만든다(다시 보낼 때). */
export type Payload = { bytes: number; stream(): Promise<{ body: ReadableStream<Uint8Array> | Uint8Array; close(): Promise<void> }> };

/** 서명된 주소인지 확인한다. 보내기 전에 막아야 할 것을 오류 글로 돌려준다. 문제가 없으면 `null`. */
export function targetProblem(target: SignedTarget, server: Server): string | null {
  let url: URL;
  try {
    url = new URL(target.url);
  } catch {
    return "서버가 준 올릴 주소를 읽을 수 없어요";
  }
  // R2는 https다. 이 컴퓨터의 시험 서버(로컬 R2)만 http를 받는다.
  if (url.protocol !== "https:" && !(server.kind === "local" && url.protocol === "http:")) return "서버가 준 올릴 주소가 https가 아니에요";
  if (url.username !== "" || url.password !== "") return "서버가 준 올릴 주소에 아이디나 비밀번호가 있어요";
  const names = Object.keys(target.headers).map((name) => name.toLowerCase());
  if (names.some((name) => !SIGNED_HEADERS.has(name))) return "서버가 준 올릴 주소에 모르는 헤더가 있어요";
  return null;
}

/**
 * 서명된 주소로 한 파일을 보낸다. 새로 저장했으면 "stored", 같은 키가 이미 있으면(412) "exists".
 * 412는 앞선 실행이 이미 보낸 것이다. 키가 내용 해시라 있는 파일은 같은 내용이다.
 */
export async function sendToR2(target: SignedTarget, payload: Payload, server: Server, idleMs = R2_IDLE_MS): Promise<"stored" | "exists"> {
  if (target.method !== UPLOAD_METHOD || target.headers["if-none-match"] !== "*") throw new R2Error("refused", "덮어쓰기를 막지 않는 올릴 주소라 보내지 않았어요");
  const problem = targetProblem(target, server);
  if (problem !== null) throw new R2Error("refused", problem);

  const opened = await payload.stream();
  const watch = watchdog(idleMs);
  const body = watched(opened.body, watch.poke);
  let response: Response;
  let text: string;
  try {
    try {
      response = await fetch(target.url, { method: UPLOAD_METHOD, headers: { ...target.headers, "content-length": String(payload.bytes) }, body, duplex: "half", redirect: "error", signal: watch.signal } as RequestInit);
    } catch (error) {
      if (watch.signal.aborted) throw new R2Error("temporary", `R2로 ${idleMs / 1000}초 동안 아무것도 나가지 않아 끊었어요. 인터넷 연결을 봐 주세요`);
      const cause = error instanceof Error && error.cause instanceof Error ? error.cause.message : error instanceof Error ? error.message : "";
      throw new R2Error("temporary", `R2에 닿지 못했어요. 인터넷 연결을 봐 주세요${cause === "" ? "" : ` (${cause})`}`);
    } finally {
      await opened.close();
    }
    // 오류 본문은 R2의 XML이다. 주소(서명)는 오류 글에 넣지 않는다.
    watch.poke();
    text = await response.text().catch(() => "");
  } finally {
    watch.stop();
  }
  if (response.ok) return "stored";
  if (response.status === 412) return "exists";
  if (response.status === 429 || response.status >= 500) throw new R2Error("temporary", `R2가 잠깐 받지 못했어요(${response.status})`, response.status);
  if (response.status === 403 && /expired/i.test(text)) throw new R2Error("expired", "올릴 주소가 만료됐어요", 403);
  if (response.status === 400 && /BadDigest|checksum|digest/i.test(text)) throw new R2Error("changed", "보내는 동안 파일이 바뀌었어요(R2의 해시 확인)", 400);
  const code = /<Code>([^<]{1,64})<\/Code>/.exec(text)?.[1];
  throw new R2Error("refused", `R2가 거절했어요(${response.status}${code === undefined ? "" : ` ${code}`})`, response.status);
}

/** 진행이 멈추면 끊는 타이머. `poke`를 부를 때마다 처음부터 다시 잰다. */
function watchdog(idleMs: number) {
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const stop = () => clearTimeout(timer);
  const poke = () => {
    stop();
    timer = setTimeout(() => controller.abort(), idleMs);
  };
  poke();
  return { signal: controller.signal, poke, stop };
}

/**
 * fetch가 다음 덩어리를 가져갈 때마다 타이머를 다시 잰다. 미리 읽어 두지 않아야(highWaterMark 0)
 * 회선이 막혔을 때 읽기도 멈춰 타이머가 울린다. 메모리에 든 썸네일은 그대로 보낸다.
 */
function watched(body: ReadableStream<Uint8Array> | Uint8Array, poke: () => void): ReadableStream<Uint8Array> | Uint8Array {
  if (body instanceof Uint8Array) return body;
  const reader = body.getReader();
  return new ReadableStream<Uint8Array>(
    {
      async pull(controller) {
        const { done, value } = await reader.read();
        poke();
        if (done) controller.close();
        else controller.enqueue(value);
      },
      cancel: (reason) => reader.cancel(reason),
    },
    { highWaterMark: 0 },
  );
}
