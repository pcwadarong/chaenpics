/**
 * `node bulk.ts thumbs-check <폴더>`: 올리지 않고, 폴더의 파일 몇 장으로 썸네일을 만들어 보고서 폴더에 HTML 한 장으로 남긴다.
 * 소유자가 윈도우에서 진짜 사진의 방향과 색을 눈으로 확인하는 용도다.
 *
 *   폴더 훑기(이름만) ─→ 형식마다 고르게 몇 장 + 같은 이름의 짝 ─→ 그 몇 장으로만 계획과 사진 정보 ─→ 썸네일 ─→ HTML
 *
 * 이 명령에서 파일을 쓰는 곳은 `writeThumbsCheck` 하나이고, 보고서 폴더가 고른 사진 폴더 안이면 쓰지 않는다(`reportInsideRoot`).
 * 해시는 뽑은 파일만 만든다. 폴더 전체를 읽지 않아서 100GB 폴더도 금방 끝난다.
 */
import { mkdir, writeFile } from "node:fs/promises";
import type { ExifReader } from "./exiftool.ts";
import type { Probe } from "./ffprobe.ts";
import { describePlan, type Meta } from "./metadata.ts";
import type { PathApi } from "./paths.ts";
import { makePlan, type Outcome, type Plan } from "./plan.ts";
import { reportInsideRoot } from "./report.ts";
import type { Source } from "./source.ts";
import { thumbJobs, type Thumbnailer, type ThumbResult } from "./thumbs.ts";

/** 기본으로 뽑는 장 수. 형식이 여럿이어도 한 화면에서 훑어볼 만큼이다. */
export const SAMPLE_COUNT = 24;

export type ThumbsCheckOptions = {
  path: PathApi;
  source: Source;
  exif: ExifReader;
  probe: Probe;
  thumbs: Thumbnailer;
  count?: number;
  onProgress?: (done: number, total: number) => void;
};

/** 폴더에서 몇 장을 뽑아 계획, 사진 정보, 썸네일까지 만든다. 디스크에는 쓰지 않는다. */
export async function runThumbsCheck(root: string, options: ThumbsCheckOptions): Promise<ThumbsCheck> {
  const { path: p } = options;
  const picked = await pickSample(p, options.source, root, options.count ?? SAMPLE_COUNT);
  const source = sampleSource(p, options.source, root, picked);
  const plan = await describePlan(await makePlan(root, { path: p, source }), { path: p, source, exif: options.exif, probe: options.probe });
  const jobs = thumbJobs(plan);
  let done = 0;
  const results = new Map<string, ThumbResult>();
  await Promise.all(
    jobs.map(async (job) => {
      results.set(job.sha256, await options.thumbs.make(job));
      options.onProgress?.(++done, jobs.length);
    }),
  );
  return checkOf(plan, results);
}

