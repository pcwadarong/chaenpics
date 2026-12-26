type Child = Node | string | null | undefined | false;
type Props = { class?: string; text?: string; attrs?: Record<string, string> };

/** 요소 하나. 글은 `textContent`로만 넣어서 사진 이름이나 메모가 HTML로 읽히지 않는다. */
export function h<K extends keyof HTMLElementTagNameMap>(tag: K, props: Props = {}, ...children: Child[]): HTMLElementTagNameMap[K] {
  const element = document.createElement(tag);
  if (props.class !== undefined) element.className = props.class;
  if (props.text !== undefined) element.textContent = props.text;
  for (const [name, value] of Object.entries(props.attrs ?? {})) element.setAttribute(name, value);
  element.append(...present(children));
  return element;
}

/** 조건에 따라 빠지는 자식을 거른다. `replaceChildren`에도 쓴다. */
export const present = (children: Child[]) =>
  children.filter((child): child is Node | string => child !== null && child !== undefined && child !== false);

/** 누르는 버튼. `type="button"`을 빠뜨리면 폼 안에서 제출이 된다. */
export function button(text: string, onClick: (event: MouseEvent) => void, className = "button", attrs: Record<string, string> = {}) {
  const element = h("button", { class: className, text, attrs: { type: "button", ...attrs } });
  element.addEventListener("click", onClick);
  return element;
}

const SVG = "http://www.w3.org/2000/svg";

/** 글자 대신 쓰는 작은 선 그림. 색은 글자색을 따른다. 이름표는 감싸는 버튼이 맡아 그림은 읽히지 않는다. */
const ICON_PATHS = {
  close: "M4 4l8 8M12 4l-8 8",
  menu: "M2 4h12M2 8h12M2 12h12",
  previous: "M10 3L5 8l5 5",
  next: "M6 3l5 5-5 5",
  search: "M7 12A5 5 0 1 0 7 2a5 5 0 0 0 0 10zM10.6 10.6L14 14",
} as const;

export function icon(name: keyof typeof ICON_PATHS): SVGSVGElement {
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("viewBox", "0 0 16 16");
  svg.setAttribute("class", "icon");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(SVG, "path");
  path.setAttribute("d", ICON_PATHS[name]);
  svg.append(path);
  return svg;
}

/** 그림만 있는 버튼. 글이 없으니 `label`이 이름표다. */
export function iconButton(name: keyof typeof ICON_PATHS, label: string, onClick: (event: MouseEvent) => void, className = "") {
  const element = button("", onClick, `button icon-button${className === "" ? "" : ` ${className}`}`, { "aria-label": label });
  element.append(icon(name));
  return element;
}

/** 모든 창과 알림의 닫기(X). 모양을 한 곳에서만 정한다(소유자 결정 2026-12-26). */
export const closeButton = (onClick: (event: MouseEvent) => void, label = "닫기") => iconButton("close", label, onClick, "close-button");
