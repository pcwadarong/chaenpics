/**
 * 라이브 포토 짝(사진 + QuickTime 영상)과 RAW 짝(RAW + JPEG나 HEIC)을 찾는다. 분명할 때만 묶고, 아니면 따로 올리고 수를 남긴다.
 * 잘못 묶으면 긴 영상이 사진 뒤에 숨거나 다른 사진과 한 칸이 되지만, 따로 올리면 잃는 것이 없다.
 *
 * 라이브(설계 2.5): 같은 폴더, 확장자만 다른 같은 이름, 사진과 영상의 `ContentIdentifier`가 같을 때.
 *   영상은 QuickTime(MOV)이어야 한다. 서버가 라이브 영상을 `video/quicktime`으로 내준다.
 * RAW(설계 2.6): 같은 폴더, 같은 이름, RAW 하나와 JPEG나 HEIC 하나, `DateTimeOriginal`이 초까지 같고 카메라 기종이 같을 때.
 *
 * 같은 사진이 여러 폴더에 있으면 같은 짝이 여러 번 나온다. 사진 하나에 영상 하나, 영상 하나에 사진 하나만 붙이고,
 * 서로 다른 짝이 부딪히면 폴더 이름순 첫 것만 묶는다(`chooseHome`과 같은 순서).
 */
import type { DetectedFormat } from "../../../web/src/upload/format.ts";
import { comparePaths } from "./home.ts";

export type PairCandidate = {
  path: string;
  /** 맨 위 폴더부터의 경로. 마지막이 파일 이름이다. */
  segments: readonly string[];
  sha256: string;
  format: DetectedFormat;
  /** 애플이 라이브 포토의 사진과 영상에 같이 적는 표지. 사진은 제조사 정보, 영상은 QuickTime Keys에 있다. */
  contentId: string | null;
  /** `DateTimeOriginal`의 벽시계 값(`2024:10:02 14:30:00`), 시차는 뺀다. */
  originalDate: string | null;
  make: string | null;
  model: string | null;
};

export type Pairing = {
  /** 사진 SHA-256 → 라이브 영상 SHA-256. */
  live: Map<string, string>;
  /** JPEG나 HEIC SHA-256 → RAW SHA-256. */
  raw: Map<string, string>;
  /** 이름만 같고 표지가 없거나 달라 따로 올리는 영상 경로. MP4처럼 QuickTime이 아닌 것도 여기다. */
  liveNameOnly: string[];
  /** 같은 표지의 사진이나 영상이 여럿이라 묶지 않은 영상 경로. */
  liveUnclear: string[];
  /** 이름만 같고 날짜나 기종이 달라 따로 올리는 RAW 경로. */
  rawNameOnly: string[];
  /** 같은 이름의 RAW나 JPEG가 여럿이라 묶지 않은 RAW 경로. */
  rawUnclear: string[];
};

const isPicture = (c: PairCandidate) => c.format.format === "jpeg" || c.format.format === "heif";
const stemKey = (c: PairCandidate) => {
  const dir = c.segments.slice(0, -1).map((s) => s.normalize("NFC"));
  const name = c.segments.at(-1)!.normalize("NFC").toLowerCase().replace(/\.[^.]*$/, "");
  return JSON.stringify([...dir, name]);
};

type Instance = { anchor: PairCandidate; partner: PairCandidate };

/** 같은 짝이 여러 폴더에 있으면 한 번만, 부딪히는 짝은 폴더 이름순 첫 것만 받는다. 받지 못한 짝의 상대 경로를 준다. */
function accept(instances: Instance[], into: Map<string, string>): string[] {
  const partnerOf = new Map<string, string>();
  const rejected: string[] = [];
  const order = (a: Instance, b: Instance) => comparePaths(a.anchor.segments, b.anchor.segments);
  for (const { anchor, partner } of [...instances].sort(order)) {
    const anchorTaken = into.get(anchor.sha256);
    const partnerTaken = partnerOf.get(partner.sha256);
    if (anchorTaken === partner.sha256 && partnerTaken === anchor.sha256) continue;
    if (anchorTaken !== undefined || partnerTaken !== undefined) {
      rejected.push(partner.path);
      continue;
    }
    into.set(anchor.sha256, partner.sha256);
    partnerOf.set(partner.sha256, anchor.sha256);
  }
  return rejected;
}

export function findPairs(candidates: readonly PairCandidate[]): Pairing {
  const groups = new Map<string, PairCandidate[]>();
  for (const candidate of candidates) groups.set(stemKey(candidate), [...(groups.get(stemKey(candidate)) ?? []), candidate]);

  const result: Pairing = { live: new Map(), raw: new Map(), liveNameOnly: [], liveUnclear: [], rawNameOnly: [], rawUnclear: [] };
  const liveInstances: Instance[] = [];
  const rawInstances: Instance[] = [];
  for (const group of groups.values()) {
    const pictures = group.filter(isPicture);
    if (pictures.length === 0) continue;
    // 라이브
    for (const video of group.filter((c) => c.format.kind === "video")) {
      if (video.format.format !== "mov" || video.contentId === null) {
        result.liveNameOnly.push(video.path);
        continue;
      }
      const photos = pictures.filter((c) => c.contentId === video.contentId);
      const videos = group.filter((c) => c.format.format === "mov" && c.contentId === video.contentId);
      if (photos.length === 1 && videos.length === 1) liveInstances.push({ anchor: photos[0]!, partner: video });
      else if (photos.length === 0) result.liveNameOnly.push(video.path);
      else result.liveUnclear.push(video.path);
    }
    // RAW
    const raws = group.filter((c) => c.format.format === "raw");
    if (raws.length === 0) continue;
    if (raws.length > 1 || pictures.length > 1) {
      result.rawUnclear.push(...raws.map((c) => c.path));
      continue;
    }
    const [raw, picture] = [raws[0]!, pictures[0]!];
    const sameMoment = raw.originalDate !== null && raw.originalDate === picture.originalDate;
    const sameCamera = raw.model !== null && raw.model === picture.model && (raw.make === null || picture.make === null || raw.make === picture.make);
    if (sameMoment && sameCamera) rawInstances.push({ anchor: picture, partner: raw });
    else result.rawNameOnly.push(raw.path);
  }
  result.liveUnclear.push(...accept(liveInstances, result.live));
  result.rawUnclear.push(...accept(rawInstances, result.raw));
  return result;
}
