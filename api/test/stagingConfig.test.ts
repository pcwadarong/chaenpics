import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { experimental_readRawConfig, unstable_readConfig } from "wrangler";
import { fillStagingConfig, PLACEHOLDERS } from "../staging/fill.ts";

const API = join(import.meta.dirname, "..");
const CONFIG = join(API, "wrangler.jsonc");
const source = readFileSync(CONFIG, "utf8");

const read = (config: string, env?: string) => unstable_readConfig({ config, env }, { hideWarnings: true });

const values = { d1Id: "00000000-0000-4000-8000-000000000000", bucket: "chaenpics-staging-test" };

/** 자리 표시자는 wrangler의 버킷 이름 검사에 막히므로, 가짜 값으로 채운 사본을 읽는다. */
function readFilledStaging() {
  const dir = mkdtempSync(join(tmpdir(), "chaenpics-staging-test-"));
  try {
    const path = join(dir, "wrangler.jsonc");
    writeFileSync(path, fillStagingConfig(source, values));
    return read(path, "staging");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** 로컬의 로그인 값. Apple은 localhost를 받지 않아 웹 로그인 값은 비워 둔다. */
const LOCAL_AUTH_VARS = { APPLE_BUNDLE_ID: "com.pcwadarong.chaenpics", APPLE_SERVICES_ID: "", WEB_ORIGIN: "" };

/** staging의 로그인 공개 값(docs/APPLE.md 4번, docs/STAGING.md 9번). 대시보드가 아니라 여기에 커밋해야 배포가 지우지 않는다. */
const STAGING_AUTH_VARS = {
  APPLE_BUNDLE_ID: "com.pcwadarong.chaenpics",
  APPLE_SERVICES_ID: "com.pcwadarong.chaenpics.web",
  WEB_ORIGIN: "https://chaenpics-web-staging.pages.dev",
};

/** 로컬은 푸시를 보내지 않으니 비워 둔다. */
const LOCAL_PUSH_VARS = { APNS_KEY_ID: "", APPLE_TEAM_ID: "" };

/** staging의 푸시 공개 값(Key ID, Team ID). 키(`APNS_PRIVATE_KEY`)는 vars에 두지 않고 secret으로만 넣는다. */
const PUSH_VARS = { APNS_KEY_ID: "2W2HAJ3XJR", APPLE_TEAM_ID: "R829AGX289" };

describe("커밋한 wrangler 설정", () => {
  it("기본 환경은 그대로 로컬에만 닿아야 한다", () => {
    const local = read(CONFIG);
    expect(local.name).toBe("chaenpics-api");
    expect(local.d1_databases).toEqual([expect.objectContaining({ binding: "DB", database_id: "local" })]);
    expect(local.r2_buckets).toEqual([expect.objectContaining({ binding: "BUCKET", bucket_name: "chaenpics-local" })]);
    expect(local.triggers.crons ?? []).toEqual([]);
    expect(local.vars).toMatchObject({ LOCAL_DEV: "1", ...LOCAL_AUTH_VARS, ...LOCAL_PUSH_VARS });
    expect(local.vars).not.toHaveProperty("APNS_PRIVATE_KEY");
  });

  it("staging은 실제 id와 버킷 이름 대신 자리 표시자만 가져야 한다", () => {
    const staging = experimental_readRawConfig({ config: CONFIG }).rawConfig.env?.staging;
    expect(staging?.d1_databases?.[0]?.database_id).toBe(PLACEHOLDERS.d1Id);
    expect(staging?.r2_buckets?.[0]?.bucket_name).toBe(PLACEHOLDERS.bucket);
    expect(staging?.vars).toEqual({ R2_BUCKET: PLACEHOLDERS.bucket, ...STAGING_AUTH_VARS, ...PUSH_VARS });
  });

  it("값을 채운 staging은 로컬과 같은 바인딩 이름을 쓰고, 키는 secret으로만 받고, 예약 실행은 하루 한 번이어야 한다", () => {
    const staging = readFilledStaging();
    expect(staging.name).toBe("chaenpics-api-staging");
    expect(staging.d1_databases).toEqual([expect.objectContaining({ binding: "DB", database_id: values.d1Id })]);
    expect(staging.r2_buckets).toEqual([expect.objectContaining({ binding: "BUCKET", bucket_name: values.bucket })]);
    // localhost를 로그인 없이 받는 LOCAL_DEV는 로컬에만 있어야 한다.
    expect(staging.vars).toEqual({ R2_BUCKET: values.bucket, ...STAGING_AUTH_VARS, ...PUSH_VARS });
    // 서명 키와 계정 id가 든 R2 주소, 세션 서명 키, 백업 토큰은 secret으로만 넣는다.
    expect(staging.secrets?.required).toEqual(["R2_S3_ENDPOINT", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY", "SESSION_SECRET", "BACKUP_TOKEN"]);
    // 한국 시각 새벽 4시. 주기와 환경은 test/safety.test.ts가 더 넓게 본다.
    expect(staging.triggers.crons).toEqual(["0 19 * * *"]);
  });

  it("계정 id나 실제 D1 id처럼 생긴 값이 없어야 한다", () => {
    expect(source).not.toMatch(/account_id/);
    expect(source).not.toMatch(/[0-9a-f]{32}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/);
  });

  it("Worker 주소와 메일 주소가 없어야 한다", () => {
    // workers.dev 서브도메인은 계정을 가리켜서 레포에 두지 않는다(docs/STAGING.md). 웹 주소(*.pages.dev)는 공개 값이다.
    expect(source).not.toMatch(/\.workers\.dev/);
    expect(source).not.toMatch(/[\w.+-]+@[\w-]+\.[\w.]+/);
  });

  it("staging의 WEB_ORIGIN은 Pages의 바뀌지 않는 https 출처 그대로여야 한다", () => {
    // 시험 안의 기대값이 아니라 커밋한 설정 파일의 값을 읽는다.
    const vars = experimental_readRawConfig({ config: CONFIG }).rawConfig.env?.staging?.vars ?? {};
    const webOrigin = String(vars.WEB_ORIGIN);
    // 브라우저가 보내는 Origin과 글자까지 같아야 한다. 끝의 /, 경로, 배포마다 바뀌는 <해시>. 주소면 웹의 쓰기가 모두 403이다.
    const origin = new URL(webOrigin);
    expect(origin.origin).toBe(webOrigin);
    expect(origin.protocol).toBe("https:");
    expect(origin.hostname).toBe("chaenpics-web-staging.pages.dev");
    // Services ID는 앱 번들 id와 달라야 웹 토큰과 앱 토큰을 aud로 가를 수 있다.
    expect(vars.APPLE_SERVICES_ID).toEqual(expect.any(String));
    expect(vars.APPLE_SERVICES_ID).not.toBe("");
    expect(vars.APPLE_SERVICES_ID).not.toBe(vars.APPLE_BUNDLE_ID);
  });
});

describe("fillStagingConfig", () => {
  it("staging 자리 표시자만 실제 값으로 바꾸고 로컬 설정은 건드리지 않아야 한다", () => {
    const filled = fillStagingConfig(source, values);
    expect(filled).not.toContain("__CHAENPICS_STAGING_");
    expect(filled.split(values.bucket)).toHaveLength(3);
    expect(filled).toContain(`"database_id": "${values.d1Id}"`);
    expect(filled.replaceAll(values.bucket, PLACEHOLDERS.bucket).replace(values.d1Id, PLACEHOLDERS.d1Id)).toBe(source);
  });

  it.each([
    ["D1 id가 uuid가 아니면", { ...values, d1Id: "local" }],
    ["D1 id가 대문자면", { ...values, d1Id: "ABCDEF00-0000-4000-8000-000000000000" }],
    ["버킷 이름에 대문자가 있으면", { ...values, bucket: "Chaenpics-staging" }],
    ["버킷 이름이 하이픈으로 끝나면", { ...values, bucket: "chaenpics-staging-" }],
    ["버킷 이름에 staging이 없으면", { ...values, bucket: "chaenpics" }],
    ["로컬 버킷 이름이면", { ...values, bucket: "chaenpics-local" }],
  ])("%s 거절해야 한다", (_, wrong) => {
    expect(() => fillStagingConfig(source, wrong)).toThrow();
  });

  it("설정에 자리 표시자가 없으면 거절해야 한다", () => {
    expect(() => fillStagingConfig(source.replaceAll(PLACEHOLDERS.d1Id, "local"), values)).toThrow(PLACEHOLDERS.d1Id);
  });
});
