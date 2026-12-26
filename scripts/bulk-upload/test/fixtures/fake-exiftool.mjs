// exiftool 대신 띄우는 가짜. exiftool-vendored가 보낸 인자를 작업마다 한 줄(JSON)로 기록하고, 사진 정보는 비슷하게 돌려준다.
// 쓰는 법: node fake-exiftool.mjs <기록 파일> -stay_open True -@ -
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";

const log = process.argv[2];
let args = [];
for await (const line of createInterface({ input: process.stdin })) {
  if (line !== "-execute") {
    args.push(line);
    if (args.length === 2 && args[0] === "-stay_open" && args[1] === "False") process.exit(0);
    continue;
  }
  appendFileSync(log, `${JSON.stringify(args)}\n`);
  // exiftool-vendored는 사진 정보 읽기면 `-all` 바로 뒤에, 썸네일 재료 읽기(readRaw)면 `-json` 바로 뒤에 파일 경로를 둔다.
  const file = args.includes("-all") ? args[args.indexOf("-all") + 1] : args[args.indexOf("-json") + 1];
  process.stdout.write(args[0] === "-ver" ? "13.69\n{ready}\n" : `${JSON.stringify([{ SourceFile: file, ImageWidth: 1, ImageHeight: 1 }])}\n{ready}\n`);
  args = [];
}
