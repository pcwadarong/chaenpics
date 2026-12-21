/**
 * 화면에 보이는 개수, 용량, 날짜. 앱의 `CountText.swift`와 같은 모양으로 쓴다.
 * 날짜는 "2026-10-02" 같은 글자로만 다루고 브라우저의 시간대를 거치지 않는다.
 */

const numbers = new Intl.NumberFormat("ko-KR");
const oneDecimal = new Intl.NumberFormat("ko-KR", { minimumFractionDigits: 1, maximumFractionDigits: 1 });

/** "1,842" */
export const countText = (count: number) => numbers.format(count);

/** "1,842장" */
export const photoCountText = (count: number) => `${countText(count)}장`;

/** "186.4GB". 1,000 단위로 나눈다. */
export function byteText(bytes: number): string {
  let amount = bytes / 1_000;
  const units = ["KB", "MB", "GB", "TB"];
  // 999.95부터는 반올림하면 "1,000.0"이 되므로 다음 단위로 넘긴다.
  while (amount >= 999.95 && units.length > 1) {
    amount /= 1_000;
    units.shift();
  }
  return `${oneDecimal.format(amount)}${units[0]}`;
}

/** "2026-10-03" → "2026.10.03" */
export const dotted = (day: string) => day.replaceAll("-", ".");

const WEEKDAYS = ["일", "월", "화", "수", "목", "금", "토"];

/** "2026-10-03" → "2026.10.03 토". 날짜만 있는 글이라 UTC로 읽는다. */
export function withWeekday(day: string): string {
  const time = Date.parse(`${day}T00:00:00Z`);
  return Number.isNaN(time) ? dotted(day) : `${dotted(day)} ${WEEKDAYS[new Date(time).getUTCDay()]}`;
}

/** "0:21", "12:34", "1:02:03" */
export function clockText(milliseconds: number): string {
  const total = Math.floor(milliseconds / 1000);
  const [hours, minutes, seconds] = [Math.floor(total / 3600), Math.floor((total % 3600) / 60), total % 60];
  const two = (value: number) => String(value).padStart(2, "0");
  return hours > 0 ? `${hours}:${two(minutes)}:${two(seconds)}` : `${minutes}:${two(seconds)}`;
}

/** 받침이 있으면 "이", 없으면 "가". 한글이 아니면 어느 쪽인지 알 수 없어 붙이지 않는다. */
export function subjectParticle(text: string): string {
  const code = text.codePointAt(text.length - 1) ?? 0;
  if (code < 0xac00 || code > 0xd7a3) return "";
  return (code - 0xac00) % 28 === 0 ? "가" : "이";
}
