export type Env = {
  DB: D1Database;
  /** 읽기만 열어 둔다. 어떤 이름으로 받아도 파일을 지우거나 덮어쓰는 호출은 타입 검사에서 막힌다. */
  BUCKET: ReadableBucket;
  R2_BUCKET: string;
  /** 주소 전체 또는 이 Worker 기준의 경로. 로컬 R2는 wrangler dev와 같은 주소의 경로로 열린다. */
  R2_S3_ENDPOINT: string;
  R2_ACCESS_KEY_ID: string;
  R2_SECRET_ACCESS_KEY: string;
};

export type ReadableBucket = Pick<R2Bucket, "get" | "head" | "list">;

/** 로컬 시드(seed/)만 쓴다. `Env`에는 넣지 않아서 라우트는 파일을 쓸 수 없다. */
export type SeedableBucket = Pick<R2Bucket, "list" | "put">;

export type AppEnv = { Bindings: Env };
