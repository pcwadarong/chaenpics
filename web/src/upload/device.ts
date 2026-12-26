/**
 * 아이폰과 아이패드에서는 웹으로 올리지 않는다(소유자 결정 2026-12-26).
 * iOS 사파리는 HEIC 원본을 JPEG로 바꿔 넘길 수 있어, 원본이 아닌 사진이 저장되고 앱에서 올린 같은 사진과 두 장이 된다.
 * 폭이 좁아서가 아니라 기기라서 가린다. 컴퓨터의 좁은 창에서는 그대로 보인다.
 */
type Nav = { userAgent: string; platform?: string; maxTouchPoints?: number };

export function isIosDevice(nav: Nav): boolean {
  if (/iPhone|iPad|iPod/.test(nav.userAgent)) return true;
  // 아이패드 사파리는 맥으로 자기를 알린다. 터치 점이 여럿인 "맥"은 아이패드다(터치 화면 맥은 없다).
  return nav.platform === "MacIntel" && (nav.maxTouchPoints ?? 0) > 1;
}
