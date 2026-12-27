/**
 * 편집한 모습을 그린다(docs/PHOTO_EDIT.md 4-2). 받은 썸네일을 sRGB 캔버스에 풀고, WebGL2로 1-4의 기하와 4-1의 표를 입혀
 * JPEG로 준다. WebGL2가 없거나 실패하면 같은 식의 자바스크립트 길(`pixels.ts`)로 그린다. 그것도 실패하면 던지고,
 * 쓰는 쪽(`fileLoader.ts`)이 원본을 보인다.
 *
 * - WebGL2 문맥은 하나만 만들어 돌려 쓴다. 브라우저가 문맥 수를 막아서 칸마다 만들면 앞의 것이 잃힌다.
 * - 그리는 일은 줄을 세워 하나씩 한다. 차례가 오기 전에 화면에서 벗어난 칸(`wanted`가 거짓)은 그리지 않는다.
 */
import { buildLut, LUT_SIZE } from "./color.ts";
import { backTransform, changesColor, outputPixels, type PhotoEdit } from "./photoEdit.ts";
import { type Pixels, renderPixels } from "./pixels.ts";

export type EditRenderer = {
  /** 편집을 입힌 JPEG. `wanted`가 차례가 왔을 때 거짓이면 `AbortError`로 끝난다. */
  draw: (source: Blob, edit: PhotoEdit, wanted: () => boolean) => Promise<Blob>;
};

/** 그린 그림의 JPEG 품질. 앱의 편집 썸네일 캐시도 JPEG다. */
const JPEG_QUALITY = 0.92;

export function createEditRenderer(): EditRenderer {
  const gpu = createWebglPath();
  let tail: Promise<unknown> = Promise.resolve();

  async function drawNow(source: Blob, edit: PhotoEdit): Promise<Blob> {
    const pixels = await decodeSrgb(source);
    const lut = changesColor(edit) ? cachedLut(edit) : null;
    let drawn: Pixels | null = null;
    try {
      drawn = gpu.render(pixels, edit, lut);
    } catch (error) {
      // 셰이더나 텍스처를 만들지 못한 것. 이 그림은 자바스크립트 길로 그린다.
      console.warn("WebGL로 그리지 못해 자바스크립트로 그려요", error);
    }
    drawn ??= renderPixels(pixels, edit, lut);
    return encodeJpeg(drawn);
  }

  return {
    draw(source, edit, wanted) {
      const job = tail.then(() => {
        if (!wanted()) throw new DOMException("화면에서 벗어났어요", "AbortError");
        return drawNow(source, edit);
      });
      // 앞의 일이 실패해도 줄은 이어진다.
      tail = job.catch(() => {});
      return job;
    },
  };
}

/** 최근 표 몇 개. 그리드의 여러 장이 같은 색을 쓰면 다시 만들지 않는다. */
const recentLuts = new Map<string, Float32Array>();
function cachedLut(edit: PhotoEdit): Float32Array {
  const key = JSON.stringify(edit.color);
  const found = recentLuts.get(key);
  if (found !== undefined) return found;
  const lut = buildLut(edit.color);
  recentLuts.set(key, lut);
  if (recentLuts.size > 8) recentLuts.delete(recentLuts.keys().next().value as string);
  return lut;
}

type AnyCanvas = OffscreenCanvas | HTMLCanvasElement;

function makeCanvas(width: number, height: number): AnyCanvas {
  if (typeof OffscreenCanvas !== "undefined") return new OffscreenCanvas(width, height);
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  return canvas;
}

function context2d(canvas: AnyCanvas) {
  // 2D 캔버스는 그릴 때 캔버스의 색 공간(sRGB)으로 바꾸는 것이 규격이다. Display P3 썸네일도 여기서 sRGB가 된다(4-2).
  const context = canvas.getContext("2d", { colorSpace: "srgb", willReadFrequently: true }) as
    | OffscreenCanvasRenderingContext2D
    | CanvasRenderingContext2D
    | null;
  if (context === null) throw new Error("2D 캔버스를 만들지 못했어요");
  return context;
}

