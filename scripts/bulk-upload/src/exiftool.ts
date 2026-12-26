/**
 * 원본의 사진 정보를 읽는 유일한 exiftool 길. exiftool은 정보를 고쳐 쓸 수도 있는 도구라(`-TAG=값`, `-overwrite_original`),
 * 이 파일은 정해 둔 읽기 인자만 넘기고 쓰기 메서드(`write`, `deleteAllTags`, `extract*`, `rewriteAllTags`)를 부르지 않는다
 * (AGENTS.md 0-4). `test/exiftool.test.ts`가 exiftool이 실제로 받은 인자를 모아 읽기 인자뿐인지 본다.
 *
 * 2만 장을 읽어야 해서 exiftool 프로세스를 띄워 둔 채(`-stay_open`) 파일을 차례로 넘긴다. 한 파일이 멈추면 `timeoutMs` 뒤
 * 그 프로세스만 죽이고 그 파일은 못 읽음으로 돌려준다. 다른 파일은 새 프로세스로 이어 간다. 끝나면 `close`가 프로세스를 모두 내린다.
 */
import { availableParallelism } from "node:os";
import path from "node:path";
import { DefaultExiftoolArgs, ExifTool, type Tags } from "exiftool-vendored";

export type { Tags };

/**
 * 파일마다 exiftool에 넘기는 읽기 인자. exiftool-vendored가 이 앞뒤에 `-json`, `-api struct=1`, 숫자로 받을 태그(`-Orientation#`),
 * `-all`, 파일 경로를 붙인다. `-fast`는 사진 뒤의 큰 데이터 덩어리를 끝까지 읽지 않는다.
 * `WindowsLongPath`는 260자 넘는 윈도우 경로를 열게 하고, 다른 OS에서는 쓰이지 않는다.
 */
export const READ_ARGS = ["-fast", "-api", "WindowsLongPath=1", "-api", "LargeFileSupport=1"] as const;

/**
 * 썸네일에 쓰는 값을 읽는 인자. `-b`는 그림 덩어리를 JSON 안에 base64로 내보내라는 뜻이고(표준 출력으로만), 파일에 쓰지 않는다.
 * 원하는 태그만 적어 다른 값은 내보내지 않는다. `-fast`는 넣지 않는다. RAW의 미리보기가 파일 뒤쪽에 있을 수 있다.
 */
export const PARTS_ARGS = [
  "-b", "-api", "WindowsLongPath=1", "-api", "LargeFileSupport=1",
  "-Orientation#", "-ColorPrimaries#", "-ICC_Profile", "-JpgFromRaw", "-PreviewImage",
] as const;

/** 썸네일을 만들 때 사진 정보에서 꺼내는 것. 없는 값은 비어 있다. */
export type ImageParts = {
  /** EXIF 방향(1~8). RAW 안의 미리보기에 방향이 없을 때 쓴다. */
  orientation?: number;
  /** HEIF의 색 정보(nclx)에 적힌 색 영역 번호. 1은 sRGB, 12는 Display P3다. */
  colorPrimaries?: number;
  /** 파일에 든 ICC 색 프로필. */
  iccProfile?: Buffer;
  /** RAW 안의 큰 JPEG. */
  jpgFromRaw?: Buffer;
  /** RAW 안의 미리보기 JPEG. `jpgFromRaw`가 없을 때 쓴다. */
  previewImage?: Buffer;
};

const binary = (value: unknown): Buffer | undefined =>
  typeof value === "string" && value.startsWith("base64:") ? Buffer.from(value.slice("base64:".length), "base64") : undefined;
const whole = (value: unknown): number | undefined => (typeof value === "number" && Number.isInteger(value) ? value : undefined);

export type ExifReader = {
  /** 파일의 태그. 못 읽으면(멈춤, 깨진 파일, exiftool 오류) 이유를 담은 `Error`로 거절한다. */
  read(file: string): Promise<Tags>;
  /** 썸네일에 쓰는 방향, 색 프로필, RAW 안의 JPEG. 못 읽으면 `read`처럼 거절한다. */
  parts(file: string): Promise<ImageParts>;
  /** exiftool이 뜨는지 본다(`-ver`). 훑기 전에 부른다. */
  version(): Promise<string>;
  /** 띄운 exiftool 프로세스를 모두 내린다. 여러 번 불러도 된다. */
  close(): Promise<void>;
  /** 지금 떠 있는 exiftool 프로세스. 시험이 `close` 뒤에 남은 것이 없는지 본다. */
  pids(): number[];
};

