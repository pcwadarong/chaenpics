import { type LoginNonce, newLoginNonce, randomHex } from "./nonce.ts";

/** 브라우저가 부르는 로그인과 로그아웃 주소. Pages Functions가 앞의 `/api`를 떼어 Worker로 넘긴다. */
export const LOGIN_PATH = "/api/auth/apple";
export const LOGOUT_PATH = "/api/auth/logout";

/**
 * 버튼 아래 안내 한 칸(시안 WebLogin.dc.html의 2, 3). 앱의 `LoginModel.Notice`와 같은 경우와 문구를 쓴다.
 * - `unreachable`: 서버에 닿지 못했거나 서버가 5xx로 답했다(시안 2)
 * - `rejected`: 서버가 이 Apple 계정을 받지 않았다(401, 시안 3)
 * - `expired`: 쓰는 중에 서버가 세션을 받지 않아(401) 로그인 화면으로 돌아왔다. 직접 로그아웃했을 때는 띄우지 않는다
 * - `failed`: Apple 창이 실패했거나 서버가 뜻밖의 답을 줬다. 시안에 없어 2번 모양에 이유만 뺐다
 * - `unavailable`: Apple의 로그인 스크립트를 받지 못해 버튼이 없다. 누를 것이 없어 새로고침을 권한다
 * - `leftover`: 이 브라우저에 남은 사진 정보를 지우지 못했다. 화면에는 그리지 않지만 알린다(docs/CACHING.md 7절 "웹")
 */
export type Notice = "unreachable" | "rejected" | "expired" | "failed" | "unavailable" | "leftover";

export const NOTICE_TEXT: Record<Notice, { title: string; detail: string }> = {
  unreachable: { title: "로그인하지 못했어요", detail: "서버에 닿지 못했어요. 다시 눌러 주세요" },
  rejected: { title: "이 Apple 계정은 들어올 수 없어요", detail: "다른 계정으로 로그인해 주세요" },
  expired: { title: "로그인이 풀렸어요", detail: "다시 로그인해 주세요" },
  failed: { title: "로그인하지 못했어요", detail: "다시 눌러 주세요" },
  unavailable: { title: "로그인하지 못했어요", detail: "Apple 로그인을 불러오지 못했어요. 새로고침해 주세요" },
  leftover: { title: "이 브라우저에 남은 사진 정보를 지우지 못했어요", detail: "다른 탭을 닫고 새로고침해 주세요" },
};

/** Apple 창이 끝난 결과. Apple JS의 성공, 실패 이벤트를 이 값으로 옮겨 시험한다. */
export type AppleOutcome = { kind: "token"; identityToken: string; state: string | undefined } | { kind: "canceled" } | { kind: "failed" };

/** 사용자가 창을 닫은 것. 알리지 않는다(docs/PLAN.md "로그인"). */
const CANCELED = new Set(["popup_closed_by_user", "user_cancelled_authorize", "user_trigger_new_signin_flow"]);

/** `AppleIDSignInOnSuccess`의 `detail`. */
export function appleSuccess(detail: unknown): AppleOutcome {
  const authorization = (detail as { authorization?: { id_token?: unknown; state?: unknown } } | null)?.authorization;
  const identityToken = authorization?.id_token;
  if (typeof identityToken !== "string" || identityToken === "") return { kind: "failed" };
  return { kind: "token", identityToken, state: typeof authorization?.state === "string" ? authorization.state : undefined };
}

/** `AppleIDSignInOnFailure`의 `detail`. */
export function appleFailure(detail: unknown): AppleOutcome {
  const error = (detail as { error?: unknown } | null)?.error;
  return typeof error === "string" && CANCELED.has(error) ? { kind: "canceled" } : { kind: "failed" };
}

/**
 * identity token과 원래 nonce를 서버에 보내 세션 쿠키로 바꾼다. 세션은 응답의 `Set-Cookie`(HttpOnly)로만 오고 JS는 볼 수 없다.
 * 서버는 어긋난 이유를 싣지 않아서(모두 401 `login_rejected`) 401은 모두 "들어올 수 없는 계정"으로 보인다.
 */