/** 받은 썸네일을 sRGB 픽셀로 푼다. 방향은 그림에 적힌 대로 적용한다(썸네일은 이미 바로 세운 그림이다). */
export async function decodeSrgb(blob: Blob): Promise<Pixels> {
  const bitmap = await createImageBitmap(blob);
  try {
    const canvas = makeCanvas(bitmap.width, bitmap.height);
    const context = context2d(canvas);
    context.drawImage(bitmap, 0, 0);
    const image = context.getImageData(0, 0, bitmap.width, bitmap.height, { colorSpace: "srgb" });
    return { width: image.width, height: image.height, data: image.data };
  } finally {
    bitmap.close();
  }
}

export async function encodeJpeg(pixels: Pixels): Promise<Blob> {
  const canvas = makeCanvas(pixels.width, pixels.height);
  const context = context2d(canvas);
  context.putImageData(new ImageData(new Uint8ClampedArray(pixels.data), pixels.width, pixels.height, { colorSpace: "srgb" }), 0, 0);
  if (canvas instanceof HTMLCanvasElement) {
    return new Promise((resolve, reject) =>
      canvas.toBlob((blob) => (blob === null ? reject(new Error("JPEG로 바꾸지 못했어요")) : resolve(blob)), "image/jpeg", JPEG_QUALITY),
    );
  }
  return canvas.convertToBlob({ type: "image/jpeg", quality: JPEG_QUALITY });
}

// MARK: WebGL2 길

const VERTEX = `#version 300 es
in vec2 corner;
void main() { gl_Position = vec4(corner, 0.0, 1.0); }`;

// 나올 픽셀의 가운데(화면 좌표, y가 아래)를 원본 픽셀 자리로 옮겨 읽는다. 자바스크립트 길(pixels.ts)과 같은 식이다.
// 표는 감마 값 그대로 담은 RGBA16F 3D 텍스처라, 색 c를 (c × 32 + 0.5) / 33으로 바꿔 칸 가운데를 찾는다(4-1-1).
const FRAGMENT = `#version 300 es
precision highp float;
precision highp sampler3D;
uniform sampler2D source;
uniform sampler3D lut;
uniform bool useLut;
uniform vec2 sourceSize;
uniform float outputHeight;
uniform mat3 back;
out vec4 color;
void main() {
  vec2 p = vec2(gl_FragCoord.x, outputHeight - gl_FragCoord.y);
  vec2 s = (back * vec3(p, 1.0)).xy;
  vec3 c = texture(source, s / sourceSize).rgb;
  if (useLut) c = texture(lut, (c * ${(LUT_SIZE - 1).toFixed(1)} + 0.5) / ${LUT_SIZE.toFixed(1)}).rgb;
  color = vec4(c, 1.0);
}`;

type Gl = {
  gl: WebGL2RenderingContext;
  program: WebGLProgram;
  source: WebGLTexture;
  lut: WebGLTexture;
  lutData: Float32Array | null;
};

/**
 * WebGL2로 그리는 길. 문맥을 만들지 못하거나 잃었으면 `render`가 `null`을 줘서 자바스크립트 길로 간다.
 * 잃은 문맥은 브라우저가 되살리면 다시 쓴다.
 */
