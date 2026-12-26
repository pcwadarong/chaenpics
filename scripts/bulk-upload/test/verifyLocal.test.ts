/**
 * 연습 폴더(`make-sample`)를 진짜 API(`wrangler dev --local`, 로그인 켬)에 `node bulk.ts upload`로 올린 뒤 `node bulk.ts verify`를 돌린다.
 * "모두 N = ..."이 맞아떨어지는지, 폰에서 옮기거나 지운 사진과 라이브를 끈 사진을 어떻게 세는지, verify가 서버에 쓰지 않는지 본다.
 * 가짜 파일만 쓰고 staging과 prod에는 닿지 않는다. 띄운 서버는 그 프로세스 묶음(PID)만 끈다.
 */
import { readdir, readFile, rm } from "node:fs/promises";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ServerPhoto } from "../src/compare.ts";
import { makeSample } from "../src/sample.ts";
import { openClient, parseServer, readAll, type Server } from "../src/server.ts";
import { type Run, runBulkSteps } from "./bulkRun.ts";
import { canRunLocalApi, type LocalApi, startLocalApi } from "./localApi.ts";

describe.skipIf(!canRunLocalApi)("node bulk.ts verify (로컬 wrangler dev, 로그인 켬)", () => {
  let api: LocalApi;
  let root: string;
  let reports: string;

  const client = () => openClient(parseServer(api.url) as Server, api.cookie);
  const serverState = async () => ({
    photos: (await readAll(client(), "GET /photos")).items as ServerPhoto[],
    trash: (await readAll(client(), "GET /photos/trash")).items as ServerPhoto[],
    folders: (await readAll(client(), "GET /folders")).items,
  });
  const env = () => ({ LOCALAPPDATA: api.base });
  const login = { when: "값을 붙여 넣고 Enter", send: "" };
  const runVerify = (): Promise<Run> =>
    runBulkSteps(["verify", root, "--server", api.url, "--report-dir", reports], [{ ...login, send: `${api.cookie}\n` }], env());
  const photoOf = async (name: string) => {
    const photos = (await serverState()).photos as (ServerPhoto & { file_name: string })[];
    return photos.find((p) => p.file_name === name)!;
  };

  beforeAll(async () => {
    api = await startLocalApi({ login: true });
    root = path.join(api.base, "연습 사진");
    reports = path.join(api.base, "보고서");
    expect(await makeSample(root)).toBe(0);
  }, 180_000);

  afterAll(async () => {
    await api?.stop();
    if (api !== undefined) await rm(api.base, { recursive: true, force: true });
  }, 30_000);

  it("연습 폴더를 다 올린 뒤 모두 9가 맞아떨어지고, verify는 서버의 목록을 바꾸지 않는다", async () => {
    const uploaded = await runBulkSteps(
      ["upload", root, "--server", api.url, "--report-dir", reports],
      [{ ...login, send: `${api.cookie}\n` }, { when: "올릴 장 수를 그대로 쳐 주세요 (5)", send: "5\n" }],
      env(),
    );
    expect(uploaded.stdout, uploaded.stderr).toContain("합계: 훑은 항목 9개 = 올림 6 + 건너뜀 2 + 못 올림 1");

    const before = await serverState();
    const result = await runVerify();
    expect(result.stdout).toContain(
      "모두 9 = 계획한 폴더 5 + 다른 폴더 0 + 같은 사진 1 + 라이브 영상 1 + 묶음 다름 0 + 휴지통 0 + 서버에 없음 0 + 올릴 수 없음 1 + 사진 아님 1",
    );
    expect(result.stdout).toContain("원본을 지워도 된다는 뜻이 아니에요");
    expect(result.stdout).toContain("붙여 넣은 로그인 값은 이 창이 끝나면");
    // 앱이 열지 못하는 WebM 하나가 서버에 없어서 1로 끝난다.
    expect(result.code, result.stderr).toBe(1);
    expect(await serverState()).toEqual(before);

    const missingCsv = (await readdir(reports)).find((name) => name.startsWith("확인-서버에-없음-"))!;
    const lines = (await readFile(path.join(reports, missingCsv), "utf8")).split("\r\n").filter((line) => line !== "");
    expect(lines[0]).toBe("\uFEFF확인,컴퓨터 경로,이유,서버 사진 id");
    expect(lines.slice(1).map((line) => line.split(",")[0])).toEqual(["사진 아님", "올릴 수 없던 파일"]);
  }, 240_000);

  it("폰에서 옮긴 사진은 다른 폴더로, 휴지통 사진은 휴지통으로, 라이브를 끈 사진의 영상은 서버에 없음으로 센다", async () => {
    const jeju = await photoOf("IMG_0102.jpg");
    const blog = await photoOf("IMG_0301.jpg");
    const live = await photoOf("IMG_0103.HEIC");
    expect((await api.api("PATCH", "/photos", { photos: [{ id: jeju.id, set: { folder_id: "folder-inbox" } }] })).status).toBe(200);
    expect((await api.api("POST", "/photos/trash", { photo_ids: [blog.id] })).status).toBe(200);
    expect((await api.api("POST", "/photos/live-off", { photo_ids: [live.id] })).status).toBe(200);

    const result = await runVerify();
    expect(result.stdout).toContain(
      "모두 9 = 계획한 폴더 3 + 다른 폴더 1 + 같은 사진 1 + 라이브 영상 0 + 묶음 다름 0 + 휴지통 1 + 서버에 없음 1 + 올릴 수 없음 1 + 사진 아님 1",
    );
    expect(result.stdout).toContain("서버에 없는 사진 3개가 있어요");
    expect(result.code).toBe(1);
  }, 240_000);
});
