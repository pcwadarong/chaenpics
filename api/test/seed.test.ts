import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { getPlatformProxy } from "wrangler";
import { RAW_PHOTO_IDS } from "../seed/images.ts";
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
  it("빈 저장소에 넣었을 때, DB의 해시와 크기가 R2의 파일과 같고 형식과 크기가 목데이터를 따라야 하며 다시 넣어도 그대로여야 한다", { timeout: 60_000 }, async () => {
    const stateless = ["d1", "migrations", "apply", "DB", "--local", "--persist-to", directory];
    expect(run("npx", ["wrangler", ...stateless]).status).toBe(0);
    const open = () =>
      getPlatformProxy<{ DB: D1Database; BUCKET: R2Bucket }>({ persist: { path: join(directory, "v3") }, remoteBindings: false });
    const photos = library.photos as Json[];

    // 사진마다 원본, 썸네일 두 장이고, 라이브 포토는 영상이, RAW와 함께 찍은 사진은 RAW가 하나 더 있다.
    const files = photos.length * 3 + photos.filter(({ kind }) => kind === "live").length + RAW_PHOTO_IDS.length;
    expect(seed(`--persist-to=${directory}`)).toMatchObject({ status: 0, output: expect.stringContaining(`${files}개`) });
    expect(seed(`--persist-to=${directory}`)).toMatchObject({ status: 0, output: expect.stringContaining(" 0개") });

    const { env, dispose } = await open();
    const rows = (await env.DB.prepare("SELECT * FROM photos").all<Json>()).results;
    const sha256 = (bytes: ArrayBuffer) => createHash("sha256").update(Buffer.from(bytes)).digest("hex");
    const file = join(directory, "image");
    const read = async (key: string) => (await env.BUCKET.get(key))!.arrayBuffer();
    const info = async (key: string) => {
      writeFileSync(file, Buffer.from(await read(key)));
      const { output } = run("sips", ["-g", "format", "-g", "pixelWidth", "-g", "pixelHeight", file]);
      return [...output.matchAll(/(?:format|pixelWidth|pixelHeight): (\w+)/g)].map(([, value]) => value);
    };
    expect(rows).toHaveLength(photos.length);

    // 앱의 내보내기가 받은 원본의 해시를 DB의 `sha256`과 비교한다. 모든 사진이 같아야 한다.
    for (const { id, sha256: hash, bytes, r2_key, thumb_sm_key, thumb_lg_key, live_video_key, raw_key, raw_bytes } of rows) {
      const original = await read(r2_key);
      expect({ id, sha256: sha256(original), bytes: original.byteLength }).toEqual({ id, sha256: hash, bytes });
      expect([r2_key, thumb_sm_key, thumb_lg_key].map((key) => key.match(/([0-9a-f]{64})\.\w+$/)![1])).toEqual([hash, hash, hash]);
      if (live_video_key !== null) expect(live_video_key).toBe(`live/${sha256(await read(live_video_key))}.mov`);
      // 내보내기는 받은 RAW의 해시를 키와, 크기를 `raw_bytes`와 맞춰 본다.
      if (raw_key !== null) {
        const raw = await read(raw_key);
        expect({ raw_key, raw_bytes }).toEqual({ raw_key: `raw/${sha256(raw)}.dng`, raw_bytes: raw.byteLength });
      } else expect(raw_bytes).toBeNull();
    }
    expect(rows.filter(({ raw_key }) => raw_key !== null).map(({ id }) => id)).toEqual(RAW_PHOTO_IDS);

    const live = rows.filter(({ kind }) => kind === "live");
    expect(live.map(({ id }) => id).sort()).toEqual(["photo-03", "photo-35"]);
    expect(rows.filter(({ live_video_key }) => live_video_key !== null)).toHaveLength(live.length);
    const clip = Buffer.from(await read(live[0]!.live_video_key));
    // 파일 앞부분의 종류 표시. mov는 "qt  "다.
    expect(clip.subarray(4, 12).toString()).toBe("ftypqt  ");
    expect(clip.length).toBeLessThan(100_000);

    const formats: Record<string, string> = { "image/heic": "heic", "image/jpeg": "jpeg", "image/png": "png" };
    // 같은 형식과 크기는 한 장만 본다.
    const samples = new Map(rows.map((photo) => [`${photo.mime} ${photo.width}x${photo.height}`, photo]));
    for (const { mime, width, height, r2_key, thumb_sm_key, thumb_lg_key } of samples.values()) {
      if (mime in formats) expect(await info(r2_key)).toEqual([formats[mime], String(width), String(height)]);
      else {
        writeFileSync(file, Buffer.from(await read(r2_key)));
        expect(readFileSync(file).subarray(4, 12).toString()).toBe(mime === "video/quicktime" ? "ftypqt  " : "ftypmp42");
      }
      for (const [key, edge] of [[thumb_sm_key, 512], [thumb_lg_key, 1600]] as const) {
        const scale = edge / Math.max(width, height);
        const expected = [width, height].map((side) => String(Math.round(side * scale)));
        expect(await info(key)).toEqual(["jpeg", ...expected]);
      }
    }
    await dispose();
  });

  it("R2에 파일이 남은 채 DB만 비워 다시 넣었을 때, 이미 있는 키는 덮어쓰지 않고 그 바이트가 그대로여야 한다", { timeout: 90_000 }, async () => {
    expect(run("npx", ["wrangler", "d1", "migrations", "apply", "DB", "--local", "--persist-to", directory]).status).toBe(0);
    const open = () =>
      getPlatformProxy<{ DB: D1Database; BUCKET: R2Bucket }>({ persist: { path: join(directory, "v3") }, remoteBindings: false });
    const snapshot = async () => {
      const { env, dispose } = await open();
      const { objects } = await env.BUCKET.list();
      const bytes = new Map<string, string>();
      for (const { key } of objects) bytes.set(key, createHash("sha256").update(Buffer.from(await (await env.BUCKET.get(key))!.arrayBuffer())).digest("hex"));
      await dispose();
      return bytes;
    };
    const written = (output: string) => Number(output.match(/동영상 (\d+)개/)![1]);

    const first = seed(`--persist-to=${directory}`);
    expect(first.status).toBe(0);
    const before = await snapshot();

    // 같은 DB에 다시 넣는 경우는 위에서 봤다. 여기서는 DB를 비워 사진이 다시 새것이 되게 한다.
    rmSync(join(directory, "v3", "d1"), { recursive: true });
    expect(run("npx", ["wrangler", "d1", "migrations", "apply", "DB", "--local", "--persist-to", directory]).status).toBe(0);
    const second = seed(`--persist-to=${directory}`);
    expect(second.status).toBe(0);

    // 같은 내용인 이미지는 같은 키라 건너뛰고, 동영상은 바이트가 달라 새 키로 들어간다.
    expect(written(second.output)).toBeLessThan(written(first.output));
    const after = await snapshot();
    for (const [key, hash] of before) expect(after.get(key), key).toBe(hash);
  });
});
