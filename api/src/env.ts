export type Env = {
  DB: D1Database;
  BUCKET: R2Bucket;
  R2_BUCKET: string;
  /** 주소 전체 또는 이 Worker 기준의 경로. 로컬 R2는 wrangler dev와 같은 주소의 경로로 열린다. */
  R2_S3_ENDPOINT: string;
  R2_ACCESS_KEY_ID: string;
  R2_SECRET_ACCESS_KEY: string;
};

export type AppEnv = { Bindings: Env };
