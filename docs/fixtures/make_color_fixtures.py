#!/usr/bin/env python3
"""사진 편집 고정값(photo-edit-v1.json)의 색 묶음을 만든다(docs/PHOTO_EDIT.md 4-1, 4-1-1, 4-3).

앱과 웹의 코드로 뽑지 않고 문서의 식을 여기서 따로 계산한다. 두 곳이 이 값과 견줘야 서로 같다고 말할 수 있다.
표준 라이브러리와 macOS의 sips(P3 그림을 JPEG로 쓸 때만)만 쓴다.

    python3 -I docs/fixtures/make_color_fixtures.py

파일의 `invalid` 묶음 뒤를 모두 새로 쓴다. 앞의 묶음(정규화, 기하)은 건드리지 않는다.
"""

import base64
import json
import os
import struct
import subprocess
import sys
import tempfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "photo-edit-v1.json")
P3_PROFILE = "/System/Library/ColorSync/Profiles/Display P3.icc"

N = 33
KEYS = ["brightness", "contrast", "saturation", "highlights", "shadows", "warmth"]


# ---------------------------------------------------------------- 색 식 (4-1)

def clamp(x):
    return min(max(x, 0.0), 1.0)


def luma(c):
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]


def smoothstep(a, b, x):
    t = clamp((x - a) / (b - a))
    return t * t * (3 - 2 * t)


def color(rgb, edit):
    """문서 4-1의 색 식(버전 1). `edit`은 color 키와 -100~100 정수다."""
    v = {k: edit.get(k, 0) / 100 for k in KEYS}
    r, g, b = rgb
    # 1. 따뜻함
    w = v["warmth"]
    c = [clamp(r + 0.08 * w), g, clamp(b - 0.08 * w)]
    # 2. 밝기. 0과 1은 그대로(0의 거듭제곱은 0, 1은 1)
    p = 2 ** (-0.6 * v["brightness"])
    c = [x ** p if x > 0 else 0.0 for x in c]
    # 3. 대비
    k = 1 + 0.6 * v["contrast"]
    c = [clamp(0.5 + (x - 0.5) * k) for x in c]
    # 4. 하이라이트, 그림자
    y = luma(c)
    d = 0.25 * v["highlights"] * smoothstep(0.5, 1, y) + 0.25 * v["shadows"] * (1 - smoothstep(0, 0.5, y))
    c = [clamp(x + d) for x in c]
    # 5. 채도
    y = luma(c)
    s = 1 + v["saturation"]
    return [clamp(y + (x - y) * s) for x in c]


# ---------------------------------------------------------------- 표 (4-1-1)

def lut(edit):
    """칸 (i, j, k)의 값. r이 가장 빨리 바뀌는 순서로 [r, g, b, a]를 늘어놓는다."""
    data = []
    for k in range(N):
        for j in range(N):
            for i in range(N):
                data.extend(color((i / (N - 1), j / (N - 1), k / (N - 1)), edit) + [1.0])
    return data


def cell(data, i, j, k):
    at = ((k * N + j) * N + i) * 4
    return data[at:at + 4]


def lookup(data, rgb):
    """표를 삼선형으로 읽는다. 웹의 자바스크립트 길과 같은 식이다. 0~1 밖은 끝 칸으로 자른다."""
    pos = [clamp(x) * (N - 1) for x in rgb]
    base = [min(int(p), N - 2) for p in pos]
    frac = [p - q for p, q in zip(pos, base)]
    out = [0.0, 0.0, 0.0]
    for dk in (0, 1):
        for dj in (0, 1):
            for di in (0, 1):
                weight = (frac[0] if di else 1 - frac[0]) * (frac[1] if dj else 1 - frac[1]) * (frac[2] if dk else 1 - frac[2])
                value = cell(data, base[0] + di, base[1] + dj, base[2] + dk)
                for n in range(3):
                    out[n] += weight * value[n]
    return out


def to8(x):
    """8비트로. 반올림, .5는 위로(4-1-1)."""
    return int(clamp(x) * 255 + 0.5)


# ---------------------------------------------------------------- Display P3 → sRGB

def decode(x):
    """sRGB 전달 곡선(Display P3도 같다)을 푼다."""
    return x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4


def encode(x):
    sign = -1 if x < 0 else 1
    x = abs(x)
    return sign * (x * 12.92 if x <= 0.0031308 else 1.055 * x ** (1 / 2.4) - 0.055)