export type ExifReaderOptions = {
  /** 한 파일을 기다리는 시간. 넘으면 그 파일은 못 읽음이다. */
  timeoutMs?: number;
  /** 시험에서 exiftool 대신 인자를 기록하는 가짜를 띄울 때만 쓴다. */
  exiftoolPath?: string;
  exiftoolArgs?: string[];
};

/**
 * 줄바꿈이 든 경로는 넘기지 않는다. exiftool-vendored는 인자를 한 줄에 하나씩 넘겨서, `a\n-Comment=x.jpg` 같은 이름이
 * 두 인자로 갈라지면 뒤의 것이 쓰기 인자가 된다. 윈도우는 이런 이름을 만들 수 없지만 맥, 리눅스의 외장 디스크에는 있을 수 있다.
 */
export function unsafePathReason(file: string): string | null {
  return /[\u0000-\u001f\u007f]/.test(file) ? "이름에 줄바꿈이나 제어 문자가 있어 사진 정보를 읽지 않았어요" : null;
}

export function openExifReader(options: ExifReaderOptions = {}): ExifReader {
  const exiftool = new ExifTool({
    maxProcs: Math.max(1, Math.min(4, availableParallelism() - 1)),
    taskTimeoutMillis: options.timeoutMs ?? 30_000,
    // 멈춘 파일을 한 번 더 시도하면 그 파일에서만 두 배를 기다린다. 다시 계획을 만들면 다시 읽는다.
    taskRetries: 0,
    readArgs: [...READ_ARGS],
    // 숫자로 받는 태그. 방향과 GPS, 길이는 글자("Rotate 90 CW")보다 숫자가 다루기 쉽다. 회전(Rotation)은 HEIC에서 숫자가
    // 방향 번호와 섞여 나와서 글자로 받는다(exiftool-vendored의 기본값 설명).
    numericTags: ["*Duration*", "GPSAltitude", "GPSLatitude", "GPSLongitude", "GPSPosition", "Orientation"],
    // 위치로 시간대를 찾는 것은 켜 둔다(`tz`, `tzSource`). 영상의 시각을 UTC로 보는 것은 QuickTime 규격대로 둔다.
    // 홈 폴더의 `.ExifTool_config`를 읽지 않는다. 그 파일이 사용자 태그나 기본 인자를 더하면 읽는 값이 PC마다 달라진다.
    // `-config`는 맨 앞 인자여야 해서 exiftool-vendored의 기본 인자 앞에 둔다.
    ...(options.exiftoolPath === undefined
      ? { exiftoolArgs: ["-config", "", ...DefaultExiftoolArgs] }
      : { exiftoolPath: options.exiftoolPath, exiftoolArgs: options.exiftoolArgs ?? [], ignoreShebang: false, checkPerl: false }),
  });
  return {
    async read(file) {
      const unsafe = unsafePathReason(file);
      if (unsafe !== null) throw new Error(unsafe);
      // 절대 경로로 넘긴다. `-`로 시작하는 파일 이름도 경로의 앞부분 때문에 인자로 읽히지 않는다.
      const tags = await exiftool.read(path.resolve(file));
      if (tags.Error !== undefined) throw new Error(String(tags.Error));
      return tags;
    },
    async parts(file) {
      const unsafe = unsafePathReason(file);
      if (unsafe !== null) throw new Error(unsafe);
      // 같은 프로세스 묶음을 쓰고, 인자는 위의 고정 목록만 넘긴다. exiftool-vendored가 앞뒤에 `-json`과 경로를 붙인다.
      const raw = (await exiftool.readRaw(path.resolve(file), { readArgs: [...PARTS_ARGS] })) as Record<string, unknown>;
      if (raw.Error !== undefined) throw new Error(String(raw.Error));
      const parts: ImageParts = {};
      const orientation = whole(raw.Orientation);
      if (orientation !== undefined && orientation >= 1 && orientation <= 8) parts.orientation = orientation;
      const primaries = whole(raw.ColorPrimaries);
      if (primaries !== undefined) parts.colorPrimaries = primaries;
      const icc = binary(raw.ICC_Profile);
      if (icc !== undefined) parts.iccProfile = icc;
      const jpg = binary(raw.JpgFromRaw);
      if (jpg !== undefined) parts.jpgFromRaw = jpg;
      const preview = binary(raw.PreviewImage);
      if (preview !== undefined) parts.previewImage = preview;
      return parts;
    },
    version: () => exiftool.version(),
    close: () => exiftool.end(),
    pids: () => exiftool.pids,
  };
}
