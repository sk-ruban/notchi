import { cubicIn, cubicOut } from 'svelte/easing';
import type { TransitionConfig } from 'svelte/transition';
import { prefersReducedMotion } from '../lib/motion';

interface Shift {
  x?: number;
  y?: number;
  blur?: number;
  scale?: number;
  duration: number;
  delay?: number;
}

const shift = ({ x = 0, y = 0, blur = 0, scale = 1, duration, delay = 0 }: Shift, easing: (t: number) => number): TransitionConfig => ({
  duration,
  delay,
  easing,
  css: prefersReducedMotion()
    ? (t) => `opacity:${t}`
    : (t, u) =>
      `opacity:${t};translate:${x * u}px ${y * u}px;scale:${scale + (1 - scale) * t};${blur ? `filter:blur(${blur * u}px);` : ''}`,
});

/** Slides and fades something in from an offset, or only fades it with reduced motion on. */
export const arrive = (_: Element, options: Shift) => shift(options, cubicOut);
/** Slides and fades something out to an offset, or only fades it with reduced motion on. */
export const leave = (_: Element, options: Shift) => shift(options, cubicIn);
