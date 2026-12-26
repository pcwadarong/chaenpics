// Pages 설정 두 벌(staging, prod)이 제 환경의 Worker에만 붙는지 본다.
// prod 화면이 staging Worker로, staging 화면이 prod Worker로 붙은 채 올라가면 로그인과 쓰기가 다른 DB로 간다.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export type PagesEnv = "staging" | "prod";

const WEB = fileURLToPath(new URL("..", import.meta.url));

/** 환경마다 레포에 둔 설정 파일. staging은 `wrangler pages deploy`가 web/에서 바로 읽는 기본 파일이다. */
export const PAGES_CONFIG_FILES: Record<PagesEnv, string> = {
  staging: join(WEB, "wrangler.jsonc"),
  prod: join(WEB, "wrangler.prod.jsonc"),
};

/** wrangler 설정의 주석(`//`, `/* *\/`)을 지우고 읽는다. 끝의 쉼표는 받지 않는다. web은 wrangler를 의존성으로 두지 않아 직접 읽는다. */
export function parseJsonc(text: string): unknown {
  let json = "";
  let inString = false;
  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    if (inString) {
      json += char;
      if (char === "\\") json += text[++i] ?? "";
      else if (char === '"') inString = false;
    } else if (char === '"') {
      inString = true;
      json += char;
    } else if (char === "/" && text[i + 1] === "/") {
      while (i < text.length && text[i] !== "\n") i++;
      json += "\n";
    } else if (char === "/" && text[i + 1] === "*") {
      const end = text.indexOf("*/", i + 2);
      if (end < 0) throw new Error("닫히지 않은 /* 주석이 있어요");
      i = end + 1;
    } else {
      json += char;
    }
  }
  return JSON.parse(json);
}

export function readPagesConfig(env: PagesEnv): unknown {
  return parseJsonc(readFileSync(PAGES_CONFIG_FILES[env], "utf8"));
}

/** 이름은 `chaenpics-web-<환경>`, 바인딩은 `API` 하나가 `chaenpics-api-<환경>`을 가리켜야 한다. 비어 있으면 통과. */
export function checkPagesConfig(config: unknown, env: PagesEnv): string[] {
  const problems: string[] = [];
  const { name, services } = (config ?? {}) as { name?: unknown; services?: unknown };
  if (name !== `chaenpics-web-${env}`) problems.push(`${env}: name이 ${JSON.stringify(name)}예요. chaenpics-web-${env}여야 해요`);
  const expected = [{ binding: "API", service: `chaenpics-api-${env}` }];
  if (JSON.stringify(services) !== JSON.stringify(expected)) {
    problems.push(`${env}: services가 ${JSON.stringify(services)}예요. ${JSON.stringify(expected)}여야 해요`);
  }
  return problems;
}

/** 두 설정은 name과 services만 달라야 한다. 한쪽에만 고친 값(호환 날짜, 출력 폴더)이 있으면 두 환경이 다르게 돈다. */
export function checkSameExceptEnv(staging: unknown, prod: unknown): string[] {
  const rest = (config: unknown) => {
    const { name: _name, services: _services, ...others } = (config ?? {}) as Record<string, unknown>;
    return JSON.stringify(Object.entries(others).sort(([a], [b]) => a.localeCompare(b)));
  };
  return rest(staging) === rest(prod) ? [] : ["staging과 prod 설정이 name, services 말고도 달라요. 두 파일을 같이 고쳐 주세요"];
}

export function checkAllPagesConfigs(): string[] {
  const staging = readPagesConfig("staging");
  const prod = readPagesConfig("prod");
  return [...checkPagesConfig(staging, "staging"), ...checkPagesConfig(prod, "prod"), ...checkSameExceptEnv(staging, prod)];
}
