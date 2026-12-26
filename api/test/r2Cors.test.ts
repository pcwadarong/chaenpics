import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { experimental_readRawConfig } from "wrangler";
import { checkCorsRules } from "../staging/cors.ts";

const API = join(import.meta.dirname, "..");
const rules = JSON.parse(readFileSync(join(API, "staging/r2-cors.json"), "utf8"));
const webOrigin = String(experimental_readRawConfig({ config: join(API, "wrangler.jsonc") }).rawConfig.env?.staging?.vars?.WEB_ORIGIN);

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
