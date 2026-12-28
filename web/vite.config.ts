import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

/** `npm run dev`가 띄우는 로컬 api(`api/`의 `wrangler dev --local`). 포트를 바꿔 띄웠으면 `LOCAL_API`로 알려준다. */
const LOCAL_API = process.env.LOCAL_API ?? "http://localhost:8787";

export default defineConfig({
  // 이 브라우저에 남긴 사진 정보가 어느 서버의 것인지 가리는 데 쓴다(src/main.ts의 SERVER). 개발 서버에서만 읽는다.
  define: { __LOCAL_API__: JSON.stringify(LOCAL_API) },
  server: {
    proxy: {
      // 브라우저는 개발 서버(같은 출처)의 /api로 부르고, 개발 서버가 로컬 api로 넘긴다.
      // api에 CORS를 더하지 않으려는 것이다. Host는 바꾸지 않아서 api의 localhost 검사를 그대로 통과한다.
      "/api": { target: LOCAL_API, rewrite: (path) => path.replace(/^\/api/, "") },
      // 로컬 api는 파일을 받을 서명된 주소를 요청한 Host(이 개발 서버) 아래의 이 경로로 준다(api/wrangler.jsonc의 R2_S3_ENDPOINT).
      // Host를 바꾸면 서명이 맞지 않아 그대로 로컬 R2로 넘긴다.
      "/cdn-cgi/local/r2/": { target: LOCAL_API },
    },
    // 글꼴은 앱과 같은 파일을 쓴다. 레포에 두 벌 두지 않으려고 그 폴더만 더 읽게 한다.
    // 사진 편집 고정값은 브라우저 확인 화면(src/testing/photoEditCheck.html)이 읽는다(docs/PHOTO_EDIT.md 4-3).
    fs: {
      allow: [
        fileURLToPath(new URL(".", import.meta.url)),
        fileURLToPath(new URL("../ios/Chaenpics/Resources/Fonts", import.meta.url)),
        fileURLToPath(new URL("../docs/fixtures", import.meta.url)),
      ],
    },
  },
  test: { environment: "node" },
});
