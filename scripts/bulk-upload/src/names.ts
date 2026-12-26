/**
 * 앱 폴더 이름의 규칙. 서버(`api/src/validate.ts`의 `normalizeName`)와 같아야 계획의 폴더가 서버에서 둘로 갈리거나 합쳐지지 않는다.
 * 서버 코드는 zod에 기대고 있어 가져오지 않고 옮겨 적었다. `test/names.test.ts`가 서버의 정규식과 같은지 본다.
 */

/** 저장할 이름의 길이. 유니코드 코드 포인트로 센다. */
export const MAX_NAME_LENGTH = 100;
/** 맞추기 전 이름의 길이(UTF-16). 서버가 이보다 길면 정규식을 돌리지 않고 거절한다. */
export const MAX_RAW_NAME_LENGTH = 1_000;

/** iOS의 `.whitespacesAndNewlines`와 같은 글자. 서버의 `BLANK`와 같은 문자열이다. */
export const BLANK = "[\\t-\\r \\x85\\xa0\\u1680\\u2000-\\u200b\\u2028\\u2029\\u202f\\u205f\\u3000]+";
const EDGE_BLANKS = new RegExp(`^${BLANK}|${BLANK}$`, "g");

export type FolderName = { ok: true; name: string } | { ok: false; reason: string };

/** 앞뒤 공백을 빼고 NFC로 맞춘 이름. 서버가 거절할 이름이면 이유를 준다. */
export function folderName(raw: string): FolderName {
  if (raw.length > MAX_RAW_NAME_LENGTH) return { ok: false, reason: `이름이 ${MAX_NAME_LENGTH}자를 넘어요` };
  const name = raw.replace(EDGE_BLANKS, "").normalize("NFC");
  if (name === "") return { ok: false, reason: "공백을 빼면 이름이 비어요" };
  if ([...name].length > MAX_NAME_LENGTH) return { ok: false, reason: `이름이 ${MAX_NAME_LENGTH}자를 넘어요` };
  return { ok: true, name };
}