export function createWebglPath() {
  let state: Gl | null | "unavailable" = null;
  let lost = false;

  function setUp(): Gl | null {
    if (state === "unavailable") return null;
    if (state !== null) return state;
    try {
      return create();
    } catch (error) {
      // 셰이더를 만들지 못하는 브라우저면 그림마다 다시 해 보지 않는다.
      state = "unavailable";
      throw error;
    }
  }

  function create(): Gl | null {
    const canvas = makeCanvas(1, 1);
    canvas.addEventListener("webglcontextlost", (event) => {
      event.preventDefault();
      lost = true;
    });
    canvas.addEventListener("webglcontextrestored", () => {
      lost = false;
      state = null;
    });
    const gl = canvas.getContext("webgl2", {
      alpha: false,
      antialias: false,
      depth: false,
      stencil: false,
      premultipliedAlpha: false,
    }) as WebGL2RenderingContext | null;
    if (gl === null) {
      state = "unavailable";
      return null;
    }
    const program = link(gl);
    const buffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    const corner = gl.getAttribLocation(program, "corner");
    gl.enableVertexAttribArray(corner);
    gl.vertexAttribPointer(corner, 2, gl.FLOAT, false, 0, 0);
    gl.useProgram(program);
    gl.uniform1i(gl.getUniformLocation(program, "source"), 0);
    gl.uniform1i(gl.getUniformLocation(program, "lut"), 1);
    const texture = (target: number) => {
      const made = gl.createTexture();
      gl.bindTexture(target, made);
      gl.texParameteri(target, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(target, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(target, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(target, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.texParameteri(target, gl.TEXTURE_WRAP_R, gl.CLAMP_TO_EDGE);
      return made;
    };
    gl.activeTexture(gl.TEXTURE1);
    const lut = texture(gl.TEXTURE_3D);
    gl.activeTexture(gl.TEXTURE0);
    const source = texture(gl.TEXTURE_2D);
    state = { gl, program, source, lut, lutData: null };
    return state;
  }

  /** 편집을 입힌 픽셀. 문맥이 없으면 `null`. 그리다 GL 오류가 나면 던진다. */
  function render(pixels: Pixels, edit: PhotoEdit, lutData: Float32Array | null): Pixels | null {
    if (lost) return null;
    const ready = setUp();
    if (ready === null || ready.gl.isContextLost()) return null;
    const { gl, program } = ready;
    const size = { width: pixels.width, height: pixels.height };
    const output = outputPixels(edit, size);
    const max = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;
    if (output.width > max || output.height > max || size.width > max || size.height > max) return null;

    gl.canvas.width = output.width;
    gl.canvas.height = output.height;
    gl.viewport(0, 0, output.width, output.height);

    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, ready.source);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    // 첫 줄이 텍스처의 t = 0이다. 화면 좌표(y가 아래)를 크기로 나눈 값이 그대로 텍스처 좌표가 된다.
    gl.texImage2D(
      gl.TEXTURE_2D,
      0,
      gl.RGBA8,
      size.width,
      size.height,
      0,
      gl.RGBA,
      gl.UNSIGNED_BYTE,
      new Uint8Array(pixels.data.buffer, pixels.data.byteOffset, pixels.data.byteLength),
    );

    if (lutData !== null && ready.lutData !== lutData) {
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_3D, ready.lut);
      gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA16F, LUT_SIZE, LUT_SIZE, LUT_SIZE, 0, gl.RGBA, gl.FLOAT, lutData);
      ready.lutData = lutData;
      gl.activeTexture(gl.TEXTURE0);
    }

    const back = backTransform(edit, size, output);
    gl.uniformMatrix3fv(gl.getUniformLocation(program, "back"), false, [back.a, back.b, 0, back.c, back.d, 0, back.tx, back.ty, 1]);
    gl.uniform2f(gl.getUniformLocation(program, "sourceSize"), size.width, size.height);
    gl.uniform1f(gl.getUniformLocation(program, "outputHeight"), output.height);
    gl.uniform1i(gl.getUniformLocation(program, "useLut"), lutData === null ? 0 : 1);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);

    const read = new Uint8Array(output.width * output.height * 4);
    gl.readPixels(0, 0, output.width, output.height, gl.RGBA, gl.UNSIGNED_BYTE, read);
    const error = gl.getError();
    if (error !== gl.NO_ERROR) throw new Error(`WebGL 오류 ${error}`);
    if (gl.isContextLost()) return null;
    // readPixels는 아래 줄부터 준다. 위 줄부터로 뒤집는다.
    const data = new Uint8ClampedArray(read.length);
    const row = output.width * 4;
    for (let y = 0; y < output.height; y++) data.set(read.subarray((output.height - 1 - y) * row, (output.height - y) * row), y * row);
    return { width: output.width, height: output.height, data };
  }

  return { render, isAvailable: () => setUp() !== null && !lost };
}

function link(gl: WebGL2RenderingContext): WebGLProgram {
  const compile = (type: number, text: string) => {
    const shader = gl.createShader(type);
    if (shader === null) throw new Error("셰이더를 만들지 못했어요");
    gl.shaderSource(shader, text);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) ?? "셰이더 오류");
    return shader;
  };
  const program = gl.createProgram();
  gl.attachShader(program, compile(gl.VERTEX_SHADER, VERTEX));
  gl.attachShader(program, compile(gl.FRAGMENT_SHADER, FRAGMENT));
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) ?? "셰이더 연결 오류");
  return program;
}
