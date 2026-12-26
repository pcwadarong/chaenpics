import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { experimental_readRawConfig } from "wrangler";
import { checkCorsRules, deriveCorsRules } from "../staging/cors.ts";

const API = join(import.meta.dirname, "..");
const rules = JSON.parse(readFileSync(join(API, "staging/r2-cors.json"), "utf8"));
const envs = experimental_readRawConfig({ config: join(API, "wrangler.jsonc") }).rawConfig.env;
const webOrigin = String(envs?.staging?.vars?.WEB_ORIGIN);
const prodOrigin = String(envs?.prod?.vars?.WEB_ORIGIN);

/** 규칙 하나의 allowed를 일부 바꾼 사본. */
const withAllowed = (patch: Record<string, unknown>, rule: Record<string, unknown> = {}) => ({
  rules: [{ ...rules.rules[0], ...rule, allowed: { ...rules.rules[0].allowed, ...patch } }],
});

describe("staging R2 CORS 규칙", () => {
  it("커밋한 규칙은 검사를 통과하고 WEB_ORIGIN 하나, GET과 PUT만 허용한다", () => {
    expect(checkCorsRules(rules, webOrigin)).toEqual([]);
    expect(rules.rules).toHaveLength(1);
    expect(rules.rules[0].allowed.origins).toEqual([webOrigin]);
    expect(rules.rules[0].allowed.methods).toEqual(["GET", "PUT"]);
  });

  it("웹의 업로드가 실제로 보내는 헤더를 허용한다", () => {
    // 서명에 든 두 헤더는 api/src/storage.ts, content-type은 브라우저가 Blob 형식으로 붙인다.
    expect(rules.rules[0].allowed.headers).toEqual(["content-type", "if-none-match", "x-amz-checksum-sha256"]);
  });

  it.each([
    ["DELETE를 허용하면", withAllowed({ methods: ["GET", "PUT", "DELETE"] })],
    ["POST를 허용하면", withAllowed({ methods: ["GET", "PUT", "POST"] })],
    ["출처가 와일드카드면", withAllowed({ origins: ["*"] })],
    ["출처가 WEB_ORIGIN 말고도 있으면", withAllowed({ origins: [webOrigin, "https://example.com"] })],
    ["출처가 WEB_ORIGIN과 다르면", withAllowed({ origins: ["https://other.pages.dev"] })],
    ["출처 끝에 /가 붙으면", withAllowed({ origins: [`${webOrigin}/`] })],
    ["헤더가 와일드카드면", withAllowed({ headers: ["*"] })],
    ["웹이 보내지 않는 헤더를 허용하면", withAllowed({ headers: ["content-type", "authorization"] })],
    ["노출 헤더가 있으면", withAllowed({}, { exposeHeaders: ["ETag"] })],
    ["규칙이 비어 있으면", { rules: [] }],
    ["모양이 다르면", { rules: [{ allowed: { origins: webOrigin } }] }],
  ])("%s 거절해야 한다", (_, wrong) => {
    expect(checkCorsRules(wrong, webOrigin)).not.toEqual([]);
  });

  it("규칙 파일에 실제 버킷 이름이나 계정 id가 없어야 한다", () => {
    const text = readFileSync(join(API, "staging/r2-cors.json"), "utf8");
    expect(text).not.toMatch(/[0-9a-f]{32}|workers\.dev/);
  });
});

describe("prod R2 CORS 규칙", () => {
  it("staging 규칙에서 출처만 prod WEB_ORIGIN으로 바꾸고 검사를 통과한다", () => {
    const { json, problems } = deriveCorsRules(rules, prodOrigin, webOrigin);
    expect(prodOrigin).toBe("https://chaenpics-web-prod.pages.dev");
    expect(problems).toEqual([]);
    expect(json).toEqual({ rules: [{ ...rules.rules[0], allowed: { ...rules.rules[0].allowed, origins: [prodOrigin] } }] });
    // 기준 파일은 그대로다.
    expect(rules.rules[0].allowed.origins).toEqual([webOrigin]);
  });

  it("만든 규칙에 staging 출처가 남으면 거절해야 한다", () => {
    // 출처 칸 밖에 남은 staging 출처도 찾는다.
    const leftover = { rules: [{ ...rules.rules[0], note: webOrigin }] };
    expect(deriveCorsRules(leftover, prodOrigin, webOrigin).problems).toEqual([expect.stringContaining(webOrigin)]);
    // prod 출처를 staging과 같게 잘못 적어도 걸린다.
    expect(deriveCorsRules(rules, webOrigin, webOrigin).problems).not.toEqual([]);
  });

  it.each([
    ["staging 규칙이 DELETE를 허용하면", withAllowed({ methods: ["GET", "PUT", "DELETE"] })],
    ["staging 규칙의 헤더가 와일드카드면", withAllowed({ headers: ["*"] })],
    ["staging 규칙에 노출 헤더가 있으면", withAllowed({}, { exposeHeaders: ["ETag"] })],
    ["staging 규칙이 비어 있으면", { rules: [] }],
  ])("%s prod 규칙도 거절해야 한다", (_, wrong) => {
    expect(deriveCorsRules(wrong, prodOrigin, webOrigin).problems).not.toEqual([]);
  });

  it("prod 출처가 와일드카드면 거절해야 한다", () => {
    // 출처의 모양(https, 끝에 / 없음)은 test/stagingConfig.test.ts가 wrangler.jsonc에서 본다.
    expect(deriveCorsRules(rules, "*", webOrigin).problems).not.toEqual([]);
  });
});
