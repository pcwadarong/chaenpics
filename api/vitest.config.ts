import { defineConfig } from "vitest/config";

// 테스트마다 로컬 서버를 빈 저장소로 다시 띄운다. 느린 CI에서도 넘기지 않게 넉넉히 둔다.
export default defineConfig({ test: { testTimeout: 20_000, hookTimeout: 60_000 } });
