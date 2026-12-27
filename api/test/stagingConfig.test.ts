import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { experimental_readRawConfig, unstable_readConfig } from "wrangler";
import { checkDistinctD1, clearPreviousOutputs, fillConfig, PROD_OUTPUTS, placeholders } from "../staging/fill.ts";

const API = join(import.meta.dirname, "..");
const CONFIG = join(API, "wrangler.jsonc");
const source = readFileSync(CONFIG, "utf8");

const read = (config: string, env?: string) => unstable_readConfig({ config, env }, { hideWarnings: true });

const PLACEHOLDERS = placeholders("staging");
const PROD_PLACEHOLDERS = placeholders("prod");
const fillStagingConfig = (text: string, filled: { d1Id: string; bucket: string }) => fillConfig(text, "staging", filled);

const values = { d1Id: "00000000-0000-4000-8000-000000000000", bucket: "chaenpics-staging-test" };
const prodValues = { d1Id: "11111111-1111-4111-8111-111111111111", bucket: "chaenpics-prod-test" };

/** 자리 표시자는 wrangler의 버킷 이름 검사에 막히므로, 가짜 값으로 채운 사본을 읽는다. */
function readFilled(env: "staging" | "prod") {
  const dir = mkdtempSync(join(tmpdir(), `chaenpics-${env}-test-`));
  try {
    const path = join(dir, "wrangler.jsonc");
    writeFileSync(path, env === "staging" ? fillStagingConfig(source, values) : fillConfig(source, "prod", prodValues));
    return read(path, env);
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

/**
 * staging과 prod의 Workers Logs. 대시보드에 둔 상태(로그만 켬, traces와 issues 끔)와 같아야 하고, 쿼리는 지운다.
 * staging:config, prod:config가 만드는 파일은 wrangler.jsonc를 그대로 옮기므로 채운 설정에서 본다.
 */
const OBSERVABILITY = {
  enabled: true,
  logs: { enabled: true, invocation_logs: true },
  traces: { enabled: false },
  issues: { enabled: false },
  redact_query_string: true,
};

describe("커밋한 wrangler 설정", () => {
  it("기본 환경은 그대로 로컬에만 닿아야 한다", () => {
    const local = read(CONFIG);
    expect(local.name).toBe("chaenpics-api");
    expect(local.d1_databases).toEqual([expect.objectContaining({ binding: "DB", database_id: "local" })]);
    expect(local.r2_buckets).toEqual([expect.objectContaining({ binding: "BUCKET", bucket_name: "chaenpics-local" })]);
    expect(local.triggers.crons ?? []).toEqual([]);
    expect(local.vars).toMatchObject({ LOCAL_DEV: "1", ...LOCAL_AUTH_VARS, ...LOCAL_PUSH_VARS });
    expect(local.vars).not.toHaveProperty("APNS_PRIVATE_KEY");
    // 맨 위에 두면 staging과 prod가 물려받아 두 환경의 설정이 한 곳에서 바뀐다. 환경마다 적는다.
    expect(experimental_readRawConfig({ config: CONFIG }).rawConfig.observability).toBeUndefined();
  });

  it("staging은 실제 id와 버킷 이름 대신 자리 표시자만 가져야 한다", () => {
    const staging = experimental_readRawConfig({ config: CONFIG }).rawConfig.env?.staging;
    expect(staging?.d1_databases?.[0]?.database_id).toBe(PLACEHOLDERS.d1Id);
    expect(staging?.r2_buckets?.[0]?.bucket_name).toBe(PLACEHOLDERS.bucket);
    expect(staging?.vars).toEqual({ R2_BUCKET: PLACEHOLDERS.bucket, ...STAGING_AUTH_VARS, ...PUSH_VARS });
  });

  it("값을 채운 staging은 로컬과 같은 바인딩 이름을 쓰고, 키는 secret으로만 받고, 예약 실행은 하루 한 번이어야 한다", () => {
    const staging = readFilled("staging");
    expect(staging.name).toBe("chaenpics-api-staging");
    expect(staging.d1_databases).toEqual([expect.objectContaining({ binding: "DB", database_id: values.d1Id })]);
    expect(staging.r2_buckets).toEqual([expect.objectContaining({ binding: "BUCKET", bucket_name: values.bucket })]);
    // localhost를 로그인 없이 받는 LOCAL_DEV는 로컬에만 있어야 한다.
    expect(staging.vars).toEqual({ R2_BUCKET: values.bucket, ...STAGING_AUTH_VARS, ...PUSH_VARS });
    // 서명 키와 계정 id가 든 R2 주소, 세션 서명 키, 백업 토큰은 secret으로만 넣는다.
    expect(staging.secrets?.required).toEqual(["R2_S3_ENDPOINT", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY", "SESSION_SECRET", "BACKUP_TOKEN"]);
    // 한국 시각 새벽 4시. 주기와 환경은 test/safety.test.ts가 더 넓게 본다.
    expect(staging.triggers.crons).toEqual(["0 19 * * *"]);
    expect(staging.observability).toEqual(OBSERVABILITY);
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

/** prod의 로그인 공개 값. 앱 번들 id와 Services ID는 staging과 같고, 웹 주소만 prod Pages다. */
const PROD_AUTH_VARS = { ...STAGING_AUTH_VARS, WEB_ORIGIN: "https://chaenpics-web-prod.pages.dev" };

describe("커밋한 wrangler 설정의 prod", () => {
  it("prod는 실제 id와 버킷 이름 대신 자리 표시자만 가져야 한다", () => {
    const prod = experimental_readRawConfig({ config: CONFIG }).rawConfig.env?.prod;
    expect(prod?.d1_databases?.[0]?.database_id).toBe(PROD_PLACEHOLDERS.d1Id);
    expect(prod?.r2_buckets?.[0]?.bucket_name).toBe(PROD_PLACEHOLDERS.bucket);
    expect(prod?.vars).toEqual({ R2_BUCKET: PROD_PLACEHOLDERS.bucket, ...PROD_AUTH_VARS, ...PUSH_VARS });
  });

  it("값을 채운 prod는 자기 이름과 DB를 쓰고, 키는 secret으로만 받고, 예약 실행과 LOCAL_DEV가 없어야 한다", () => {
    const prod = readFilled("prod");
    expect(prod.name).toBe("chaenpics-api-prod");
    expect(prod.workers_dev).toBe(true);
    expect(prod.preview_urls).toBe(false);
    expect(prod.d1_databases).toEqual([expect.objectContaining({ binding: "DB", database_name: "chaenpics-prod", database_id: prodValues.d1Id })]);
    expect(prod.r2_buckets).toEqual([expect.objectContaining({ binding: "BUCKET", bucket_name: prodValues.bucket })]);
    expect(prod.vars).toEqual({ R2_BUCKET: prodValues.bucket, ...PROD_AUTH_VARS, ...PUSH_VARS });
    expect(prod.vars).not.toHaveProperty("LOCAL_DEV");
    expect(prod.secrets?.required).toEqual(["R2_S3_ENDPOINT", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY", "SESSION_SECRET", "BACKUP_TOKEN"]);
    // 휴지통 비우기를 prod에서 켜는 일은 따로 한다. test/safety.test.ts도 본다.
    expect(prod.triggers.crons ?? []).toEqual([]);
    expect(prod.observability).toEqual(OBSERVABILITY);
  });

  it("prod의 WEB_ORIGIN은 prod Pages의 https 출처 그대로여야 한다", () => {
    const vars = experimental_readRawConfig({ config: CONFIG }).rawConfig.env?.prod?.vars ?? {};
    const webOrigin = String(vars.WEB_ORIGIN);
    const origin = new URL(webOrigin);
    expect(origin.origin).toBe(webOrigin);
    expect(origin.protocol).toBe("https:");
    expect(origin.hostname).toBe("chaenpics-web-prod.pages.dev");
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
    ["버킷 이름에 prod도 있으면", { ...values, bucket: "chaenpics-staging-prod" }],
    ["prod 버킷 이름이면", { ...values, bucket: prodValues.bucket }],
    ["D1 id가 비었으면", { ...values, d1Id: "" }],
    ["D1 id가 자리 표시자 그대로면", { ...values, d1Id: PLACEHOLDERS.d1Id }],
  ])("%s 거절해야 한다", (_, wrong) => {
    expect(() => fillStagingConfig(source, wrong)).toThrow();
  });

  it("설정에 자리 표시자가 없으면 거절해야 한다", () => {
    expect(() => fillStagingConfig(source.replaceAll(PLACEHOLDERS.d1Id, "local"), values)).toThrow(PLACEHOLDERS.d1Id);
  });
});

describe("fillConfig prod", () => {
  const fillProd = (text: string, filled: { d1Id: string; bucket: string }) => fillConfig(text, "prod", filled);

  it("prod 자리 표시자만 실제 값으로 바꾸고 staging과 로컬 설정은 건드리지 않아야 한다", () => {
    const filled = fillProd(source, prodValues);
    expect(filled).not.toContain(PROD_PLACEHOLDERS.prefix);
    expect(filled).toContain(PLACEHOLDERS.bucket);
    expect(filled).toContain(PLACEHOLDERS.d1Id);
    expect(filled.split(prodValues.bucket)).toHaveLength(3);
    expect(filled).toContain(`"database_id": "${prodValues.d1Id}"`);
    expect(filled.replaceAll(prodValues.bucket, PROD_PLACEHOLDERS.bucket).replace(prodValues.d1Id, PROD_PLACEHOLDERS.d1Id)).toBe(source);
  });

  it.each([
    ["버킷 이름에 prod가 없으면", { ...prodValues, bucket: "chaenpics" }],
    ["staging 버킷 이름이면", { ...prodValues, bucket: values.bucket }],
    ["버킷 이름에 staging도 있으면", { ...prodValues, bucket: "chaenpics-prod-staging" }],
    ["로컬 버킷 이름이면", { ...prodValues, bucket: "chaenpics-local" }],
    ["버킷 이름이 비었으면", { ...prodValues, bucket: "" }],
    ["D1 id가 비었으면", { ...prodValues, d1Id: "" }],
    ["D1 id가 자리 표시자 그대로면", { ...prodValues, d1Id: PROD_PLACEHOLDERS.d1Id }],
    ["D1 id가 로컬이면", { ...prodValues, d1Id: "local" }],
  ])("%s 거절해야 한다", (_, wrong) => {
    expect(() => fillProd(source, wrong)).toThrow();
  });

  it("설정에 prod 자리 표시자가 없으면 거절해야 한다", () => {
    expect(() => fillProd(source.replaceAll(PROD_PLACEHOLDERS.bucket, "chaenpics-local"), prodValues)).toThrow(PROD_PLACEHOLDERS.bucket);
  });
});

describe("prod:config의 안전장치", () => {
  it("prod는 지난번에 만든 두 파일만 지우고, staging은 아무것도 지우지 않아야 한다", () => {
    const dir = mkdtempSync(join(tmpdir(), "chaenpics-outputs-test-"));
    try {
      const others = ["wrangler.staging.local.jsonc", "wrangler.jsonc"];
      for (const file of [...PROD_OUTPUTS, ...others]) writeFileSync(join(dir, file), "old");
      clearPreviousOutputs(dir, "staging");
      expect(readdirSync(dir).sort()).toEqual([...PROD_OUTPUTS, ...others].sort());
      clearPreviousOutputs(dir, "prod");
      expect(readdirSync(dir).sort()).toEqual([...others].sort());
      // 이미 없어도 멈추지 않는다.
      clearPreviousOutputs(dir, "prod");
      expect(PROD_OUTPUTS.some((file) => existsSync(join(dir, file)))).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("prod D1 id가 셸의 staging D1 id와 같으면 id를 찍지 않고 거절해야 한다", () => {
    const same = { CHAENPICS_STAGING_D1_ID: prodValues.d1Id, CHAENPICS_PROD_D1_ID: prodValues.d1Id };
    expect(() => checkDistinctD1("prod", same)).toThrow(/CHAENPICS_STAGING_D1_ID/);
    try {
      checkDistinctD1("prod", same);
    } catch (error) {
      expect(String(error)).not.toContain(prodValues.d1Id);
    }
    // 다르거나 staging 변수가 없으면 지나간다. staging 설정을 만들 때는 견주지 않는다.
    expect(() => checkDistinctD1("prod", { ...same, CHAENPICS_STAGING_D1_ID: values.d1Id })).not.toThrow();
    expect(() => checkDistinctD1("prod", { CHAENPICS_PROD_D1_ID: prodValues.d1Id })).not.toThrow();
    expect(() => checkDistinctD1("staging", same)).not.toThrow();
  });
});
