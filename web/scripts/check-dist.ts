// 배포 빌드(dist)에 개발 전용 가짜 로그인이 들어가지 않았는지 본다. `npm run build`가 빌드 뒤에 돌린다.
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { DEV_LOGIN_MARKER } from "../src/auth/devLogin.ts";

// DIST는 이 검사가 새는 빌드를 잡는지 확인할 때만 바꾼다(README "가짜 로그인").
const DIST = process.env.DIST ?? fileURLToPath(new URL("../dist", import.meta.url));
const FORBIDDEN = [DEV_LOGIN_MARKER, "devLogin", "devSession"];

const files = readdirSync(DIST, { recursive: true, encoding: "utf8" }).filter((file) => /\.(js|html|css|map)$/.test(file));
if (files.length === 0) throw new Error(`${DIST}에 검사할 파일이 없어요. 빌드가 끝났는지 보세요`);

const leaks = files.flatMap((file) => {
  const text = readFileSync(join(DIST, file), "utf8");
  return FORBIDDEN.filter((word) => text.includes(word)).map((word) => `${file}: ${word}`);
});
if (leaks.length > 0) {
  console.error(`배포 빌드에 개발 전용 가짜 로그인이 들어갔어요.\n${leaks.join("\n")}`);
  process.exit(1);
}
console.log(`배포 빌드 ${files.length}개 파일에 개발 전용 가짜 로그인이 없어요.`);
