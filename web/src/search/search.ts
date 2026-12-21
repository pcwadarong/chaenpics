/**
 * 검색의 이름 맞추기. 앱의 `ios/Chaenpics/Search/SearchLibrary.swift`, `SearchWord.swift`를 그대로 옮겼고 규칙은 docs/PLAN.md "검색"이다.
 *
 * 앱과 같게 둔 것: 낱말을 이름으로 나누는 순서, 띄어 쓴 이름의 통째와 나눠 읽기, 이름이 맞는 기준, 칩 끄기, 찾는 폴더 범위,
 * 이름이 아닌 말은 사진 메모에서 찾기. 그래서 같은 검색어면 앱과 같은 사진이 나온다.
 * 옮기지 않은 것: 메모 카드 목록(하루 메모 포함), 비슷한 이름 권하기, 조건을 하나 뺀 결과 권하기.
 */
import { countText } from "../library/format.ts";
import { folderIdsUnder, type Library } from "../library/library.ts";

/** 칩이 놓이는 순서. 앱의 `SearchMeaning.Kind`의 `rawValue`와 같다. */
export const KINDS = ["place", "person", "pet", "tag", "folder", "film"] as const;
export type Kind = (typeof KINDS)[number];

const KIND_NAME: Record<Kind, string> = { place: "장소", person: "사람", pet: "반려동물", tag: "태그", folder: "폴더", film: "필름" };
const KIND_COUNTER: Record<Kind, string> = { place: "곳", person: "명", pet: "마리", tag: "개", folder: "곳", film: "종" };

/** 사진 한 장은 폴더도 장소도 필름도 하나뿐이라, 이 종류의 이름은 한 낱말만 맞아도 되고 서로 나눠 읽지 않는다. */
const SINGLE_VALUE_KINDS: readonly Kind[] = ["place", "folder", "film"];

/** 이름 하나. */
export type MeaningPart = {
  key: string;
  kind: Kind;
  /** 장소와 필름은 이름, 나머지는 id. 이름이 같은 폴더와 사람이 있어 이름만으로는 가를 수 없다. */
  targets: ReadonlySet<string>;
  title: string;
};

/** 검색어의 한 낱말이 가리키는 것. 칩 하나가 된다. 나눠 읽은 뜻이면 이름이 둘 이상이고 모두 맞아야 한다. */
export type Meaning = { id: string; title: string; parts: MeaningPart[] };

/** 검색어에서 잘라낸 한 조각. 띄어 쓴 이름은 통째로 하나다. 알아듣지 못한 말이면 `meanings`가 비고 메모에서만 찾는다. */
export type SearchWord = { text: string; key: string; meanings: Meaning[] };

export type SearchQuery = {
  text: string;
  /** 눌러서 끈 칩의 `Meaning.id`. */
  off: ReadonlySet<string>;
  /** 이 폴더와 하위 폴더에서만 찾는다. */
  scopeId: string | null;
};

export type SearchResult = {
  words: SearchWord[];
  /** 같은 낱말을 두 번 써도 칩은 하나다. */
  meanings: Meaning[];
  /** 켜진 조건이 하나라도 있는지. 없으면 아직 찾지 않은 것이다. */
  hasFilters: boolean;
  photoIds: string[];
};

/** 한글의 NFC와 NFD를 같게 본다. Swift의 `==`가 하는 일이다. */
const nfc = (text: string) => text.normalize("NFC");

export const searchWords = (text: string) =>
  nfc(text)
    .split(/\s+/u)
    .filter((word) => word !== "");

/** 이름끼리 비교하는 글. 띄어쓰기의 수와 대소문자를 맞추고, "이나무 (2)"는 "이나무(2)"와 같게 본다. */
export const searchKey = (text: string) =>
  searchWords(text)
    .join(" ")
    .toLowerCase()
    .replace(/\s(\([0-9]+\))/gu, "$1");

/** 메모 안에서 찾을 때 비교하는 글. 줄바꿈도 띄어쓰기로 본다. */
const searchLetters = (text: string) => nfc(text).toLowerCase().replace(/\s/gu, " ");

type Name = {
  kind: Kind;
  target: string;
  text: string;
  key: string;
  /** 이름의 낱말. "부산 (2)"의 번호는 혼자서 이름이 되지 않아 뺀다. */
  pieces: string[];
  isHidden: boolean;
};

const name = (kind: Kind, target: string, text: string, isHidden = false): Name => ({
  kind,
  target,
  text: nfc(text),
  key: searchKey(text),
  pieces: searchWords(text.toLowerCase()).filter((piece) => !/^\([0-9]+\)$/u.test(piece)),
  isHidden,
});

