"""느좋체 B(1.309)의 i, j를 Bold 굵기로 다시 만든다.

배포 파일의 i, j만 얇은 굵기의 글리프라 `settings`의 i가 다른 글자보다 가늘게 보인다.
줄기 폭이 i는 106 단위, 같은 파일의 점 없는 i(dotlessi)와 l은 178 단위다.
점 없는 i, 점 없는 j(uni0237)는 Bold로 맞게 들어 있어서, 그 줄기에 원래 점을
줄기 폭만큼 넓혀 얹는다. 점의 높이와 위치는 원래 글리프 그대로 둔다.

글꼴을 새 버전으로 바꾸면 i, j가 고쳐졌는지 보고 아니면 다시 돌린다.
    python3 -m pip install fonttools
    python3 ios/tools/fix-neujot-ij.py ios/Chaenpics/Resources/Fonts/Neujot-Bold.ttf
"""

import sys

from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont


def contours(glyph_set, name):
    pen = DecomposingRecordingPen(glyph_set)
    glyph_set[name].draw(pen)
    out, current = [], []
    for op, args in pen.value:
        current.append((op, args))
        if op in ("closePath", "endPath"):
            out.append(current)
            current = []
    return out


def x_range(contour):
    xs = [x for _, args in contour for x, _ in args]
    return min(xs), max(xs)


def rebuild(font, name, dotless):
    glyph_set = font.getGlyphSet()
    old = contours(glyph_set, name)
    stem = contours(glyph_set, dotless)
    if len(old) != 2 or len(stem) != 1:
        raise SystemExit(f"{name}: 예상한 모양(줄기와 점)이 아니라 멈춘다")

    dot = max(old, key=lambda c: min(y for _, args in c for _, y in args))
    dot_left, dot_right = x_range(dot)
    stem_left, stem_right = x_range(stem[0])
    # 점 없는 j는 아래 꼬리가 왼쪽으로 나가 있어 오른쪽 끝에서 줄기 폭을 잰다.
    stem_width = x_range(contours(glyph_set, "dotlessi")[0])
    stem_width = stem_width[1] - stem_width[0]
    stem_left = stem_right - stem_width

    scale = stem_width / (dot_right - dot_left)
    pen = TTGlyphPen(glyph_set)
    for op, args in stem[0]:
        getattr(pen, op)(*args)
    moved = TransformPen(pen, (scale, 0, 0, 1, stem_left - dot_left * scale, 0))
    for op, args in dot:
        getattr(moved, op)(*args)

    glyph = pen.glyph()
    glyph.recalcBounds(font["glyf"])
    font["glyf"][name] = glyph
    font["hmtx"][name] = (font["hmtx"][dotless][0], glyph.xMin)


def main(path):
    font = TTFont(path)
    glyf = font["glyf"]
    # 줄기 오른쪽 끝으로 본다. 얇은 판은 148, Bold는 247~248이다.
    thin = [(name, dotless) for name, dotless in (("i", "dotlessi"), ("j", "uni0237")) if glyf[name].xMax < 200]
    if not thin:
        print("i, j가 이미 Bold 굵기라 그대로 둔다")
        return
    for name, dotless in thin:
        rebuild(font, name, dotless)
    font.save(path)
    print(", ".join(name for name, _ in thin) + "를 다시 만들었다")


if __name__ == "__main__":
    main(sys.argv[1])
