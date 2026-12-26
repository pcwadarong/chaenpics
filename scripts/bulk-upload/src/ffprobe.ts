/**
 * 영상의 크기, 회전, 길이를 ffprobe로 읽는다. ffprobe는 읽기만 하는 도구이고, 파일마다 한 번 띄워 `timeoutMs` 안에 끝나지 않으면 죽인다.
 * 2만 장 가운데 영상은 일부라 파일마다 띄워도 몇 분 안쪽이다.
 */
import { execFile } from "node:child_process";
import { createRequire } from "node:module";
import path from "node:path";
import { unsafePathReason } from "./exiftool.ts";

export type VideoInfo = {
  /** 돌린 뒤 크기. 회전이 90도, 270도면 가로세로를 바꾼다. */
  width: number;
  height: number;
  durationMs: number | null;
};

export type Probe = (file: string) => Promise<VideoInfo>;

/** 윈도우의 경로 길이 한도(MAX_PATH). 넘으면 `\\?\`를 붙여 넘긴다. */
const WINDOWS_MAX_PATH = 260;

/** npm이 깐 ffprobe 실행 파일. 없으면 `npm ci`가 덜 끝난 것이라 그 뜻을 알려 준다. */
export function ffprobePath(): string {
  try {
    const installer = createRequire(import.meta.url)("@ffprobe-installer/ffprobe") as { path: string };
    return installer.path;
  } catch (error) {
    throw new Error(`ffprobe를 찾지 못했어요. scripts/bulk-upload에서 npm ci를 다시 해 주세요 (${error instanceof Error ? error.message : error})`);
  }
}

/** 윈도우에서 260자 넘는 경로는 긴 경로 표기로 넘긴다. ffprobe가 보통 표기로는 열지 못한다. */
export function argumentPath(file: string, platform = process.platform): string {
  if (platform !== "win32") return path.resolve(file);
  const absolute = path.win32.resolve(file);
  return absolute.length >= WINDOWS_MAX_PATH ? path.win32.toNamespacedPath(absolute) : absolute;
}

/**
 * ffprobe, ffmpeg의 입력 자리. 파일 이름이 옵션(`-y`)이나 프로토콜(`http:`, `concat:`)로 읽히지 않게
 * `file:` 뒤에 절대 경로를 붙이고 파일 프로토콜만 허락한다.
 */
export const FILE_PROTOCOL_ONLY = ["-protocol_whitelist", "file"] as const;
export const fileUrl = (file: string, platform = process.platform) => `file:${argumentPath(file, platform)}`;

type Stream = {
  width?: number;
  height?: number;
  tags?: { rotate?: string };
  side_data_list?: { rotation?: number }[];
  disposition?: { attached_pic?: number };
};
type Output = { streams?: Stream[]; format?: { duration?: string } };

/** ffprobe의 JSON에서 필요한 값만. 버전마다 회전이 `tags.rotate`(시계 방향)나 `side_data_list`(반시계 방향)에 있다. */
export function videoInfo(output: Output): VideoInfo | null {
  // 표지 그림(attached_pic)도 영상 스트림으로 나온다. 영상보다 앞에 있으면 표지 크기를 쓰게 되니 건너뛴다.
  const stream = output.streams?.find((s) => s.disposition?.attached_pic !== 1);
  if (stream?.width === undefined || stream.height === undefined || stream.width <= 0 || stream.height <= 0) return null;
  const rotation = stream.side_data_list?.find((data) => data.rotation !== undefined)?.rotation ?? Number(stream.tags?.rotate ?? 0);
  const sideways = Math.abs(Math.round(rotation)) % 180 === 90;
  const seconds = Number(output.format?.duration);
  return {
    width: sideways ? stream.height : stream.width,
    height: sideways ? stream.width : stream.height,
    durationMs: Number.isFinite(seconds) && seconds >= 0 ? Math.floor(seconds * 1000) : null,
  };
}

export function ffprobe(options: { timeoutMs?: number; executable?: string } = {}): Probe {
  const executable = options.executable ?? ffprobePath();
  return (file) => {
    const unsafe = unsafePathReason(file);
    if (unsafe !== null) return Promise.reject(new Error(unsafe));
    const args = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-select_streams", "v", ...FILE_PROTOCOL_ONLY, fileUrl(file)];
    return new Promise((resolve, reject) => {
      // 셸을 거치지 않아서 이름의 공백, 따옴표, 한글이 그대로 한 인자로 간다. 윈도우에서는 Node가 UTF-16으로 넘긴다.
      execFile(executable, args, { timeout: options.timeoutMs ?? 30_000, killSignal: "SIGKILL", maxBuffer: 4 * 1024 * 1024, windowsHide: true }, (error, stdout, stderr) => {
        if (error !== null) {
          reject(new Error(error.killed ? "영상 정보를 읽다 멈췄어요(시간 초과)" : `영상 정보를 읽지 못했어요: ${stderr.trim() || error.message}`));
          return;
        }
        let info: VideoInfo | null;
        try {
          info = videoInfo(JSON.parse(stdout) as Output);
        } catch {
          info = null;
        }
        if (info === null) reject(new Error("영상의 크기를 찾지 못했어요"));
        else resolve(info);
      });
    });
  };
}
