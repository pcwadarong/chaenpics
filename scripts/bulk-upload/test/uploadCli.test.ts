/**
 * `node bulk.ts upload`를 실제 프로세스로 띄워 진짜 API(`wrangler dev --local`, 로그인 켬)에 올린다.
 * 훑기, 사진 정보, 썸네일(sharp, heic-decode, ffmpeg), 견주기, 확인, 올리기, 보고서까지 끝까지 거친다. 가짜 파일만 쓴다.
 *
 * 차례로 돈다: 처음(확인 질문 사이에 파일 하나를 바꿈) → 장 수를 틀리게 침 → 이어 하기 → 세 번째는 새로 올릴 것이 없음 → Ctrl+C.
 */
import { copyFile, mkdir, readdir, readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { type ServerPhoto } from "../src/compare.ts";
import { openClient, parseServer, readAll, type Server } from "../src/server.ts";
import { allFiles, fakeJpeg, type Run, runBulkSteps } from "./bulkRun.ts";
import { canRunLocalApi, type LocalApi, startLocalApi } from "./localApi.ts";

describe.skipIf(!canRunLocalApi)("node bulk.ts upload (로컬 wrangler dev, 로그인 켬)", () => {
  let api: LocalApi;
  let root: string;
  let reports: string;
  const outputs: Run[] = [];

  const fixture = (name: string) => new URL(`./fixtures/${name}`, import.meta.url);
  const serverPhotos = async () => (await readAll(openClient(parseServer(api.url) as Server, api.cookie), "GET /photos")).items as ServerPhoto[];
  const env = () => ({ LOCALAPPDATA: api.base, CHAENPICS_BULK_FAST_RETRY_FOR_TESTS: "1" });
  const args = () => ["upload", root, "--server", api.url, "--report-dir", reports];
  const run = async (steps: Parameters<typeof runBulkSteps>[1]) => {
    const result = await runBulkSteps(args(), steps, env());
    outputs.push(result);
    return result;
  };

  beforeAll(async () => {
    api = await startLocalApi({ login: true });
    root = path.join(api.base, "사진");
    reports = path.join(api.base, "보고서");
    await mkdir(path.join(root, "여행", "2026.10 제주"), { recursive: true });
    await mkdir(path.join(root, "가족"), { recursive: true });
    await mkdir(path.join(root, "추억"), { recursive: true });
    await writeFile(path.join(root, "a.jpg"), await fakeJpeg("명령 a"));
    await writeFile(path.join(root, "여행", "2026.10 제주", "b.jpg"), await fakeJpeg("명령 b"));
    await writeFile(path.join(root, "가족", "c.jpg"), await fakeJpeg("명령 c"));
    // 같은 사진이 두 폴더에. 이름순 첫 폴더(가족)에만 넣는다.
    await writeFile(path.join(root, "추억", "c.jpg"), await fakeJpeg("명령 c"));
    await copyFile(fixture("tiny.heic"), path.join(root, "가족", "d.heic"));
    await copyFile(fixture("rot.mov"), path.join(root, "여행", "e.mov"));
    await writeFile(path.join(root, "메모.txt"), "사진 아님");
  }, 180_000);

  afterAll(async () => {
    await api?.stop();
    if (api !== undefined) {
      // 붙여 넣은 쿠키 값은 화면과 만든 파일 어디에도 남지 않는다.
      for (const [file, content] of await allFiles(reports).catch(() => new Map<string, string>())) expect(content.includes(api.cookie), file).toBe(false);
      for (const output of outputs) expect(output.stdout + output.stderr).not.toContain(api.cookie);
      expect(api.log()).not.toContain(api.cookie);
      await rm(api.base, { recursive: true, force: true });
    }
  }, 30_000);

  it("처음: 확인을 받은 뒤 올리고, 확인 사이에 바뀐 파일은 올리지 않으며, 합계가 훑은 항목 수와 맞는다", async () => {
    const before = (await serverPhotos()).length;
    const result = await run([
      { when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` },
      {
        when: "올릴 장 수를 그대로 쳐 주세요 (5)",
        // 계획과 견주기가 끝난 뒤, 올리기 전에 파일이 바뀐다.
        before: async () => writeFile(path.join(root, "가족", "c.jpg"), await fakeJpeg("명령 c, 바뀜")),
        send: "5\n",
      },
    ]);
    expect(result.stdout).toContain(`올릴 곳: 로컬  ${api.url}`);
    expect(result.stdout).toContain("올릴 사진 5장");
    expect(result.stdout).toContain("새로 만들 폴더 1개");
    expect(result.stdout).toMatch(/진행 5 \/ 5장 \(100%\) · 올림 4/);
    expect(result.stdout).toContain("  올림      4개");
    expect(result.stdout).toContain("계획을 만든 뒤 파일의 크기나 고친 시각이 바뀌었어요. 다시 실행하면 새로 훑어 지금 파일로 올려요 1");
    // 7개 = 올림 4 + 건너뜀 1(같은 사진) + 못 올림 2(바뀐 파일, 사진이 아닌 메모.txt)
    expect(result.stdout).toContain("합계: 훑은 항목 7개 = 올림 4 + 건너뜀 1 + 못 올림 2");
    expect(result.stdout).toContain("다시 실행하면 이어서 할 것 1개");
    expect(result.stdout).toContain("붙여 넣은 로그인 값은 이 창이 끝나면");
    expect(result.code, result.stderr).toBe(1);
    expect((await serverPhotos()).length).toBe(before + 4);

    const names = await readdir(reports);
    const csvName = names.find((name) => name.startsWith("올리기-파일-"))!;
    const csv = await readFile(path.join(reports, csvName), "utf8");
    expect(csv.startsWith("\uFEFF결과,컴퓨터 경로,이유,서버 사진 id,다시 실행하면 이어짐")).toBe(true);
    expect(csv.split("\r\n").filter((line) => line.startsWith("올림,"))).toHaveLength(4);
  }, 180_000);

  it("친 수가 다르면 아무것도 올리지 않는다", async () => {
    const before = (await serverPhotos()).length;
    // 바뀐 가족/c.jpg는 새 내용이 되어 올릴 것이고, 추억/c.jpg는 이제 혼자라 새로 올릴 것이다.
    const result = await run([
      { when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` },
      { when: "올릴 장 수를 그대로 쳐 주세요 (2)", send: "3\n" },
    ]);
    expect(result.code).toBe(1);
    expect(result.stderr).toContain("친 수가 올릴 장 수(2)와 달라 올리지 않았어요");
    expect((await serverPhotos()).length).toBe(before);
  }, 180_000);

  it("이어 하기: 다시 실행하면 남은 것만 올리고, 그다음 실행은 새로 올릴 것이 없다", async () => {
    const before = (await serverPhotos()).length;
    const second = await run([
      { when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` },
      { when: "올릴 장 수를 그대로 쳐 주세요 (2)", send: "2\n" },
    ]);
    expect(second.code, second.stderr).toBe(0);
    expect(second.stdout).toContain("이미 서버에 있음  4장");
    expect(second.stdout).toContain("합계: 훑은 항목 7개 = 올림 2 + 건너뜀 4 + 못 올림 1");
    expect((await serverPhotos()).length).toBe(before + 2);

    const third = await run([{ when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` }]);
    expect(third.code, third.stderr).toBe(0);
    expect(third.stdout).toContain("새로 올릴 사진이 없어요.");
    expect(third.stdout).not.toContain("올릴 장 수를 그대로");
    expect(third.stdout).toContain("합계: 훑은 항목 7개 = 올림 0 + 건너뜀 6 + 못 올림 1");
    expect((await serverPhotos()).length).toBe(before + 2);
  }, 180_000);

  it("Ctrl+C: 하던 사진은 끝내고 멈춘 뒤 보고서를 남기고, 다시 실행하면 나머지를 올린다", async () => {
    const extra = path.join(root, "많이");
    await mkdir(extra, { recursive: true });
    for (let i = 0; i < 24; i++) await writeFile(path.join(extra, `${String(i).padStart(2, "0")}.jpg`), await fakeJpeg(`Ctrl+C ${i}`));
    const before = (await serverPhotos()).length;
    const stopped = await run([
      { when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` },
      { when: "올릴 장 수를 그대로 쳐 주세요 (24)", send: "24\n" },
      { when: "  진행 ", signal: "SIGINT" },
    ]);
    expect(stopped.stderr).toContain("지금 올리는 사진까지 마치고 멈춰요");
    expect(stopped.stdout).toContain("멈춘 까닭: Ctrl+C로 멈췄어요");
    expect(stopped.code).toBe(1);
    const uploaded = Number(/  올림      (\d+)개/.exec(stopped.stdout)![1]);
    expect(uploaded).toBeLessThan(24);
    expect((await serverPhotos()).length).toBe(before + uploaded);

    const rest = 24 - uploaded;
    const resumed = await run([
      { when: "값을 붙여 넣고 Enter", send: `${api.cookie}\n` },
      { when: `올릴 장 수를 그대로 쳐 주세요 (${rest})`, send: `${rest}\n` },
    ]);
    expect(resumed.code, resumed.stderr).toBe(0);
    expect((await serverPhotos()).length).toBe(before + 24);
  }, 240_000);
});
