/**
 * staging에서 연습할 가짜 사진 폴더를 만든다. 서버에 닿지 않고, 이미 있는 폴더나 파일은 덮지 않는다.
 *
 * 레포의 `sample/`에 둔 작은 가짜 파일을 앱 폴더 규칙이 다 드러나는 모양으로 펼친다. 실제 사진은 없다(AGENTS.md 0-8).
 * JPEG 네 장은 sharp로 그린 160×120 그라데이션에 숫자를 쓴 것이고, exiftool로 찍은 때(+09:00)를 적었다.
 * 라이브 짝은 `test/fixtures/tiny.heic`, `tiny.mov`에 같은 `ContentIdentifier`를 적은 것이다.
 * HEIC는 애플 제조사 정보를 새로 만들 수 없어 XMP에 적었다(exiftool이 같은 이름으로 읽는다).
 * 레포에는 ASCII 이름으로 두고 여기서 한글 경로로 바꾼다. 맥에서 받은 한글 파일 이름이 자모로 풀려 들어오는 일을 피한다.
 */
import { constants } from "node:fs";
import { copyFile, mkdir, stat } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { hostPath, normalizeRoot } from "./paths.ts";

const SAMPLE_DIR = fileURLToPath(new URL("../sample/", import.meta.url));

/** 펼칠 경로(연습 폴더 아래) ← 레포의 파일. 계획은 9개 = 올림 5 + 라이브 영상 1 + 같은 사진 1 + 사진 아님 1 + 못 올림 1이 된다. */
export const SAMPLE_LAYOUT: readonly (readonly [target: readonly string[], source: string])[] = [
  [["IMG_0001.jpg"], "inbox-1.jpg"],
  [["IMG_0001.AAE"], "inbox-1.aae"],
  [["여행", "2024.10 제주", "IMG_0102.jpg"], "jeju-2.jpg"],
  [["여행", "2024.10 제주", "IMG_0103.HEIC"], "jeju-live.heic"],
  [["여행", "2024.10 제주", "IMG_0103.MOV"], "jeju-live.mov"],
  [["간직", "IMG_0201.jpg"], "keep-3.jpg"],
  [["간직", "예전 복사본", "IMG_0201.jpg"], "keep-3.jpg"],
  [["블로그 대기", "IMG_0301.jpg"], "blog-4.jpg"],
  [["못 올림", "clip.webm"], "clip.webm"],
];

const isFolder = (dir: string) => stat(dir).then((info) => info.isDirectory(), () => false);

export async function makeSample(target: string): Promise<number> {
  const root = normalizeRoot(hostPath, target);
  // 위 폴더는 만들지 않는다. OneDrive가 바탕 화면을 옮긴 PC에서 `$HOME\Desktop`을 새로 만들면 보이지 않는 곳에 연습 폴더가 생긴다.
  if (!(await isFolder(hostPath.dirname(root)))) {
    console.error(`그 위 폴더가 없어요: ${hostPath.dirname(root)}\n바탕 화면처럼 이미 있는 폴더 안에 새 이름을 주세요`);
    return 2;
  }
  try {
    // 맨 위 폴더를 따로(recursive 없이) 만들어, 이미 있으면 여기서 멈춘다.
    await mkdir(root);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
    console.error(`이미 있는 폴더예요: ${root}\n덮지 않아요. 없는 폴더 이름을 주세요(예: 바탕 화면의 "연습 사진 2"). 만들다 멈춘 연습 폴더면 지우고 다시 해요`);
    return 2;
  }
  for (const [segments, source] of SAMPLE_LAYOUT) {
    const file = hostPath.join(root, ...segments);
    await mkdir(hostPath.dirname(file), { recursive: true });
    await copyFile(hostPath.join(SAMPLE_DIR, source), file, constants.COPYFILE_EXCL);
  }
  console.log(
    [
      `연습 폴더를 만들었어요: ${root}`,
      `  파일 ${SAMPLE_LAYOUT.length}개. 받은 편지함 1장, 여행 / 2024.10 제주 3개(라이브 포토 짝 포함), 간직 1장과 같은 사진 1장,`,
      "  블로그 대기 1장, 사진이 아닌 편집 정보 1개, 앱이 재생하지 못하는 WebM 1개",
      "staging에만 올려 주세요. 올린 파일은 버킷 잠금 때문에 30일 동안 지울 수 없어요(아주 작은 파일이라 비용은 없어요).",
    ].join("\n"),
  );
  return 0;
}
