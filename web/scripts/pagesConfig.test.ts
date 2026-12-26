import { describe, expect, it } from "vitest";
import { checkAllPagesConfigs, checkPagesConfig, checkSameExceptEnv, parseJsonc } from "./pagesConfig.ts";

const config = (env: string, service = `chaenpics-api-${env}`) => ({
  name: `chaenpics-web-${env}`,
  pages_build_output_dir: "./dist",
  compatibility_date: "2026-12-01",
  services: [{ binding: "API", service }],
});

describe("레포의 Pages 설정", () => {
  it("staging은 staging Worker에, prod는 prod Worker에 붙고 나머지는 같다", () => {
    expect(checkAllPagesConfigs()).toEqual([]);
  });
});

describe("checkPagesConfig", () => {
  it("이름과 바인딩이 같은 환경이면 통과한다", () => {
    expect(checkPagesConfig(config("prod"), "prod")).toEqual([]);
    expect(checkPagesConfig(config("staging"), "staging")).toEqual([]);
  });

  it("prod 화면이 staging Worker에 붙으면 막는다", () => {
    expect(checkPagesConfig(config("prod", "chaenpics-api-staging"), "prod")).toHaveLength(1);
  });

  it("staging 화면이 prod Worker에 붙으면 막는다", () => {
    expect(checkPagesConfig(config("staging", "chaenpics-api-prod"), "staging")).toHaveLength(1);
  });

  it("로컬 이름(chaenpics-api)이나 다른 환경의 Pages 이름도 막는다", () => {
    expect(checkPagesConfig(config("prod", "chaenpics-api"), "prod")).toHaveLength(1);
    expect(checkPagesConfig(config("staging"), "prod")).toHaveLength(2);
  });

  it("바인딩이 없거나 둘이면 막는다", () => {
    expect(checkPagesConfig({ ...config("prod"), services: undefined }, "prod")).toHaveLength(1);
    const two = { ...config("prod"), services: [...config("prod").services, { binding: "OLD", service: "chaenpics-api-staging" }] };
    expect(checkPagesConfig(two, "prod")).toHaveLength(1);
  });
});

describe("checkSameExceptEnv", () => {
  it("name과 services만 다르면 통과한다", () => {
    expect(checkSameExceptEnv(config("staging"), config("prod"))).toEqual([]);
  });

  it("한쪽만 고친 값이 있으면 막는다", () => {
    expect(checkSameExceptEnv(config("staging"), { ...config("prod"), compatibility_date: "2027-01-01" })).toHaveLength(1);
  });
});

describe("parseJsonc", () => {
  it("문자열 안의 //는 주석으로 보지 않는다", () => {
    expect(parseJsonc('// 위\n{ "a": "https://x", /* 안 */ "b": 1 } // 끝')).toEqual({ a: "https://x", b: 1 });
  });

  it("문자열 안의 따옴표 이스케이프를 지나친다", () => {
    expect(parseJsonc('{ "a": "say \\"//hi\\"" }')).toEqual({ a: 'say "//hi"' });
  });
});
