import { z } from "zod";
import { ApiError } from "./errors.ts";

/** iOS의 `.iso8601` 디코딩은 초 아래 자리가 있으면 실패한다. 초까지만 있는 UTC 시각만 받고 준다. */
export const utcTime = z.iso.datetime({ precision: 0 });

/** 하루 메모의 날짜. 2월 30일처럼 없는 날은 거절한다. 시각이 아니라 글자라서 어느 시간대로도 바꾸지 않는다. */
export const realDay = z.iso.date();

export function toUtcSeconds(milliseconds: number): string {
  return new Date(milliseconds).toISOString().replace(/\.\d{3}Z$/, "Z");
}

export const nowUtc = () => toUtcSeconds(Date.now());

/** 모든 장의 값을 한꺼번에 바꿔도 본문 한도(index.ts)에 먼저 걸리지 않는 장 수. 한 장에 380바이트까지 쓸 수 있다. */
export const MAX_PHOTOS = 5_000;

/** 앱이 정해서 보내는 변경 id. Swift의 `UUID`는 대문자로 나오고 서버가 만드는 id는 소문자라서 소문자로 맞춘다. */
export const changeId = z.uuid().toLowerCase().optional();

export const unique = (ids: string[]) => new Set(ids).size === ids.length;

export const photoIds = z.array(z.string()).min(1).max(MAX_PHOTOS).refine(unique, "같은 사진이 두 번 들어 있다");

/** 저장할 이름의 길이. 유니코드 코드 포인트로 센다(Swift의 `unicodeScalars.count`). */
export const MAX_NAME_LENGTH = 100;

/**
 * 맞추기 전 이름의 길이(UTF-16). 아래 정규식은 가운데 공백이 길면 길이의 제곱만큼 걸려서 먼저 막는다.
 * 자모가 풀린 한글은 세 배까지 길어지므로 저장할 길이보다 넉넉히 둔다.
 */
const MAX_RAW_NAME_LENGTH = 1_000;

/**
 * iOS의 `.whitespacesAndNewlines`와 같은 글자. JS의 `trim()`은 U+0085와 U+200B를 남기고 U+FEFF를 지워서,
 * 그대로 쓰면 앱과 서버가 같은 이름을 다르게 본다.
 */
const BLANK = "[\\t-\\r \\x85\\xa0\\u1680\\u2000-\\u200b\\u2028\\u2029\\u202f\\u205f\\u3000]+";
const EDGE_BLANKS = new RegExp(`^${BLANK}|${BLANK}$`, "g");

/** 앞뒤 공백을 빼고 NFC로 맞춘다. 폴더와 태그의 이름을 비교하고 저장하는 값이다. iOS의 `Folder.normalizedName(_:)`과 같은 규칙이다. */
export function normalizeName(raw: string, owner: "folder" | "tag"): string {
  const tooLong = new ApiError(400, `${owner}_name_too_long`, { max_length: MAX_NAME_LENGTH });
  if (raw.length > MAX_RAW_NAME_LENGTH) throw tooLong;
  const name = raw.replace(EDGE_BLANKS, "").normalize("NFC");
  if (name === "") throw new ApiError(400, `${owner}_name_empty`);
  if ([...name].length > MAX_NAME_LENGTH) throw tooLong;
  return name;
}

/**
 * 앱이 누르면 바로 여는 웹 주소. `javascript:`나 `file:`, 다른 앱을 여는 주소는 받지 않는다(null).
 * 아이디와 비밀번호가 든 주소도 받지 않는다. 비밀번호가 DB에 남고, `https://bank.example@evil.example`은 다른 곳을 연다.
 * 검사한 값과 여는 값이 같도록 `URL`이 읽은 모양으로 돌려준다. 한글과 공백은 %로 바뀐다.
 * `URL`이 그대로 두는 `[`, `|` 같은 글자도 %로 바꾼다. 남아 있으면 iOS의 `URL`이 이미 바꾼 %까지 또 바꿔서 다른 주소를 연다.
 */
const NOT_IN_IOS_URL = /%(?![0-9A-Fa-f]{2})|[[\]\\^`{|}]|(?<=#.*)#/g;
export function webUrl(value: string, maxLength: number): string | null {
  const url = value.length <= maxLength && value.isWellFormed() ? URL.parse(value) : null;
  if (url === null || !["http:", "https:"].includes(url.protocol) || url.username !== "" || url.password !== "") return null;
  return url.origin + url.href.slice(url.origin.length).replace(NOT_IN_IOS_URL, encodeURIComponent);
}

export async function parseBody<T>(request: Request, schema: z.ZodType<T>): Promise<T> {
  // 다른 사이트는 JSON 요청을 허락 없이 보낼 수 없지만, text/plain으로는 보낼 수 있다.
  const type = request.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();
  if (type !== "application/json") throw new ApiError(415, "json_required");
  const body: unknown = await request.json().catch(() => {
    throw new ApiError(400, "invalid_json");
  });
  const result = schema.safeParse(body);
  if (result.success) return result.data;
  throw new ApiError(400, "invalid_body", {
    issues: result.error.issues.map(({ path, message }) => ({ path: path.join("."), message })),
  });
}
