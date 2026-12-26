/**
 * 영상의 첫 장을 ffmpeg로 꺼낸다. ffmpeg는 파일을 만들 수도 있는 도구라, 이 파일만 ffmpeg를 띄우고
 * 넘기는 인자는 `frameArgs` 하나가 만든다. 출력은 표준 출력(파이프)으로만 받아 디스크에 아무것도 쓰지 않는다(AGENTS.md 0-4).
 *
 *   ffprobe로 색 정보 ─→ ffmpeg -i file:<절대 경로> … pipe:1 ─→ PNG 한 장(메모리)
 *
 * 한 파일이 멈추면 `timeoutMs` 뒤 그 프로세스만 죽이고 그 파일은 못 만듦이다. `close`는 아직 떠 있는 ffmpeg를 모두 죽인다.
 */
import { type ChildProcess, execFile, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { open } from "node:fs/promises";
import { createRequire } from "node:module";
import { unsafePathReason } from "./exiftool.ts";
import { FILE_PROTOCOL_ONLY, ffprobePath, fileUrl } from "./ffprobe.ts";

/**
 * ffmpeg-static 5.3.0이 설치 때 GitHub(eugeneware/ffmpeg-static 릴리스 b6.1.1)에서 받는 실행 파일의 SHA-256.
 * 설치 스크립트는 받은 파일을 확인하지 않아서 여기서 본다. 릴리스의 `.gz`를 풀어 잰 값이다(2026-12-26).
 * ffmpeg-static 버전을 올리면 새 릴리스로 다시 재서 바꾼다.
 */
export const FFMPEG_SHA256: Readonly<Record<string, string>> = {
  "win32-x64": "04e1307997530f9cf2fe35cba2ca7e8875ca91da02f89d6c7243df819c94ad00",
  "darwin-arm64": "a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584",
  "darwin-x64": "ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894",
  "linux-x64": "e7e7fb30477f717e6f55f9180a70386c62677ef8a4d4d1a5d948f4098aa3eb99",
};

const REINSTALL = "scripts/bulk-upload에서 npm.cmd ci를 다시 해 주세요";

/** npm이 받은 ffmpeg 실행 파일. 없으면 설치가 덜 끝난 것이다. */
export function ffmpegPath(): string {
  let found: string | null;
  try {
    found = createRequire(import.meta.url)("ffmpeg-static") as string | null;
  } catch (error) {
    throw new Error(`ffmpeg(영상 첫 장 꺼내기 도구)를 찾지 못했어요. ${REINSTALL} (${error instanceof Error ? error.message : error})`);
  }
  if (found === null) throw new Error(`이 컴퓨터(${process.platform}-${process.arch})용 ffmpeg가 없어요`);
  return found;
}

/**
 * 받은 ffmpeg가 고정해 둔 파일과 같은지. 받다가 끊겼거나, 백신이 고쳤거나, 다른 주소(FFMPEG_BIN, FFMPEG_BINARIES_URL)에서
 * 받았으면 다르다. 다르면 이유를 준다.
 */
export async function ffmpegProblem(executable: string, key = `${process.platform}-${process.arch}`): Promise<string | null> {
  const expected = FFMPEG_SHA256[key];
  if (expected === undefined) return `이 컴퓨터(${key})용 ffmpeg 확인값이 없어요. 윈도우 64비트에서 실행해 주세요`;
  const hash = createHash("sha256");
  try {
    const handle = await open(executable, constants.O_RDONLY);
    try {
      const buffer = new Uint8Array(4 * 1024 * 1024);
      for (;;) {
        const { bytesRead } = await handle.read(buffer, 0, buffer.length, null);
        if (bytesRead === 0) break;
        hash.update(buffer.subarray(0, bytesRead));
      }
    } finally {
      await handle.close();
    }
  } catch {
    return `ffmpeg 파일이 없어요(${executable}). 설치 중에 GitHub에서 받는 파일이라, 인터넷이 되는지 본 뒤 ${REINSTALL}`;
  }
  const actual = hash.digest("hex");
  return actual === expected ? null : `ffmpeg 파일이 받아야 할 것과 달라요(백신이 고쳤거나 덜 받았을 수 있어요). ${REINSTALL}`;
}

export type VideoColor = { transfer: string | null; primaries: string | null };

/** HDR(PQ, HLG)이나 BT.2020 색 영역이면 SDR(BT.709)로 바꿔야 썸네일이 바래거나 어둡지 않다. */
export const needsToneMap = (color: VideoColor) =>
  color.transfer === "smpte2084" || color.transfer === "arib-std-b67" || color.primaries === "bt2020";

/** 썸네일의 큰 쪽 긴 변. ffmpeg가 이보다 크게 꺼내지 않아 파이프로 받는 PNG가 작다. 작은 영상은 키우지 않는다. */
const FRAME_EDGE = 1600;

/**
 * ffmpeg에 넘기는 인자 전부. 파일 이름이 옵션(`-y`)이나 프로토콜(`http:`, `concat:`)로 읽히지 않게
 * `file:` 뒤에 절대 경로를 붙이고, 입력은 파일 프로토콜과 MOV/MP4 읽기만 허락한다. 출력은 표준 출력(`pipe:1`)이다.
 */
export function frameArgs(file: string, color: VideoColor, platform = process.platform): string[] {
  const scale = `scale=w='min(iw,${FRAME_EDGE})':h='min(ih,${FRAME_EDGE})':force_original_aspect_ratio=decrease:flags=lanczos`;
  // HDR은 선형으로 풀어 BT.709로 옮기고 톤을 눌러 SDR로 만든다. 그냥 바꾸면 PQ는 어둡고 바래 보이고, HLG는 색이 빠진다.
  const sdr = needsToneMap(color)
    ? ",zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=pc"
    : "";
  return [
    "-hide_banner", "-nostdin", "-nostats", "-loglevel", "error",
    ...FILE_PROTOCOL_ONLY, "-f", "mov",
    "-i", fileUrl(file, platform),
    // 표지 그림(attached_pic)이 아닌 첫 영상만. 회전 값은 ffmpeg가 적용한다(autorotate 기본값).
    "-map", "0:V:0", "-an", "-sn", "-dn", "-frames:v", "1",
    "-vf", `${scale}${sdr},format=rgb24`,
    "-f", "image2pipe", "-c:v", "png", "-compression_level", "1",
    "pipe:1",
  ];
}

/** ffmpeg가 내놓는 PNG의 한도. 1600px RGB PNG는 이보다 훨씬 작다. 넘으면 이상한 출력이라 끊는다. */
const MAX_FRAME_BYTES = 32 * 1024 * 1024;

export type FrameReader = {
  /** 영상의 첫 장을 PNG로. 못 꺼내면 이유를 담은 `Error`로 거절한다. */
  frame(file: string): Promise<Buffer>;
  /** 떠 있는 ffmpeg, ffprobe 프로세스. 시험이 `close` 뒤에 남은 것이 없는지 본다. */
  pids(): number[];
  close(): void;
};

export type FrameReaderOptions = {
  timeoutMs?: number;
  /** 시험에서 ffmpeg 대신 인자를 기록하는 가짜를 띄울 때만 쓴다. `[실행 파일, ...앞 인자]`. */
  ffmpeg?: readonly [string, ...string[]];
  ffprobe?: string;
};

export function openFrameReader(options: FrameReaderOptions = {}): FrameReader {
  const [ffmpeg, ...prefix] = options.ffmpeg ?? [ffmpegPath()];
  const ffprobe = options.ffprobe ?? ffprobePath();
  const timeoutMs = options.timeoutMs ?? 60_000;
  /** 떠 있는 프로세스. 안전 시험이 지우기 낱말을 찾아서 Set 대신 배열로 둔다. */
  let running: ChildProcess[] = [];
  const forget = (child: ChildProcess) => {
    running = running.filter((c) => c !== child);
  };
  let closed = false;

  const color = (file: string) =>
    new Promise<VideoColor>((resolve, reject) => {
      // ffmpeg(`frameArgs`)와 같이 파일 프로토콜과 MOV/MP4 읽기만 허락한다.
      const args = ["-v", "error", "-print_format", "json", "-show_entries", "stream=color_transfer,color_primaries", "-select_streams", "V:0", ...FILE_PROTOCOL_ONLY, "-f", "mov", fileUrl(file)];
      const child = execFile(ffprobe, args, { timeout: timeoutMs, killSignal: "SIGKILL", maxBuffer: 1024 * 1024, windowsHide: true }, (error, stdout) => {
        forget(child);
        if (error !== null) {
          reject(new Error(error.killed ? "영상 정보를 읽다 멈췄어요(시간 초과)" : "영상의 색 정보를 읽지 못했어요"));
          return;
        }
        try {
          const stream = (JSON.parse(stdout) as { streams?: { color_transfer?: string; color_primaries?: string }[] }).streams?.[0];
          resolve({ transfer: stream?.color_transfer ?? null, primaries: stream?.color_primaries ?? null });
        } catch {
          reject(new Error("영상의 색 정보를 읽지 못했어요"));
        }
      });
      running.push(child);
    });

  const run = (args: string[]) =>
    new Promise<Buffer>((resolve, reject) => {
      const child = spawn(ffmpeg, [...prefix, ...args], { stdio: ["ignore", "pipe", "pipe"], windowsHide: true });
      running.push(child);
      const chunks: Buffer[] = [];
      let bytes = 0;
      let stderr = "";
      let failure: string | null = null;
      const stop = (reason: string) => {
        failure ??= reason;
        child.kill("SIGKILL");
      };
      const timer = setTimeout(() => stop("영상 첫 장을 꺼내다 멈췄어요(시간 초과)"), timeoutMs);
      child.stdout.on("data", (chunk: Buffer) => {
        bytes += chunk.length;
        if (bytes > MAX_FRAME_BYTES) stop("영상 첫 장이 너무 커요");
        else chunks.push(chunk);
      });
      child.stderr.on("data", (chunk: Buffer) => {
        if (stderr.length < 2000) stderr += chunk.toString("utf8");
      });
      child.on("error", (error) => stop(`ffmpeg를 띄우지 못했어요: ${error.message}`));
      child.on("close", (code) => {
        clearTimeout(timer);
        forget(child);
        if (failure !== null) reject(new Error(failure));
        else if (code !== 0 || bytes === 0) reject(new Error(`영상 첫 장을 꺼내지 못했어요${stderr.trim() === "" ? "" : `: ${stderr.trim().split("\n").at(-1)}`}`));
        else resolve(Buffer.concat(chunks));
      });
    });

  return {
    async frame(file) {
      if (closed) throw new Error("이미 닫혔어요");
      const unsafe = unsafePathReason(file);
      if (unsafe !== null) throw new Error(unsafe);
      return run(frameArgs(file, await color(file)));
    },
    pids: () => [...running].flatMap((child) => (child.pid === undefined ? [] : [child.pid])),
    close() {
      closed = true;
      for (const child of running) child.kill("SIGKILL");
    },
  };
}
