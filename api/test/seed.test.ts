import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { getPlatformProxy } from "wrangler";
import { library, seedDatabase } from "../seed/library.ts";
import { useServer, type Json } from "./server.ts";

const API = join(import.meta.dirname, "..");

let directory: string;
beforeEach(() => void (directory = mkdtempSync(join(tmpdir(), "chaenpics-test-"))));
afterEach(() => rmSync(directory, { recursive: true }));

const run = (command: string, args: string[]) => {
  const { status, stdout, stderr } = spawnSync(command, args, { cwd: API, encoding: "utf8" });
  return { status, output: stdout + stderr };
};
const seed = (...args: string[]) => run("node", ["seed/run.ts", ...args]);

describe("시드 명령의 인자", () => {
  it.each([
    ["--remote"],
    ["--remote=true"],
    ["--remote=false"],
    ["--no-local"],
    ["--local=false"],
    ["--env", "prod"],
    ["--env=prod"],
    ["-e", "prod"],
    ["--preview"],
    ["--config=other.jsonc"],
    ["--persist-to="],
    ["--persist-to"],
    ["prod"],
    ["--", "--remote"],
  ])("%s %s일 때, 아무것도 넣지 않고 거절해야 한다", (...args) => {
    const { status, output } = seed(`--persist-to=${directory}`, ...args);

    expect(status).not.toBe(0);
    expect(output).toMatch(/ERR_PARSE_ARGS|--persist-to에 폴더/);
    expect(readdirSync(directory)).toEqual([]);
  });

  it("시드 코드는 원격 바인딩을 끄고, wrangler 명령을 따로 실행하지 않아야 한다", () => {
    const code = readdirSync(join(API, "seed")).map((file) => readFileSync(join(API, "seed", file), "utf8")).join("\n");
    expect(code).toContain("remoteBindings: false");
    expect(code.match(/spawnSync\("\w+"/g)).toEqual(['spawnSync("swift"']);
  });
});

describe("시드를 넣을 수 없는 DB", () => {
  const server = useServer({ seed: false });
  const count = async () => (await server.env()).DB.prepare("SELECT count(*) AS n FROM photos").first("n");

  it("맨 위에 같은 이름의 폴더가 있을 때, 어떤 폴더인지 알리고 아무것도 넣지 않아야 한다", async () => {
    const { body } = await server.request("POST", "/folders", { name: "여행", parent_id: null });

    await expect(seedDatabase((await server.env()).DB)).rejects.toThrow(`맨 위에 "여행" 폴더(${body.id})가 이미 있어`);
    expect(await count()).toBe(0);
  });

  it("시드의 폴더 안에 같은 이름의 폴더가 있을 때도, 어느 폴더 안인지 알려야 한다", async () => {
    const { DB } = await server.env();
    const child = library.folders!.find(({ parent_id }) => parent_id === "folder-travel") as Json;
    await DB.prepare("INSERT INTO folders VALUES ('folder-travel', NULL, '여행', 3, NULL, 0, '2026-12-01T00:00:00Z')").run();
    await server.request("POST", "/folders", { name: child.name, parent_id: "folder-travel" });

    await expect(seedDatabase(DB)).rejects.toThrow(`"여행" 폴더 안에 "${child.name}" 폴더(`);
  });

  it("이미 시드를 넣은 뒤 폴더 이름을 바꿨을 때, 다시 넣어도 성공하고 바꾼 이름이 남아야 한다", async () => {
    const { DB } = await server.env();
    await seedDatabase(DB);
    await DB.prepare("UPDATE folders SET name = '나들이' WHERE id = 'folder-travel'").run();
    await server.request("POST", "/folders", { name: "여행", parent_id: null });
    await seedDatabase(DB);

    expect(await DB.prepare("SELECT name FROM folders WHERE id = 'folder-travel'").first("name")).toBe("나들이");
  });

  it("완전히 지운 목데이터 사진이 있을 때, 되살리지 않고 무엇인지 알려야 한다", async () => {
    const { DB } = await server.env();
    await DB.prepare("INSERT INTO purge_log VALUES ('photo-01', 'r', 'k', 1, 't', NULL, 't')").run();

    await expect(seedDatabase(DB)).rejects.toThrow("완전히 지운 목데이터 사진은 다시 넣을 수 없다: photo-01");
    expect(await count()).toBe(0);
  });
});

describe.runIf(process.platform === "darwin")("시드 이미지", () => {
  it("빈 저장소에 넣었을 때, 사진마다 목데이터의 형식과 크기인 파일이 있고 이미 있던 파일은 그대로여야 한다", { timeout: 60_000 }, async () => {
    const stateless = ["d1", "migrations", "apply", "DB", "--local", "--persist-to", directory];
    expect(run("npx", ["wrangler", ...stateless]).status).toBe(0);
    const open = () =>
      getPlatformProxy<{ BUCKET: R2Bucket }>({ persist: { path: join(directory, "v3") }, remoteBindings: false });
    const photos = library.photos as Json[];
    const before = await open();
    await before.env.BUCKET.put(photos[0]!.r2_key, "먼저 있던 파일");
    await before.dispose();

    expect(seed(`--persist-to=${directory}`)).toMatchObject({ status: 0, output: expect.stringContaining("179개") });
    expect(seed(`--persist-to=${directory}`)).toMatchObject({ status: 0, output: expect.stringContaining(" 0개") });

    const { env, dispose } = await open();
    const file = join(directory, "image");
    const save = async (key: string) => writeFileSync(file, await (await env.BUCKET.get(key))!.bytes());
    const size = async (key: string) => {
      await save(key);
      const { output } = run("sips", ["-g", "format", "-g", "pixelWidth", "-g", "pixelHeight", file]);
      return [...output.matchAll(/(?:format|pixelWidth|pixelHeight): (\w+)/g)].map(([, value]) => value);
    };
    expect(await (await env.BUCKET.get(photos[0]!.r2_key))!.text()).toBe("먼저 있던 파일");
    const formats: Record<string, string> = { "image/heic": "heic", "image/jpeg": "jpeg", "image/png": "png" };
    // 같은 형식과 크기는 한 장만 본다.
    const samples = new Map(photos.slice(1).map((photo) => [`${photo.mime} ${photo.width}x${photo.height}`, photo]));
    for (const { mime, width, height, r2_key, thumb_sm_key, thumb_lg_key } of samples.values()) {
      if (mime in formats) expect(await size(r2_key)).toEqual([formats[mime], String(width), String(height)]);
      else {
        await save(r2_key);
        // 파일 앞부분의 종류 표시. mov는 "qt  "다.
        expect(readFileSync(file).subarray(4, 12).toString()).toBe(mime === "video/quicktime" ? "ftypqt  " : "ftypmp42");
      }
      for (const [key, edge] of [[thumb_sm_key, 512], [thumb_lg_key, 1600]] as const) {
        const scale = edge / Math.max(width, height);
        const expected = [width, height].map((side) => String(Math.round(side * scale)));
        expect(await size(key)).toEqual(["jpeg", ...expected]);
      }
    }
    await dispose();
  });
});