export async function exchangeIdentityToken(send: typeof fetch, identityToken: string, nonce: string): Promise<"signedIn" | Notice> {
  let response: Response;
  try {
    response = await send(LOGIN_PATH, {
      method: "POST",
      headers: { accept: "application/json", "content-type": "application/json" },
      body: JSON.stringify({ identity_token: identityToken, nonce }),
      credentials: "same-origin",
    });
  } catch {
    return "unreachable";
  }
  if (response.status === 401) return "rejected";
  if (response.status >= 500) return "unreachable";
  if (!response.ok) return "failed";
  const body: unknown = await response.json().catch(() => null);
  return (body as { client?: unknown } | null)?.client === "web" ? "signedIn" : "failed";
}

/** Apple JS의 `init`에 넣는 값. `nonce`는 해시, `state`는 돌아온 응답이 이 시도의 것인지 보는 난수다. */
export type AppleRequest = { nonce: string; state: string };

export type LoginAttemptDeps = {
  makeNonce?: () => Promise<LoginNonce>;
  makeState?: () => string;
  exchange: (identityToken: string, nonce: string) => Promise<"signedIn" | Notice>;
};

/**
 * 로그인 시도 하나씩을 맡는다. Apple 버튼은 누르기 전에 `init`으로 값을 넣어 둬야 해서, 준비(`prepare`)를 먼저 하고
 * 창이 끝나면(`finish`) 그 값을 버린다. 다음 시도는 다시 `prepare`해서 nonce를 두 번 쓰지 않는다.
 *
 * `finish`의 결과: `signedIn`이면 로그인됨, `canceled`면 알리지 않음, `ignored`면 준비한 시도가 없거나 서버에 보내는 중이라 버림,
 * 그 밖에는 안내할 `Notice`.
 */
export function createLoginAttempts({ makeNonce = newLoginNonce, makeState = () => randomHex(16), exchange }: LoginAttemptDeps) {
  let pending: { nonce: LoginNonce; state: string } | null = null;
  let exchanging = false;

  async function prepare(): Promise<AppleRequest> {
    const nonce = await makeNonce();
    pending = { nonce, state: makeState() };
    return { nonce: nonce.hashed, state: pending.state };
  }

  async function finish(outcome: AppleOutcome): Promise<"signedIn" | "canceled" | "ignored" | Notice> {
    const attempt = pending;
    if (attempt === null || exchanging) return "ignored";
    pending = null;
    if (outcome.kind === "canceled") return "canceled";
    // 다른 시도의 응답이거나 state가 빠졌으면 이 nonce로 보내지 않는다.
    if (outcome.kind === "failed" || outcome.state !== attempt.state) return "failed";
    exchanging = true;
    try {
      return await exchange(outcome.identityToken, attempt.nonce.raw);
    } finally {
      exchanging = false;
    }
  }

  return { prepare, finish, isExchanging: () => exchanging };
}

/**
 * 이 브라우저만 로그아웃한다. 쿠키는 JS가 지울 수 없어서 서버가 비운다(api/src/routes/auth.ts).
 * 401은 이미 로그인이 풀린 것이라 로그아웃한 것으로 본다. 닿지 못했으면 `false`이고 쿠키는 그대로다.
 */
export async function signOut(send: typeof fetch): Promise<boolean> {
  try {
    const response = await send(LOGOUT_PATH, {
      method: "POST",
      headers: { accept: "application/json", "content-type": "application/json" },
      body: "{}",
      credentials: "same-origin",
    });
    return response.ok || response.status === 401;
  } catch {
    return false;
  }
}

/**
 * api를 부르는 fetch를 감싸, 로그인한 뒤 서버가 401을 주면 알린다.
 * 서명된 주소를 따라가 R2가 답한 응답(`redirected`)은 세션과 상관이 없어 보지 않는다.
 */
export function watchUnauthorized(send: typeof fetch, onUnauthorized: () => void): typeof fetch {
  return async (input, init) => {
    const response = await send(input, init);
    if (response.status === 401 && !response.redirected) onUnauthorized();
    return response;
  };
}

/** 세션이 풀려 다시 불러올 때 로그인 화면에 "로그인이 풀렸어요"를 띄우려고 남기는 표시. 비밀 값이 아니다. */
const EXPIRED_KEY = "chaenpics.login-expired";

export const rememberExpired = (storage: Pick<Storage, "setItem">) => storage.setItem(EXPIRED_KEY, "1");

/** 한 번 읽으면 지운다. 다음에 그냥 연 로그인 화면에는 띄우지 않는다. */
export function takeExpired(storage: Pick<Storage, "getItem" | "removeItem">): boolean {
  const expired = storage.getItem(EXPIRED_KEY) === "1";
  storage.removeItem(EXPIRED_KEY);
  return expired;
}