const byText = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

/** 검색을 준비해 둔 값. 라이브러리를 받을 때 한 번 만든다. */
export type SearchIndex = { library: Library; names: Name[]; memoLettersByPhoto: Map<string, string[]> };

export function searchIndex(library: Library): SearchIndex {
  const chipOrder = { person: 0, pet: 0, topic: 1, occasion: 2, mood: 3 } as const;
  const tags = library.tags
    .toSorted((a, b) => chipOrder[a.kind] - chipOrder[b.kind] || byText(a.name, b.name) || byText(a.id, b.id))
    .map((tag) => {
      const kind: Kind = tag.kind === "person" ? "person" : tag.kind === "pet" ? "pet" : "tag";
      return name(kind, tag.id, tag.name, library.hiddenPersonIds.has(tag.id));
    });
  const distinct = (values: (string | null)[]) => [...new Set(values.filter((value) => value !== null))].sort(byText);
  const places = distinct(library.photos.map((photo) => photo.place_name));
  const films = distinct(library.photos.map((photo) => photo.film_stock));
  const names = [
    ...places.map((place) => name("place", place, place)),
    ...tags,
    ...library.folders.map((folder) => name("folder", folder.id, folder.name)),
    ...films.map((film) => name("film", film, film)),
  ];
  const memoLettersByPhoto = new Map(
    [...library.memosByPhoto].map(([photoId, memos]) => [photoId, memos.map((memo) => searchLetters(memo.body))]),
  );
  return { library, names, memoLettersByPhoto };
}

// 검색어 읽기

/** 검색어를 아는 이름으로 나눈다. 띄어 쓴 이름이 먼저 잡히게 긴 것부터 맞춰 본다. */
export function words(index: SearchIndex, text: string): SearchWord[] {
  const pieces = searchWords(text);
  // "이나무(2)"를 "이나무 (2)"로 쓸 수 있어 하나 더 길게 본다.
  const longestName = Math.max(1, ...index.names.map((name) => name.pieces.length)) + 1;
  const found: SearchWord[] = [];
  let start = 0;
  while (start < pieces.length) {
    let length = Math.min(longestName, pieces.length - start);
    let parts = partsOf(index, pieces.slice(start, start + length));
    while (length > 1 && parts.length === 0) {
      length -= 1;
      parts = partsOf(index, pieces.slice(start, start + length));
    }
    const phrase = pieces.slice(start, start + length);
    const splits = parts.length === 0 ? [] : splitsOf(index, phrase, parts);
    const wordText = phrase.join(" ");
    found.push({ text: wordText, key: wordText.toLowerCase(), meanings: [...parts.map((part) => [part]), ...splits].map(meaning) });
    start += length;
  }
  return found;
}

const meaning = (parts: MeaningPart[]): Meaning => ({
  id: parts.map((part) => `${part.kind}:${part.key}`).join("+"),
  title: parts.map((part) => part.title).join(" + "),
  parts,
});

/** 통째로 읽은 이름. 종류마다 하나다. `whole`은 더 긴 말로 이미 찾은 이름이라 뺀다. */
function partsOf(index: SearchIndex, pieces: string[], whole: MeaningPart[] = []): MeaningPart[] {
  const text = pieces.join(" ");
  const key = searchKey(text);
  const found = index.names.filter((name) => {
    // 장소, 폴더, 필름은 낱말 하나만 맞아도 된다. "제주"는 "2026.10 제주"를, "portra"는 "Portra 400"을 찾는다.
    // 사람과 태그는 "이나무"와 "이나무 회사"가 다른 것이라 전부 맞아야 한다.
    const isPartial = pieces.length === 1 && SINGLE_VALUE_KINDS.includes(name.kind) && name.pieces.includes(key);
    return (name.key === key || isPartial) && !whole.some((part) => part.kind === name.kind && part.targets.has(name.target));
  });
  return KINDS.flatMap((kind) => {
    const names = found.filter((name) => name.kind === kind);
    if (names.length === 0) return [];
    return [{ key: text.toLowerCase(), kind, targets: new Set(names.map((name) => name.target)), title: title(names, kind, text) }];
  });
}

/**
 * 통째로 이름인 말을 나눠 읽은 뜻. 나눈 말이 모두 이름일 때만 있다.
 * 없으면 "애월 콩이"라는 폴더를 만든 뒤로 애월에서 찍은 콩이 사진이 말없이 빠진다.
 */
