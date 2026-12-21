/**
 * 로컬 개발 전용 가짜 로그인. 로컬 api에는 로그인이 없어서(#18 전) 아무 헤더도 붙이지 않고 "로그인한 상태"만 흉내 낸다.
 * `main.ts`가 `import.meta.env.DEV`일 때만 불러서 배포 빌드에는 들어가지 않는다. `scripts/check-dist.ts`가 아래 표시로 확인한다.
 */
export const DEV_LOGIN_MARKER = "chaenpics-dev-fake-login";

export const devSession = { label: `로컬 개발 · ${DEV_LOGIN_MARKER}`, headers: (): Record<string, string> => ({}) };
