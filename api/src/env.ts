export type Env = {
  DB: D1Database;
  /** 읽기만 열어 둔다. 어떤 이름으로 받아도 파일을 지우거나 덮어쓰는 호출은 타입 검사에서 막힌다. */
  BUCKET: ReadableBucket;
  R2_BUCKET: string;
  /** 주소 전체 또는 이 Worker 기준의 경로. 로컬 R2는 wrangler dev와 같은 주소의 경로로 열린다. */
  R2_S3_ENDPOINT: string;
  R2_ACCESS_KEY_ID: string;
  R2_SECRET_ACCESS_KEY: string;
  /** 로컬 설정에만 "1"이다. 이 값이 있고 주소가 localhost일 때만 로그인 없이 받는다(session.ts). */
  LOCAL_DEV?: string;
} & AuthEnv;

/** 로그인과 세션에 쓰는 값. 이름과 넣는 곳은 docs/APPLE.md "값이 어디로 가나". */
export type AuthEnv = {
  /** 앱이 받은 identity token의 `aud`. */
  APPLE_BUNDLE_ID: string;
  /** 웹이 받은 identity token의 `aud`. 비어 있으면 웹 로그인을 모두 거절한다. */
  APPLE_SERVICES_ID: string;
  /** 웹 뷰어의 출처(`https://호스트`). 웹 세션의 쓰기 요청은 `Origin`이 이 값과 같아야 한다. 비어 있으면 모두 거절한다. */
  WEB_ORIGIN: string;
  /** 통과시킬 Apple 계정의 `sub`. 비어 있으면 모든 로그인을 거절한다(docs/APPLE.md 8번). */
  OWNER_APPLE_SUB?: string;
  /** 세션 토큰의 HMAC 키. 비었거나 짧으면 세션을 만들지도 받지도 않는다. */
  SESSION_SECRET?: string;
  /** 맥의 백업 스크립트 토큰. `POST /backups`만 통과한다. 비어 있으면 아무것도 통과하지 않는다. */
  BACKUP_TOKEN?: string;
} & PushEnv;

/** 애플 푸시에 쓰는 값(docs/APPLE.md 6번, 7번). 하나라도 비어 있으면 알림을 판정만 하고 보내지 않는다(src/apns.ts). */
export type PushEnv = {
  /** APNs 키의 Key ID(10자). 공개 값이다. */
  APNS_KEY_ID?: string;
  /** Apple Developer 팀 id(10자). 공개 값이다. */
  APPLE_TEAM_ID?: string;
  /** `.p8` 파일의 내용. secret으로만 넣고 로그에 남기지 않는다. */
  APNS_PRIVATE_KEY?: string;
};

export type ReadableBucket = Pick<R2Bucket, "head" | "list">;

/**
 * 이 버킷이 어느 환경의 것인지 적은 글자 파일. 휴지통 비우기가 DB의 `environment`와 견준다(jobs/purgeTrash.ts).
 * 로컬은 시드가, staging과 prod는 소유자가 손으로 넣는다(docs/STAGING.md 12번). Worker와 앱은 읽기만 한다.
 * 시드(node가 바로 읽는다)도 쓰는 값이라 타입만 있는 이 파일에 둔다.
 */
export const ENVIRONMENT_KEY = "meta/environment";

/** 로컬 시드(seed/)만 쓴다. `Env`에는 넣지 않아서 라우트는 파일을 쓸 수 없다. */
export type SeedableBucket = Pick<R2Bucket, "list" | "put">;

/** `client`는 세션이 확인한 쪽이다(`requireSession`). 로컬 설정의 localhost와 `BACKUP_TOKEN`으로 온 요청에는 없다. */
export type AppEnv = { Bindings: Env; Variables: { client?: "app" | "web" } };
