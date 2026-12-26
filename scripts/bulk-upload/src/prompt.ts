/**
 * 화면에 보이지 않게 한 줄을 받는다. 로그인 쿠키를 붙여 넣는 데 쓴다.
 * 명령 인자나 환경 변수로 받지 않는 이유는 그 둘이 PowerShell 기록(`PSReadLine`의 기록 파일)과 프로세스 목록에 남기 때문이다.
 *
 * 터미널이면 raw 모드로 글자를 하나씩 받아 아무것도 되찍지 않는다. 윈도우 PowerShell(Windows Terminal, 콘솔 창)에서는
 * Ctrl+V나 마우스 오른쪽 클릭으로 붙여 넣으면 글자가 키 입력으로 들어온다. 오래된 콘솔이 Ctrl+V를 글자(0x16)로 넘기면
 * 오른쪽 클릭으로 붙여 넣으라고 알린다.
 * 터미널이 아니면(시험, 파이프) 첫 줄을 읽는다.
 */
import type { Readable, Writable } from "node:stream";

type Input = Readable & { isTTY?: boolean; setRawMode?: (mode: boolean) => unknown };

export class Cancelled extends Error {
  constructor() {
    super("입력을 그만뒀어요");
  }
}

export type Prompt = {
  /** 보이지 않게 한 줄을 받는다. 입력이 끝나 더 받을 수 없으면 `null`. */
  hidden(question: string): Promise<string | null>;
  close(): void;
};

const ESCAPE_SEQUENCE = new RegExp("\\u001b\\[[0-9;]*[@-~]", "g");

export function openPrompt(input: Input, output: Writable): Prompt {
  // 터미널이 아니면 한꺼번에 들어온 여러 줄을 여기에 두고 한 줄씩 꺼낸다.
  let buffered = "";
  let ended = false;
  const tty = input.isTTY === true && typeof input.setRawMode === "function";
  if (!tty) {
    input.setEncoding("utf8");
    input.on("end", () => (ended = true));
  }

  function fromTty(): Promise<string> {
    return new Promise((resolve, reject) => {
      let value = "";
      let warned = false;
      const finish = (result: () => void) => {
        input.off("data", onData);
        input.setRawMode!(false);
        input.pause();
        output.write("\n");
        result();
      };
      const onData = (chunk: Buffer | string) => {
        // 붙여 넣기 표시(ESC [200~ … ESC [201~)와 화살표 같은 키는 값이 아니다.
        const text = String(chunk).replace(ESCAPE_SEQUENCE, "");
        for (const char of text) {
          if (char === "\r" || char === "\n") return finish(() => resolve(value));
          if (char === "\u0003") return finish(() => reject(new Cancelled()));
          if (char === "\u007f" || char === "\b") value = value.slice(0, -1);
          else if (char === "\u0016") {
            if (!warned) output.write("\n(Ctrl+V가 글자로 들어왔어요. 마우스 오른쪽 클릭으로 붙여 넣어 주세요) ");
            warned = true;
          } else if (char >= " ") value += char;
        }
      };
      input.setEncoding("utf8");
      input.setRawMode!(true);
      input.resume();
      input.on("data", onData);
    });
  }

  function fromLines(): Promise<string | null> {
    return new Promise((resolve) => {
      const take = (): boolean => {
        const index = buffered.indexOf("\n");
        if (index < 0 && !ended) return false;
        const line = index < 0 ? buffered : buffered.slice(0, index);
        buffered = index < 0 ? "" : buffered.slice(index + 1);
        input.off("data", onData);
        input.off("end", onEnd);
        input.pause();
        resolve(line === "" && index < 0 ? null : line.replace(/\r$/, ""));
        return true;
      };
      const onData = (chunk: string) => {
        buffered += chunk;
        take();
      };
      const onEnd = () => {
        ended = true;
        take();
      };
      if (take()) return;
      input.on("data", onData);
      input.on("end", onEnd);
      input.resume();
    });
  }

  return {
    async hidden(question) {
      output.write(question);
      if (tty) return fromTty();
      const line = await fromLines();
      output.write("\n");
      return line;
    },
    close() {
      input.pause();
    },
  };
}