/** 뽑아 볼 형식. 확장자로만 고르고, 실제 형식은 계획이 첫 바이트로 다시 본다. */
const MEDIA = new Set(["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "tif", "tiff", "mov", "mp4", "m4v", "cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2"]);
/** 들어가 보지 않는 폴더. 계획(`plan.ts`)이 건너뛰는 것과 같다. */
const SKIPPED_DIRS = new Set(["$recycle.bin", "system volume information", "@eadir", "__macosx"]);

const push = (map: Map<string, string[]>, key: string, value: string) => {
  const list = map.get(key);
  if (list === undefined) map.set(key, [value]);
  else list.push(value);
};

const extensionOf = (name: string) => /\.([^.]+)$/.exec(name.toLowerCase())?.[1] ?? "";
const stemOf = (name: string) => name.normalize("NFC").toLowerCase().replace(/\.[^.]*$/, "");

/**
 * 폴더에서 확인할 파일을 고른다. 형식(확장자)마다 돌아가며 한 장씩, 같은 형식 안에서는 경로순으로 고르게 띄워 고른다.
 * 고른 파일과 같은 폴더, 같은 이름의 파일(라이브 영상, RAW 짝)도 넣어 짝 규칙이 실제처럼 돈다. 결과는 늘 같다.
 */
export async function pickSample(p: PathApi, source: Source, root: string, count: number): Promise<string[]> {
  const byExtension = new Map<string, string[]>();
  const siblings = new Map<string, string[]>();
  const walk = async (dir: string): Promise<void> => {
    let entries;
    try {
      entries = await source.list(dir);
    } catch {
      return;
    }
    entries.sort((a, b) => (a.name.normalize("NFC") < b.name.normalize("NFC") ? -1 : 1));
    for (const entry of entries) {
      const full = p.join(dir, entry.name);
      if (entry.name.startsWith(".")) continue;
      if (entry.type === "dir" && !SKIPPED_DIRS.has(entry.name.toLowerCase())) await walk(full);
      if (entry.type !== "file") continue;
      const extension = extensionOf(entry.name);
      if (!MEDIA.has(extension)) continue;
      // 있는 배열에 넣는다. 파일마다 배열을 새로 만들면 2만 장에서 고르기 전에 몇십 초가 걸린다.
      push(byExtension, extension, full);
      push(siblings, JSON.stringify([dir, stemOf(entry.name)]), full);
    }
  };
  await walk(root);

  const groups = [...byExtension.entries()].sort(([a], [b]) => (a < b ? -1 : 1)).map(([, files]) => files);
  const quota = new Map(groups.map((files) => [files, 0]));
  let left = Math.min(count, groups.reduce((sum, files) => sum + files.length, 0));
  while (left > 0) {
    for (const files of groups) {
      if (left === 0) break;
      if (quota.get(files)! < files.length) {
        quota.set(files, quota.get(files)! + 1);
        left--;
      }
    }
  }
  const picked = new Set<string>();
  for (const files of groups) {
    const n = quota.get(files)!;
    for (let i = 0; i < n; i++) picked.add(files[Math.floor((i * files.length) / n)]!);
  }
  for (const file of [...picked]) {
    for (const sibling of siblings.get(JSON.stringify([p.dirname(file), stemOf(p.basename(file))])) ?? []) picked.add(sibling);
  }
  return [...picked].sort();
}

/** 고른 파일과 그 위 폴더만 보이는 원본. 계획과 사진 정보를 이 몇 장으로만 만든다. 읽기만 하는 것은 원래 원본과 같다. */
export function sampleSource(p: PathApi, base: Source, root: string, picked: readonly string[]): Source {
  const files = new Set(picked);
  const dirs = new Set<string>();
  for (const file of picked) for (let dir = p.dirname(file); dir !== root && dir !== p.dirname(dir); dir = p.dirname(dir)) dirs.add(dir);
  return {
    ...base,
    async list(dir) {
      return (await base.list(dir)).filter((entry) => (entry.type === "dir" ? dirs : files).has(p.join(dir, entry.name)));
    },
  };
}

const escape = (text: string) =>
  text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

const KIND: Record<Meta["fields"]["kind"], string> = { photo: "사진", live: "라이브", video: "영상", screenshot: "스크린샷", screen_recording: "화면 기록" };

export type CheckedFile = {
  outcome: Extract<Outcome, { status: "upload" }>;
  result: ThumbResult;
};

export type ThumbsCheck = {
  root: string;
  files: CheckedFile[];
  /** 뽑은 파일 가운데 계획에서 못 올림으로 빠진 것. */
  skipped: { path: string; reason: string }[];
};

/** 확인할 파일. 계획의 올릴 사진과, 뽑았지만 못 올림이 된 파일. */
export function checkOf(plan: Plan, results: ReadonlyMap<string, ThumbResult>): ThumbsCheck {
  const files: CheckedFile[] = [];
  const skipped: ThumbsCheck["skipped"] = [];
  for (const o of plan.outcomes) {
    if (o.status === "upload" && o.meta !== undefined) {
      const result = results.get(o.sha256);
      if (result !== undefined) files.push({ outcome: o, result });
    } else if (o.status === "rejected" || o.status === "unfollowed") skipped.push({ path: o.path, reason: o.reason });
  }
  return { root: plan.root, files, skipped };
}

export function summaryLine(check: ThumbsCheck): string {
  const made = check.files.filter((f) => f.result.ok).length;
  const uniform = check.files.filter((f) => f.result.ok && f.result.uniform).length;
  return `썸네일 ${made}장 만듦, 못 만듦 ${check.files.length - made}장` + (uniform > 0 ? `, 한 가지 색인 영상 첫 장 ${uniform}장` : "") +
    (check.skipped.length > 0 ? `, 올리지 않는 파일 ${check.skipped.length}개` : "");
}

/** 보고서 HTML. 그림은 같은 폴더의 `NNN-lg.jpg`, `NNN-sm.jpg`를 가리킨다. 파일 이름과 경로는 모두 이스케이프한다. */
export function thumbsCheckHtml(check: ThumbsCheck, imageName: (index: number, size: "lg" | "sm") => string): string {
  const cards = check.files.map(({ outcome, result }, index) => {
    const meta = outcome.meta!;
    const name = outcome.segments.at(-1)!;
    const notes: string[] = [];
    if (meta.bundle?.role === "raw") notes.push(`RAW 묶음: 짝 사진(${meta.bundle.partnerPath})으로 만든 썸네일을 같이 써요`);
    if (meta.livePath !== undefined) notes.push(`라이브 영상: ${meta.livePath}`);
    const facts = [
      `${KIND[meta.fields.kind]} · ${outcome.format.format.toUpperCase()}`,
      `사진 정보 크기 <span class="num">${meta.fields.width}×${meta.fields.height}</span>`,
    ];
    let body: string;
    if (result.ok) {
      if (result.uniform) notes.push("첫 장이 한 가지 색(까만 화면 등)이에요. 올리되 보고에 세요");
      facts.push(`큰 썸네일 <span class="num">${result.lgSize.width}×${result.lgSize.height}</span>`, `작은 썸네일 <span class="num">${result.smSize.width}×${result.smSize.height}</span>`);
      body = `<div class="pics"><img src="${imageName(index, "lg")}" width="${result.lgSize.width}" height="${result.lgSize.height}" alt="큰 썸네일">` +
        `<img class="sm" src="${imageName(index, "sm")}" width="${result.smSize.width}" height="${result.smSize.height}" alt="작은 썸네일"></div>`;
    } else {
      body = `<p class="fail">못 만듦: ${escape(result.reason)}</p>`;
    }
    return `<section class="card${result.ok ? "" : " bad"}">
<h2>${escape(name)}</h2>
<p class="path">${escape(outcome.path)}</p>
<p>${facts.join(" · ")}</p>
${notes.map((note) => `<p class="note">${escape(note)}</p>`).join("\n")}
${body}
</section>`;
  });
  const skipped = check.skipped.length === 0 ? "" : `<section class="card"><h2>올리지 않는 파일</h2><ul>${check.skipped.map((s) => `<li>${escape(s.path)}: ${escape(s.reason)}</li>`).join("")}</ul></section>`;
  return `<!doctype html>
<html lang="ko">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>썸네일 확인</title>
<style>
  body { margin: 0; padding: 24px; background: #F5F5F3; color: #1A1A1A; font: 13px/1.5 "Apple SD Gothic Neo", "Malgun Gothic", system-ui, sans-serif; }
  h1 { font-size: 20px; margin: 0 0 4px; }
  .lead { color: #555555; margin: 0 0 20px; }
  .card { background: #FFFFFF; border: 1px solid rgba(26, 26, 26, 0.14); padding: 16px; margin: 0 0 12px; }
  .card.bad { border-color: #C93A15; }
  h2 { font-size: 15px; margin: 0 0 4px; word-break: break-all; }
  p { margin: 2px 0; }
  .path { color: #555555; word-break: break-all; }
  .num { font-variant-numeric: tabular-nums; }
  .note { color: #555555; }
  .fail { color: #C93A15; font-weight: 600; }
  .pics { display: flex; gap: 2px; align-items: flex-start; margin-top: 10px; overflow-x: auto; }
  .pics img { max-width: min(100%, 800px); height: auto; background: #FFFFFF; outline: 1px solid rgba(26, 26, 26, 0.09); }
  .pics img.sm { max-width: 256px; }
  ul { margin: 4px 0 0; padding-left: 18px; color: #555555; word-break: break-all; }
</style>
<h1>썸네일 확인</h1>
<p class="lead">${escape(check.root)} · ${escape(summaryLine(check))}<br>
윈도우 사진 앱에서 같은 파일을 열어 방향(옆으로 눕거나 거꾸로)과 색(바래거나 어둡지 않은지)이 같은지 봐 주세요. 서버에는 아무것도 올리지 않았어요.</p>
${cards.join("\n")}
${skipped}
</html>
`;
}

/**
 * 보고서 폴더 아래 `썸네일-확인-{stamp}` 폴더에 HTML과 썸네일을 쓰고 HTML 경로를 준다.
 * 보고서 폴더가 고른 사진 폴더 안이면 아무것도 쓰지 않고 멈춘다.
 */
export async function writeThumbsCheck(p: PathApi, check: ThumbsCheck, reportDir: string, stamp: string): Promise<string> {
  if (await reportInsideRoot(p, check.root, reportDir)) {
    throw new Error(`보고서 폴더(${reportDir})가 고른 사진 폴더 안이에요. 원본 폴더에는 쓰지 않아요`);
  }
  const dir = p.join(reportDir, `썸네일-확인-${stamp}`);
  await mkdir(dir, { recursive: true });
  const imageName = (index: number, size: "lg" | "sm") => `${String(index + 1).padStart(3, "0")}-${size}.jpg`;
  for (const [index, { result }] of check.files.entries()) {
    if (!result.ok) continue;
    await writeFile(p.join(dir, imageName(index, "lg")), result.lg, { flag: "wx" });
    await writeFile(p.join(dir, imageName(index, "sm")), result.sm, { flag: "wx" });
  }
  const html = p.join(dir, "썸네일-확인.html");
  await writeFile(html, thumbsCheckHtml(check, imageName), { flag: "wx" });
  return html;
}
