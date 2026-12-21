import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

/** `npm run dev`가 띄우는 로컬 api(`api/`의 `wrangler dev --local`). */
const LOCAL_API = "http://localhost:8787";

export default defineConfig({
  server: {
    // 브라우저는 개발 서버(같은 출처)의 /api로 부르고, 개발 서버가 로컬 api로 넘긴다.
    // api에 CORS를 더하지 않으려는 것이다. Host는 바꾸지 않아서 api의 localhost 검사를 그대로 통과한다.
    proxy: { "/api": { target: LOCAL_API, rewrite: (path) => path.replace(/^\/api/, "") } },
    // 글꼴은 앱과 같은 파일을 쓴다. 레포에 두 벌 두지 않으려고 그 폴더만 더 읽게 한다.
    fs: {
      allow: [fileURLToPath(new URL(".", import.meta.url)), fileURLToPath(new URL("../ios/Chaenpics/Resources/Fonts", import.meta.url))],
    },
  },
  test: { environment: "node" },
});
