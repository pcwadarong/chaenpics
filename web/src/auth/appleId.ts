import { type AppleOutcome, type AppleRequest, appleFailure, appleSuccess } from "./login.ts";

/**
 * Sign in with Apple JS. 버튼 글자를 시안처럼 "Apple로 로그인"으로 그리려고 한국어판을 받는다.
 * 로그인 화면에서만 불러서, 로그인한 뒤의 화면에는 Apple의 스크립트가 없다(로그인에 성공하면 페이지를 다시 불러온다).
 */
const SCRIPT_URL = "https://appleid.cdn-apple.com/appleauth/static/jsapi/appleid/1/ko_KR/appleid.auth.js";

/** Apple Developer의 Services ID(docs/APPLE.md 4번). 웹 identity token의 `aud`이고 공개 값이다. api의 `APPLE_SERVICES_ID`와 같아야 한다. */
export const APPLE_SERVICES_ID = "com.pcwadarong.chaenpics.web";

/**
 * Services ID에 적은 돌아올 주소의 경로. 창(popup)으로 로그인해서 Apple은 이 주소로 넘어오지 않고
 * 창이 결과를 이 페이지로 돌려준다. 그래도 Apple이 이 출처와 경로가 Return URLs에 있는지 본다.
 * 출처는 지금 페이지의 것을 써서, 배포마다 바뀌는 `<해시>.` 주소에서는 Apple이 거절한다(docs/STAGING.md 9번).
 */
export const RETURN_PATH = "/login";

export type AppleIdJs = { auth: { init: (config: Record<string, unknown>) => void } };

declare global {
  interface Window {
    AppleID?: AppleIdJs;
  }
}

let loading: Promise<AppleIdJs> | null = null;

/** 스크립트를 한 번만 넣는다. 받지 못하면 다음에 다시 시도할 수 있게 잊는다. */
export function loadAppleId(): Promise<AppleIdJs> {
  if (window.AppleID) return Promise.resolve(window.AppleID);
  loading ??= new Promise<AppleIdJs>((resolve, reject) => {
    const script = document.createElement("script");
    script.src = SCRIPT_URL;
    script.async = true;
    script.addEventListener("load", () => (window.AppleID ? resolve(window.AppleID) : reject(new Error("AppleID가 없어요"))));
    script.addEventListener("error", () => reject(new Error("Apple 로그인 스크립트를 받지 못했어요")));
    document.head.append(script);
  }).catch((error: unknown) => {
    loading = null;
    throw error;
  });
  return loading;
}

/**
 * 다음에 버튼을 누를 때 쓸 값을 넣는다. 공식 버튼(`#appleid-signin`)은 누르면 이 값으로 창을 연다.
 * scope는 넣지 않는다. 이름과 메일을 받지 않아 identity token에 email이 들어 있지 않다(docs/APPLE.md 8번).
 */
export function prepareAppleId(apple: AppleIdJs, request: AppleRequest) {
  apple.auth.init({
    clientId: APPLE_SERVICES_ID,
    redirectURI: `${location.origin}${RETURN_PATH}`,
    state: request.state,
    nonce: request.nonce,
    usePopup: true,
  });
}

/** 창이 끝나면 Apple JS가 document에 보내는 이벤트를 받는다. `signal`이 끝나면 더 받지 않는다. */
export function listenAppleId(onOutcome: (outcome: AppleOutcome) => void, signal: AbortSignal) {
  document.addEventListener("AppleIDSignInOnSuccess", (event) => onOutcome(appleSuccess((event as CustomEvent).detail)), { signal });
  document.addEventListener("AppleIDSignInOnFailure", (event) => onOutcome(appleFailure((event as CustomEvent).detail)), { signal });
}