def to_xyz(primaries, white=(0.3127, 0.3290)):
    """원색 좌표(xy)와 D65 흰색으로 선형 RGB → XYZ 행렬을 만든다."""
    def xyz(x, y):
        return [x / y, 1.0, (1 - x - y) / y]
    cols = [xyz(*p) for p in primaries]
    m = [[cols[c][r] for c in range(3)] for r in range(3)]
    s = solve(m, xyz(*white))
    return [[m[r][c] * s[c] for c in range(3)] for r in range(3)]


def solve(m, v):
    inv = invert(m)
    return [sum(inv[r][c] * v[c] for c in range(3)) for r in range(3)]


def invert(m):
    a, b, c = m[0]
    d, e, f = m[1]
    g, h, i = m[2]
    det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    return [
        [(e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det],
        [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
        [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det],
    ]


def multiply(m, n):
    return [[sum(m[r][k] * n[k][c] for k in range(3)) for c in range(3)] for r in range(3)]


SRGB = [(0.640, 0.330), (0.300, 0.600), (0.150, 0.060)]
P3 = [(0.680, 0.320), (0.265, 0.690), (0.150, 0.060)]
P3_TO_SRGB = multiply(invert(to_xyz(SRGB)), to_xyz(P3))


def p3_to_srgb(rgb8):
    """8비트 Display P3 값을 sRGB 감마 값(0~1)으로. sRGB 밖은 채널마다 0~1로 자른다(4-4)."""
    linear = [decode(x / 255) for x in rgb8]
    out = [sum(P3_TO_SRGB[r][c] * linear[c] for c in range(3)) for r in range(3)]
    return [clamp(encode(x)) for x in out]


# ---------------------------------------------------------------- P3 그림

def png(width, height, pixels):
    """8비트 RGB PNG. 색 공간을 달지 않고 값만 쓴다. 색 공간은 sips가 P3로 단다."""
    raw = b"".join(b"\x00" + bytes(v for x in range(width) for v in pixels[y * width + x]) for y in range(height))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def p3_jpeg(width, height, pixels):
    """Display P3 ICC를 단 JPEG. 값은 바꾸지 않고 P3라고 적기만 한다(sips --embedProfile)."""
    with tempfile.TemporaryDirectory() as folder:
        source = os.path.join(folder, "p3.png")
        target = os.path.join(folder, "p3.jpg")
        with open(source, "wb") as f:
            f.write(png(width, height, pixels))
        subprocess.run(["sips", "--embedProfile", P3_PROFILE, source, "--out", source], check=True, capture_output=True)
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "100", source, "--out", target],
                       check=True, capture_output=True)
        with open(target, "rb") as f:
            return f.read()


# ---------------------------------------------------------------- 묶음

def rounded(values, digits=6):
    return [round(x, digits) for x in values]


def color_cases():
    cases = [
        ("문서 4-1의 예: 밝기 50", (0.5, 0.5, 0.5), {"brightness": 50}),
        ("문서 4-1의 예: 채도 -100", (0.8, 0.4, 0.2), {"saturation": -100}),
        ("문서 4-1의 예: 그림자 60, 대비 20", (0.2, 0.2, 0.2), {"shadows": 60, "contrast": 20}),
        ("문서 4-1의 예: 하이라이트 -50, 따뜻함 30", (0.9, 0.85, 0.8), {"highlights": -50, "warmth": 30}),
        ("밝기 -100은 어둡게, 0과 1은 그대로", (0.0, 0.5, 1.0), {"brightness": -100}),
        ("대비 -100은 회색 쪽으로", (0.1, 0.5, 0.9), {"contrast": -100}),
        ("대비 100은 0과 1로 잘린다", (0.1, 0.5, 0.9), {"contrast": 100}),
        ("따뜻함 -100은 파랑 쪽, 넘는 값은 잘린다", (0.05, 0.5, 0.97), {"warmth": -100}),
        ("하이라이트 100은 밝은 곳만", (0.95, 0.9, 0.85), {"highlights": 100}),
        ("그림자 -100은 어두운 곳만", (0.1, 0.15, 0.2), {"shadows": -100}),
        ("채도 100은 더 진하게", (0.6, 0.4, 0.3), {"saturation": 100}),
        ("여섯 값을 모두", (0.3, 0.6, 0.45), {"brightness": 20, "contrast": -30, "saturation": 40, "highlights": -20, "shadows": 35, "warmth": -15}),
    ]
    return [{"name": name, "rgb": list(rgb), "color": edit, "output": rounded(color(rgb, edit))} for name, rgb, edit in cases]


