import { z } from "zod";
import { ApiError } from "./errors.ts";

/** iOS의 `.iso8601` 디코딩은 초 아래 자리가 있으면 실패한다. 초까지만 있는 UTC 시각만 받고 준다. */
export const utcTime = z.iso.datetime({ precision: 0 });

export function toUtcSeconds(milliseconds: number): string {
  return new Date(milliseconds).toISOString().replace(/\.\d{3}Z$/, "Z");
}

export const nowUtc = () => toUtcSeconds(Date.now());

export async function parseBody<T>(request: Request, schema: z.ZodType<T>): Promise<T> {
  // 다른 사이트는 JSON 요청을 허락 없이 보낼 수 없지만, text/plain으로는 보낼 수 있다.
  const type = request.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();
  if (type !== "application/json") throw new ApiError(415, "json_required");
  const body: unknown = await request.json().catch(() => {
    throw new ApiError(400, "invalid_json");
  });
  const result = schema.safeParse(body);
  if (result.success) return result.data;
  throw new ApiError(400, "invalid_body", {
    issues: result.error.issues.map(({ path, message }) => ({ path: path.join("."), message })),
  });
}
