import { describe, expect, it } from "vitest";
import { useServer, type Json } from "./server.ts";

const server = useServer();
const { request } = server;

const rows = async (path: string): Promise<Json[]> => (await server.readAll(path)).pages.flat();
const tag = async (id: string) => (await rows("/tags")).find((row) => row.id === id);

describe("만든 날", () => {
  it("칸을 더하기 전부터 있던 태그는, 만든 날이 비어 있어야 한다", async () => {
    const tags = await rows("/tags");
    expect(tags.length).toBeGreaterThan(0);
    expect(tags.every((row) => "created_at" in row)).toBe(true);
    expect(await tag("tag-low-sun")).toMatchObject({ status: "temporary", created_at: null });
  });

  it("새 태그를 만들었을 때, 서버가 초까지만 있는 UTC로 만든 날을 넣어야 한다", async () => {
    const before = Date.now() - 1000;
    const { status, body } = await request("POST", "/tags", { kind: "topic", name: "물결" });

    expect(status).toBe(201);
    expect(body.created_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
    expect(Date.parse(body.created_at)).toBeGreaterThanOrEqual(before);
    expect(Date.parse(body.created_at)).toBeLessThanOrEqual(Date.now());
    expect((await tag(body.id))!.created_at).toBe(body.created_at);
  });

  it("반려동물을 더했을 때, 정리 대상이 아니라 만든 날을 넣지 않아야 한다", async () => {
    const { body } = await request("POST", "/people", { kind: "pet", name: "보리" });
    expect(body.created_at).toBeNull();
  });
});
