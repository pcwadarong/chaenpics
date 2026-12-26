/**
 * 이 컴퓨터(127.0.0.1)에 띄우는 가짜 API. 받은 요청을 모두 기록해서, 쿠키가 어디로 갔는지 시험이 본다.
 */
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";

export type Recorded = {
  method: string;
  url: string;
  cookie: string | undefined;
  origin: string | undefined;
  /** 받은 헤더 전부(이름은 소문자)와 본문. 올리기 시험이 R2로 간 것을 본다. */
  headers: Record<string, string | string[] | undefined>;
  body: Buffer;
};

export type FakeServer = {
  url: string;
  requests: Recorded[];
  close(): Promise<void>;
};

export type Reply = { status?: number; body?: unknown; text?: string; headers?: Record<string, string | string[]> };

export async function startFakeServer(handle: (request: Recorded) => Reply | Promise<Reply>): Promise<FakeServer> {
  const requests: Recorded[] = [];
  const server = createServer(async (req: IncomingMessage, res: ServerResponse) => {
    const chunks: Buffer[] = [];
    for await (const chunk of req) chunks.push(chunk as Buffer);
    const recorded = { method: req.method ?? "", url: req.url ?? "", cookie: req.headers.cookie, origin: req.headers.origin, headers: { ...req.headers }, body: Buffer.concat(chunks) };
    requests.push(recorded);
    const reply = await handle(recorded);
    for (const [name, value] of Object.entries(reply.headers ?? {})) res.setHeader(name, value);
    if (reply.text === undefined && !res.hasHeader("content-type")) res.setHeader("content-type", "application/json");
    res.statusCode = reply.status ?? 200;
    res.end(reply.text ?? JSON.stringify(reply.body ?? {}));
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  return {
    url: `http://127.0.0.1:${port}`,
    requests,
    close: () =>
      new Promise((resolve) => {
        server.closeAllConnections();
        server.close(() => resolve());
      }),
  };
}

/** 쿼리의 cursor. 없으면 null. */
export const cursorOf = (url: string) => new URL(url, "http://x").searchParams.get("cursor");
export const pathOf = (url: string) => new URL(url, "http://x").pathname;
