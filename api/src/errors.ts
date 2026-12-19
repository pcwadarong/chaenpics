import type { ContentfulStatusCode } from "hono/utils/http-status";

/** 앱이 구분해서 처리할 수 있는 실패. 응답은 `{"error": code, ...detail}`이다. */
export class ApiError extends Error {
  constructor(
    readonly status: ContentfulStatusCode,
    readonly code: string,
    readonly detail: Record<string, unknown> = {},
  ) {
    super(code);
  }
}
