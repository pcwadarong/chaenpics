/**
 * 라이브 포토 짝(사진 + QuickTime 영상)과 RAW 짝(RAW + JPEG나 HEIC)을 찾는다. 분명할 때만 묶고, 아니면 따로 올리고 수를 남긴다.
 * 잘못 묶으면 긴 영상이 사진 뒤에 숨거나 다른 사진과 한 칸이 되지만, 따로 올리면 잃는 것이 없다.
 *
 * 라이브(설계 2.5): 같은 폴더, 확장자만 다른 같은 이름, 사진과 영상의 `ContentIdentifier`가 같을 때.
 *   영상은 QuickTime(MOV)이어야 한다. 서버가 라이브 영상을 `video/quicktime`으로 내준다.
 * RAW(설계 2.6): 같은 폴더, 같은 이름, RAW 하나와 JPEG나 HEIC 하나, `DateTimeOriginal`이 초까지 같고 카메라 기종이 같을 때.
 *   JPEG가 잘렸거나 편집 프로그램을 거쳤으면 다른 사진이라 묶지 않는다(`isEdited`).
 *
 * 같은 사진이 여러 폴더에 있으면 같은 짝이 여러 번 나온다. 사진 하나에 영상 하나, 영상 하나에 사진 하나만 붙이고,
 * 서로 다른 짝이 부딪히면 폴더 이름순 첫 것만 묶는다(`chooseHome`과 같은 순서).
 */
import type { DetectedFormat } from "../../../web/src/upload/format.ts";
import { comparePaths } from "./home.ts";
import { parseTagDate } from "./takenAt.ts";

export type PairCandidate = {
  path: string;
  /** 맨 위 폴더부터의 경로. 마지막이 파일 이름이다. */
  segments: readonly string[];
  sha256: string;
  format: DetectedFormat;
  /** 애플이 라이브 포토의 사진과 영상에 같이 적는 표지. 사진은 제조사 정보, 영상은 QuickTime Keys에 있다. */
  contentId: string | null;
  /** `DateTimeOriginal`의 글자 그대로(`2024:10:02 14:30:00+09:00`). 벽시계 값만 견준다. */
  originalDate: string | null;
  make: string | null;
  model: string | null;
  /** 돌린 방향과 관계없는 긴 변 / 짧은 변. 모르면 `null`. */
  aspect: number | null;
  /** 파일을 마지막으로 쓴 프로그램. 카메라는 펌웨어 이름을 적는다. */
  software: string | null;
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
  /** 날짜와 기종은 같지만 JPEG가 잘렸거나(가로세로비가 다름) 편집 프로그램을 거쳐 묶지 않은 RAW 경로. */
  rawEdited: string[];
};

/** 짝의 중심이 되는 사진. 라이브의 사진, RAW 묶음의 JPEG나 HEIC다. */
export const isPairAnchor = (format: DetectedFormat) => format.format === "jpeg" || format.format === "heif";
/** 짝의 상대가 될 수 있는 파일. 라이브 영상이나 RAW다. */
export const isPairPartner = (format: DetectedFormat) => format.kind === "video" || format.format === "raw";
const isPicture = (c: PairCandidate) => isPairAnchor(c.format);

/** 같은 폴더, 확장자만 다른 같은 이름이면 같은 값. 대소문자와 자모 풀림은 같게 본다. */
export function stemKey(segments: readonly string[]): string {
  const dir = segments.slice(0, -1).map((s) => s.normalize("NFC"));
  const name = segments.at(-1)!.normalize("NFC").toLowerCase().replace(/\.[^.]*$/, "");
  return JSON.stringify([...dir, name]);
}

/** 가로세로비가 이만큼(3%) 넘게 다르면 JPEG를 잘라 낸 것으로 본다. 카메라의 JPEG와 RAW는 몇 픽셀만 다르다. */
const ASPECT_TOLERANCE = 0.03;

/**
 * 편집 프로그램의 이름. 카메라는 Software에 펌웨어 이름(`Ver.1.00`, `ILCE-7M3 v2.00`, 아이폰은 `17.1`)을 적으니
 * 이름이 분명한 프로그램만 본다. RAW와 JPEG의 Software가 같으면 같은 카메라가 적은 것이라 편집본이 아니다.
 */
const EDITOR =
  /lightroom|photoshop|camera raw|capture one|darktable|rawtherapee|gimp|affinity|luminar|dxo|snapseed|acdsee|\bon1\b|pixelmator|google photos|microsoft photos|windows photo|picasa|paint\.net|silkypix|digital photo professional|imaging edge|nx studio|vsco|faststone|irfanview|photoscape|meitu|polarr/i;

export function isEdited(raw: PairCandidate, picture: PairCandidate): boolean {
  if (raw.aspect !== null && picture.aspect !== null && Math.abs(raw.aspect - picture.aspect) / Math.min(raw.aspect, picture.aspect) > ASPECT_TOLERANCE) return true;
  return picture.software !== null && picture.software !== raw.software && EDITOR.test(picture.software);
}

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
  for (const candidate of candidates) groups.set(stemKey(candidate.segments), [...(groups.get(stemKey(candidate.segments)) ?? []), candidate]);

  const result: Pairing = { live: new Map(), raw: new Map(), liveNameOnly: [], liveUnclear: [], rawNameOnly: [], rawUnclear: [], rawEdited: [] };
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
    // 비워 둔 값(0000:00:00)이나 시작점(1970, 1904)끼리는 같아도 같은 순간이 아니다. 짝은 되돌릴 수 없어 읽히는 날짜만 견준다.
    const rawDate = parseTagDate(raw.originalDate);
    const pictureDate = parseTagDate(picture.originalDate);
    const sameMoment = rawDate !== null && pictureDate !== null && JSON.stringify(rawDate.wall) === JSON.stringify(pictureDate.wall);
    const sameCamera = raw.model !== null && raw.model === picture.model && (raw.make === null || picture.make === null || raw.make === picture.make);
    if (!sameMoment || !sameCamera) result.rawNameOnly.push(raw.path);
    else if (isEdited(raw, picture)) result.rawEdited.push(raw.path);
    else rawInstances.push({ anchor: picture, partner: raw });
  }
  result.liveUnclear.push(...accept(liveInstances, result.live));
  result.rawUnclear.push(...accept(rawInstances, result.raw));
  return result;
}
