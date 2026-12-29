let pending = 0;

const isGone = (element: Element): boolean => !element.isConnected || element.closest('[inert]') !== null;

/** Text fields first, because they're where typing goes. */
function controlsIn(element: Element, includesFields: boolean): HTMLElement[] {
  const kinds = includesFields ? ['input', 'button'] : ['button'];
  return kinds.flatMap((kind) => [...(element.matches(kind) ? [element as HTMLElement] : []), ...element.querySelectorAll<HTMLElement>(kind)]);
}

/**
 * Pressing something here often removes the very control that was pressed, which would drop focus to the page.
 * This moves it to the nearest control that is left. `owner` is where to look instead when the press may have
 * come from anywhere, like Escape.
 */
export function keepFocus(event: MouseEvent | KeyboardEvent, owner?: Element): void {
  const isOnControl = (event.target as Element).closest('button, input') !== null;
  if (!owner && !isOnControl) return;
  const around = owner ? [owner] : event.composedPath().filter((node) => node instanceof Element);
  // Focusing a field after a tap would bring up a phone's keyboard.
  const isTap = event instanceof MouseEvent && event.detail > 0 && (event as PointerEvent).pointerType !== 'mouse';

  // By the next frame every handler has run and the page has settled. Only the latest press counts.
  cancelAnimationFrame(pending);
  pending = requestAnimationFrame(() => {
    const focused = document.activeElement;
    if (focused && focused !== document.body && !isGone(focused)) return;
    around
      .filter((element) => !isGone(element))
      .flatMap((element) => controlsIn(element, !isTap))
      .find((control) => !isGone(control))
      ?.focus({ preventScroll: true });
  });
}