LUT_CELLS = [(0, 0, 0), (32, 32, 32), (32, 0, 0), (0, 32, 0), (0, 0, 32), (16, 16, 16), (8, 20, 30), (31, 2, 17)]


def lut_cases():
    cases = [
        ("밝기 50", {"brightness": 50}),
        ("따뜻함 40, 채도 -30", {"warmth": 40, "saturation": -30}),
        ("여섯 값을 모두", {"brightness": -25, "contrast": 35, "saturation": 60, "highlights": 45, "shadows": -40, "warmth": 20}),
    ]
    out = []
    for name, edit in cases:
        data = lut(edit)
        cells = [{"cell": list(ijk), "offset": ((ijk[2] * N + ijk[1]) * N + ijk[0]) * 4, "rgba": rounded(cell(data, *ijk))}
                 for ijk in LUT_CELLS]
        out.append({"name": name, "color": edit, "cells": cells})
    return out


APPLIED_PIXELS = [
    (0, 0, 0), (255, 255, 255), (128, 128, 128), (37, 99, 201),
    (250, 12, 140), (5, 240, 70), (200, 180, 160), (60, 50, 40),
    (17, 33, 49), (230, 210, 30), (90, 150, 220), (128, 0, 255),
    (1, 2, 3), (254, 253, 252), (77, 77, 200), (199, 120, 61),
]


def applied_cases():
    cases = [
        ("밝기 40, 대비 20", {"brightness": 40, "contrast": 20}),
        ("따뜻함 -50, 채도 70, 그림자 30", {"warmth": -50, "saturation": 70, "shadows": 30}),
    ]
    out = []
    for name, edit in cases:
        data = lut(edit)
        output = [[to8(x) for x in lookup(data, [v / 255 for v in pixel])] for pixel in APPLIED_PIXELS]
        out.append({"name": name, "color": edit, "size": [4, 4], "pixels": [list(p) for p in APPLIED_PIXELS], "output": output})
    return out


P3_BLOCKS = [(128, 128, 128), (200, 100, 50), (50, 180, 90), (240, 40, 30), (30, 230, 40), (40, 60, 235), (250, 250, 250), (10, 10, 10)]
P3_BLOCK = 16


def p3_case():
    columns, rows = 4, 2
    width, height = columns * P3_BLOCK, rows * P3_BLOCK
    pixels = [P3_BLOCKS[(y // P3_BLOCK) * columns + x // P3_BLOCK] for y in range(height) for x in range(width)]
    jpeg = p3_jpeg(width, height, pixels)
    edit = {"warmth": 40, "contrast": 25}
    data = lut(edit)
    blocks = []
    for n, p3 in enumerate(P3_BLOCKS):
        srgb = p3_to_srgb(p3)
        center = [(n % columns) * P3_BLOCK + P3_BLOCK // 2, (n // columns) * P3_BLOCK + P3_BLOCK // 2]
        blocks.append({"at": center, "p3": list(p3), "srgb": [to8(x) for x in srgb],
                       "edited": [to8(x) for x in lookup(data, srgb)]})
    return {
        "name": "Display P3 JPEG. 칸 가운데 픽셀을 본다",
        "size": [width, height],
        "jpeg_base64": base64.b64encode(jpeg).decode(),
        "color": edit,
        "blocks": blocks,
    }


# ---------------------------------------------------------------- 쓰기

def dumps(value):
    return json.dumps(value, ensure_ascii=False, separators=(", ", ": "))


def section(name, items):
    return f'  "{name}": [\n' + ",\n".join("    " + dumps(item) for item in items) + "\n  ]"


def main():
    with open(FIXTURE, encoding="utf-8") as f:
        text = f.read()
    start = text.index('"invalid": [')
    end = text.index("\n  ]", start) + len("\n  ]")
    sections = [
        section("color", color_cases()),
        section("lut", lut_cases()),
        section("applied", applied_cases()),
        f'  "p3": {dumps(p3_case())}',
    ]
    text = text[:end] + ",\n" + ",\n".join(sections) + "\n}\n"
    json.loads(text)
    with open(FIXTURE, "w", encoding="utf-8") as f:
        f.write(text)
    print("P3 → sRGB 행렬", [rounded(row, 4) for row in P3_TO_SRGB], file=sys.stderr)


if __name__ == "__main__":
    main()