function splitsOf(index: SearchIndex, pieces: string[], whole: MeaningPart[]): MeaningPart[][] {
  const result: MeaningPart[][] = [];
  for (let length = 1; length < Math.max(pieces.length, 1); length++) {
    const first = partsOf(index, pieces.slice(0, length), whole);
    if (first.length === 0) continue;
    const rest = pieces.slice(length);
    const others = [...partsOf(index, rest, whole).map((part) => [part]), ...splitsOf(index, rest, whole)];
    for (const part of first) {
      for (const other of others) {
        if (other.every((next) => canMatchTogether(index, part, next))) result.push([part, ...other]);
      }
    }
  }
  return result;
}

/** 사진 한 장은 폴더도 장소도 필름도 하나뿐이다. "2026.10 제주"를 "2026.10 부산"과 "2025.05 제주"로 나눠 읽지 않게 한다. */
function canMatchTogether(index: SearchIndex, one: MeaningPart, other: MeaningPart): boolean {
  if (one.kind !== other.kind || !SINGLE_VALUE_KINDS.includes(one.kind)) return true;
  const values = photoValues(index, other);
  return [...photoValues(index, one)].some((value) => values.has(value));
}

/** 사진에 적힌 값으로 바꾼 것. 폴더는 하위 폴더까지다. */
function photoValues(index: SearchIndex, part: MeaningPart): Set<string> {
  if (part.kind !== "folder") return new Set(part.targets);
  return new Set([...part.targets].flatMap((id) => [...folderIdsUnder(index.library, id)]));
}

function title(names: Name[], kind: Kind, text: string): string {
  const [only] = names;
  const label = names.length === 1 && only !== undefined ? only.text : `${text} ${countText(names.length)}${KIND_COUNTER[kind]}`;
  return `${KIND_NAME[kind]} · ${label}${names.some((name) => name.isHidden) ? " · 숨김" : ""}`;
}

// 찾기

type FilterPart = { kind: Kind; values: Set<string> };
/** 낱말 하나로 거르는 조건. 켜 둔 뜻 중 하나의 이름이 모두 맞거나, 알아듣지 못한 말이면 그 말이 메모에 있으면 된다. */
type Filter = { meanings: FilterPart[][]; memoPhotoIds: Set<string> | null };

/** 검색어의 모든 낱말에 맞는 사진. 낱말 하나가 여러 뜻이면 그중 하나만 맞아도 된다. */
export function search(index: SearchIndex, query: SearchQuery): SearchResult {
  const found = words(index, query.text);
  const filters = filtersOf(index, found, query.off);
  const scope = query.scopeId === null ? null : folderIdsUnder(index.library, query.scopeId);
  const { library } = index;

  const matches = (photoId: string, folderId: string, placeName: string | null, filmStock: string | null) => {
    if (scope !== null && !scope.has(folderId)) return false;
    const tagIds = library.tagIdsByPhoto.get(photoId) ?? new Set<string>();
    const matchesPart = ({ kind, values }: FilterPart) => {
      switch (kind) {
        case "place":
          return placeName !== null && values.has(placeName);
        case "film":
          return filmStock !== null && values.has(filmStock);
        case "folder":
          return values.has(folderId);
        default:
          return [...values].some((id) => tagIds.has(id));
      }
    };
    return filters.every(
      (filter) => filter.memoPhotoIds?.has(photoId) === true || filter.meanings.some((parts) => parts.every(matchesPart)),
    );
  };

  return {
    words: found,
    meanings: [...new Map(found.flatMap((word) => word.meanings).map((item) => [item.id, item])).values()],
    hasFilters: filters.length > 0,
    photoIds:
      filters.length === 0
        ? []
        : library.photos.filter((photo) => matches(photo.id, photo.folder_id, photo.place_name, photo.film_stock)).map((photo) => photo.id),
  };
}

/** 칩을 모두 끈 낱말은 빠진다. 같은 낱말을 두 번 쓰면 한 번만 본다. */
function filtersOf(index: SearchIndex, found: SearchWord[], off: ReadonlySet<string>): Filter[] {
  const seen = new Set<string>();
  return found.flatMap((word): Filter[] => {
    if (seen.has(word.key)) return [];
    seen.add(word.key);
    if (word.meanings.length === 0) {
      const letters = searchLetters(word.key);
      const photoIds = [...index.memoLettersByPhoto]
        .filter(([, memos]) => memos.some((memo) => memo.includes(letters)))
        .map(([photoId]) => photoId);
      return [{ meanings: [], memoPhotoIds: new Set(photoIds) }];
    }
    const on = word.meanings.filter((item) => !off.has(item.id));
    if (on.length === 0) return [];
    return [
      { meanings: on.map((item) => item.parts.map((part) => ({ kind: part.kind, values: photoValues(index, part) }))), memoPhotoIds: null },
    ];
  });
}
