/**
 * 브라우저가 실제로 열어 보고 썸네일 두 장을 만든다. 열지 못하면 올리지 않는다(Q15).
 * 크기 규칙은 앱과 같다(`fit.ts`). 컴퓨터 올리기 스크립트도 같은 파일을 쓴다.
 */
import { fitInside, JPEG_QUALITY, THUMB_EDGES, type ThumbName } from "./fit.ts";

export { fitInside, THUMB_EDGES, type ThumbName };

/** 썸네일은 JPEG라 투명한 곳을 채울 색. 그리드 바탕과 같은 흰색으로 둔다. */
const MATTE = "#ffffff";
/** 영상이 첫 화면을 내주기를 기다리는 시간. 넘으면 브라우저가 못 여는 영상으로 본다. */
const VIDEO_TIMEOUT_MS = 20_000;

export type Prepared = {
  width: number;
  height: number;
  durationMs: number | null;
  thumbs: Record<ThumbName, Blob>;
};

export class UndecodableError extends Error {
  constructor(kind: "photo" | "video") {
    super(kind === "photo" ? "이 브라우저가 열지 못하는 사진이에요" : "이 브라우저가 재생하지 못하는 영상이에요");
    this.name = "UndecodableError";
  }
}

export async function prepareMedia(file: Blob, kind: "photo" | "video"): Promise<Prepared> {
  return kind === "photo" ? preparePhoto(file) : prepareVideo(file);
}

async function preparePhoto(file: Blob): Promise<Prepared> {
  let bitmap: ImageBitmap;
  try {
    // EXIF 방향을 적용한 모양으로 연다. 앱(PhotoKit)도 돌린 뒤의 가로세로를 기록한다.
    bitmap = await createImageBitmap(file, { imageOrientation: "from-image" });
  } catch {
    throw new UndecodableError("photo");
  }
  try {
    if (bitmap.width === 0 || bitmap.height === 0) throw new UndecodableError("photo");
    return { width: bitmap.width, height: bitmap.height, durationMs: null, thumbs: await thumbsOf(bitmap, bitmap.width, bitmap.height) };
  } finally {
    bitmap.close();
  }
}

async function prepareVideo(file: Blob): Promise<Prepared> {
  const url = URL.createObjectURL(file);
  const video = document.createElement("video");
  video.muted = true;
  video.playsInline = true;
  video.preload = "auto";
  try {
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new UndecodableError("video")), VIDEO_TIMEOUT_MS);
      video.addEventListener(
        "loadeddata",
        () => {
          clearTimeout(timer);
          resolve();
        },
        { once: true },
      );
      video.addEventListener(
        "error",
        () => {
          clearTimeout(timer);
          reject(new UndecodableError("video"));
        },
        { once: true },
      );
      video.src = url;
    });
    // 소리만 읽히고 화면을 못 여는 코덱(크롬의 일부 HEVC)이면 크기가 0이다.
    if (video.videoWidth === 0 || video.videoHeight === 0 || !Number.isFinite(video.duration)) throw new UndecodableError("video");
    return {
      width: video.videoWidth,
      height: video.videoHeight,
      durationMs: Math.round(video.duration * 1000),
      thumbs: await thumbsOf(video, video.videoWidth, video.videoHeight),
    };
  } finally {
    video.removeAttribute("src");
    video.load();
    URL.revokeObjectURL(url);
  }
}

async function thumbsOf(source: CanvasImageSource, width: number, height: number): Promise<Record<ThumbName, Blob>> {
  const make = async (maxEdge: number) => {
    const size = fitInside(width, height, maxEdge);
    const canvas = document.createElement("canvas");
    canvas.width = size.width;
    canvas.height = size.height;
    const context = canvas.getContext("2d");
    if (context === null) throw new Error("캔버스를 열지 못했어요");
    context.fillStyle = MATTE;
    context.fillRect(0, 0, size.width, size.height);
    context.imageSmoothingQuality = "high";
    context.drawImage(source, 0, 0, size.width, size.height);
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/jpeg", JPEG_QUALITY));
    if (blob === null) throw new Error("썸네일을 만들지 못했어요");
    return blob;
  };
  return { thumb_sm: await make(THUMB_EDGES.thumb_sm), thumb_lg: await make(THUMB_EDGES.thumb_lg) };
}
