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
