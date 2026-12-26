/**
 * ZIP 안의 파일과 폴더 이름. 앱의 `ExportNames.swift`와 같은 규칙이다(docs/PLAN.md "내보내기"의 파일명).
 * 쓸 수 없는 글자는 `_`로 바꾸고, 같은 폴더에서 겹치면 `_2`를 붙인다.
 */
import type { Folder, Photo } from "../api/types.ts";
import { takenAt } from "../library/library.ts";

const UNNAMED = "이름 없음";
/** 파일 시스템이 받는 255바이트에서 겹칠 때 붙일 번호 몫을 남긴다. 한글 100자 폴더 이름은 300바이트다. */
const MAX_NAME_BYTES = 240;
const UNSAFE = new Set('/\\:*?"<>|');
/** 제어 문자, 보이지 않는 서식 문자, 줄 나눔. 여러 글자를 하나로 잇는 U+200D만 남긴다(빼면 이모지가 쪼개진다). */
const INVISIBLE = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u;

const byteLength = (text: string) => new TextEncoder().encode(text).length;
const isTrimmed = (char: string) => char === "." || /\s/u.test(char);

/** 이름 하나가 폴더 하나, 파일 하나가 되게 한다. "/"나 ".."이 남으면 다른 폴더에 풀린다. */
export function safeName(name: string): string {
  const replaced = [...name.normalize("NFC")].map((char) => (UNSAFE.has(char) || (INVISIBLE.test(char) && char !== "\u200d") ? "_" : char));
  // 앞의 점은 숨긴 파일이 되고, 끝의 점과 공백은 윈도우가 떼어 버린다.
  while (replaced.length > 0 && isTrimmed(replaced[0] ?? "")) replaced.shift();
  while (replaced.length > 0 && isTrimmed(replaced.at(-1) ?? "")) replaced.pop();
  const trimmed = replaced.join("");
  return trimmed === "" ? UNNAMED : shortened(trimmed);
}

function shortened(name: string): string {
  if (byteLength(name) <= MAX_NAME_BYTES) return name;
  // 긴 글이 점으로 이어진 것은 확장자가 아니다.
  const dot = name.lastIndexOf(".");
  const extension = dot > 0 && byteLength(name.slice(dot)) <= 16 ? name.slice(dot) : "";
  const stem = [...name.slice(0, name.length - extension.length)];
  // 잘린 끝에 점이나 공백이 드러나면 그것도 뗀다.
  while (stem.length > 0 && (byteLength(stem.join("") + extension) > MAX_NAME_BYTES || isTrimmed(stem.at(-1) ?? ""))) stem.pop();
  return (stem.length === 0 ? UNNAMED : stem.join("")) + extension;
}

const join = (directory: string, name: string) => (directory === "" ? name : `${directory}/${name}`);

/** 같은 이름에 확장자만 바꾼 경로. `a/20261002_1437.heic`과 `.mov`이면 `a/20261002_1437.mov`. */
export function withExtension(path: string, extension: string): string {
  const slash = path.lastIndexOf("/");
  const dot = path.lastIndexOf(".");
  return (dot > slash + 1 ? path.slice(0, dot) : path) + extension;
}

/** 한 ZIP 안에서 쓴 이름. 맥과 아이폰은 대소문자만 다른 이름을 같은 파일로 봐서 소문자로 견준다. */
export class ExportNames {
  private readonly taken = new Set<string>();
  private readonly folderPaths = new Map<string, string>();

  /** 이 이름을 먼저 맡아 둔다. 사진 목록처럼 맨 위에 둘 파일 이름이 사진이나 폴더와 겹치지 않게. */
  reserve(path: string): void {
    this.taken.add(path.toLowerCase());
  }

  /**
   * 사진 파일과 그 옆에 둘 파일들의 경로. `suffixes`가 `[".json"]`이면 `a.jpg`와 `a.jpg.json`이 함께 비어 있는 번호를 고른다.
   * `extensions`가 `[".mov"]`이면 확장자만 바꾼 `a.mov`도 함께 비어 있어야 한다(라이브 포토의 영상, `withExtension`).
   * `directory`는 빈 글자이거나 `directory()`가 만든 경로다.
   */
  file(name: string, directory = "", suffixes: readonly string[] = [], extensions: readonly string[] = []): string {
    const safe = safeName(name);
    const dot = safe.lastIndexOf(".");
    const [stem, extension] = dot > 0 ? [safe.slice(0, dot), safe.slice(dot)] : [safe, ""];
    for (let number = 1; ; number++) {
      const path = join(directory, number === 1 ? safe : `${stem}_${number}${extension}`);
      const all = [path, ...suffixes.map((suffix) => path + suffix), ...extensions.map((each) => withExtension(path, each))].map((each) =>
        each.toLowerCase(),
      );
      if (all.some((each) => this.taken.has(each))) continue;
      for (const each of all) this.taken.add(each);
      return path;
    }
  }

  /** 맨 위 폴더부터의 경로. 이름을 바꾸다 같아진 폴더끼리 섞이지 않게 폴더마다 경로 하나를 정해 둔다. */
  directory(folders: readonly Folder[]): string {
    let parent = "";
    for (const folder of folders) {
      const known = this.folderPaths.get(folder.id);
      if (known !== undefined) {
        parent = known;
        continue;
      }
      // 폴더 이름의 점은 확장자가 아니라서 번호가 이름 끝에 붙도록 따로 만든다.
      const name = safeName(folder.name);
      let path = join(parent, name);
      for (let number = 2; this.taken.has(path.toLowerCase()); number++) path = join(parent, `${name}_${number}`);
      this.taken.add(path.toLowerCase());
      this.folderPaths.set(folder.id, path);
      parent = path;
    }
    return parent;
  }
}

/** 찍은 곳의 벽시계로 "2026-10-02T14:37:00". 앱의 `ShotTime.localText`와 같다. */
export function localClock(photo: Photo): string {
  return new Date(Date.parse(takenAt(photo)) + photo.tz_offset * 60_000).toISOString().slice(0, 19);
}

/** "+09:00" */
export function offsetText(minutes: number): string {
  const sign = minutes < 0 ? "-" : "+";
  const two = (value: number) => String(value).padStart(2, "0");
  return `${sign}${two(Math.floor(Math.abs(minutes) / 60))}:${two(Math.abs(minutes) % 60)}`;
}

/** 저장 키에는 가져올 때 정한 확장자가 붙어 있다. 앱의 `PhotoExporter.fileExtension(of:)`와 같다. */
export function fileExtension(photo: Photo): string {
  const name = photo.r2_key.slice(photo.r2_key.lastIndexOf("/") + 1);
  const dot = name.lastIndexOf(".");
  return dot < 0 ? "" : name.slice(dot + 1).toLowerCase();
}

/** 찍은 날짜와 시각의 파일 이름 "20261002_1437.jpg". 앱의 기본 파일명 규칙이다. */
export function shotFileName(photo: Photo): string {
  const stem = localClock(photo).slice(0, 16).replaceAll("-", "").replaceAll(":", "").replace("T", "_");
  const extension = fileExtension(photo);
  return extension === "" ? stem : `${stem}.${extension}`;
}
