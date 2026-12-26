/**
 * 화면에 보이지 않게 한 줄을 받는다. 로그인 쿠키를 붙여 넣는 데 쓴다.
 * 명령 인자나 환경 변수로 받지 않는 이유는 그 둘이 PowerShell 기록(`PSReadLine`의 기록 파일)과 프로세스 목록에 남기 때문이다.
 *
 * 터미널이면 raw 모드로 글자를 하나씩 받아 아무것도 되찍지 않는다. 윈도우 PowerShell(Windows Terminal, 콘솔 창)에서는
 * Ctrl+V나 마우스 오른쪽 클릭으로 붙여 넣으면 글자가 키 입력으로 들어온다. 오래된 콘솔이 Ctrl+V를 글자(0x16)로 넘기면
 * 오른쪽 클릭으로 붙여 넣으라고 알린다.
 * 터미널이 아니면(파이프, 파일) 거절한다. `"값" | node bulk.ts …`처럼 넘기면 그 값이 PowerShell 기록에 남는다.
 * 시험만 `allowPiped`로 한 줄씩 읽게 한다. bulk.ts는 시험용 환경 변수(`CHAENPICS_BULK_PIPED_INPUT_FOR_TESTS=1`)가 있을 때만 켠다.
 */
import type { Readable, Writable } from "node:stream";

type Input = Readable & { isTTY?: boolean; setRawMode?: (mode: boolean) => unknown };

export class Cancelled extends Error {
  constructor() {
    super("입력을 그만뒀어요");
  }
}

export class NotTerminal extends Error {
  constructor() {
    super("로그인 값은 터미널(PowerShell 창)에서 직접 붙여 넣어 주세요. 파이프(|)나 파일로 넘기면 PowerShell 기록에 남을 수 있어 받지 않아요");
  }
}

export type Prompt = {
  /** 보이지 않게 한 줄을 받는다. 입력이 끝나 더 받을 수 없으면 `null`. */
  hidden(question: string): Promise<string | null>;
  /** 친 글자가 보이게 한 줄을 받는다. 올릴 장 수와 "prod" 확인에 쓴다. */
  visible(question: string): Promise<string | null>;
  close(): void;
};

const ESCAPE_SEQUENCE = new RegExp("\\u001b\\[[0-9;]*[@-~]", "g");
/** 덩어리 끝에서 아직 끝나지 않은 이스케이프 시퀀스. */
const PARTIAL_ESCAPE = new RegExp("\\u001b(\\[[0-9;]*)?$");

export function openPrompt(input: Input, output: Writable, { allowPiped = false }: { allowPiped?: boolean } = {}): Prompt {
  // 터미널이 아니면 한꺼번에 들어온 여러 줄을 여기에 두고 한 줄씩 꺼낸다.
  let buffered = "";
  let ended = false;
  const tty = input.isTTY === true && typeof input.setRawMode === "function";
  if (!tty && !allowPiped) {
    const refuse = async (): Promise<string | null> => {
      throw new NotTerminal();
    };
    return { hidden: refuse, visible: refuse, close() {} };
  }
  if (!tty) {
    input.setEncoding("utf8");
    input.on("end", () => (ended = true));
  }

  function fromTty(echo: boolean): Promise<string> {
    return new Promise((resolve, reject) => {
      let value = "";
      let warned = false;
      // 붙여 넣기 표시(ESC [200~)가 두 덩어리로 나뉘어 오면 앞 덩어리 끝의 조각을 다음 덩어리 앞에 붙여 본다.
      let pending = "";
      const finish = (result: () => void) => {
        input.off("data", onData);
        input.setRawMode!(false);
        input.pause();
        output.write("\n");
        result();
      };
      const onData = (chunk: Buffer | string) => {
        // 붙여 넣기 표시(ESC [200~ … ESC [201~)와 화살표 같은 키는 값이 아니다.
        const joined = pending + String(chunk);
        const partial = PARTIAL_ESCAPE.exec(joined);
        pending = partial === null ? "" : partial[0];
        const text = (partial === null ? joined : joined.slice(0, partial.index)).replace(ESCAPE_SEQUENCE, "");
        for (const char of text) {
          // 값 없이 온 Enter는 앞에서 붙여 넣은 줄바꿈이 남은 것일 수 있어 넘긴다. 빈 값을 보내 시도 한 번을 쓰지 않게.
          if ((char === "\r" || char === "\n") && value === "") continue;
          if (char === "\r" || char === "\n") return finish(() => resolve(value));
          if (char === "\u0003") return finish(() => reject(new Cancelled()));
          if (char === "\u007f" || char === "\b") {
            if (echo && value !== "") output.write("\b \b");
            value = value.slice(0, -1);
          } else if (char === "\u0016") {
            if (!warned) output.write("\n(Ctrl+V가 글자로 들어왔어요. 마우스 오른쪽 클릭으로 붙여 넣어 주세요) ");
            warned = true;
          } else if (char >= " ") {
            value += char;
            if (echo) output.write(char);
          }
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
      if (tty) return fromTty(false);
      const line = await fromLines();
      output.write("\n");
      return line;
    },
    async visible(question) {
      output.write(question);
      if (tty) return fromTty(true);
      const line = await fromLines();
      output.write("\n");
      return line;
    },
    close() {
      input.pause();
      // 멈춰 둔 표준 입력(파이프)이 프로세스를 붙잡아, 오류로 끝날 때 창이 닫히지 않는 일이 없게 한다.
      (input as Input & { unref?: () => void }).unref?.();
    },
  };
}
