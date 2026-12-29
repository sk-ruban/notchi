const SAMPLES = 28;
const SETTLED = 0.001;

/** How far a SwiftUI spring has travelled after `seconds`, from 0 at rest to 1 at its target. */
function springPosition(seconds: number, response: number, damping: number): number {
  const frequency = (2 * Math.PI) / response;
  const decay = damping * frequency;
  const oscillation = frequency * Math.sqrt(1 - damping ** 2);
  const swing = Math.cos(oscillation * seconds) + (decay / oscillation) * Math.sin(oscillation * seconds);
  return 1 - Math.exp(-decay * seconds) * swing;
}

/** SwiftUI's `.spring(response:dampingFraction:)` as a CSS duration and easing, for damping below 1. */
export function cssSpring(response: number, damping: number): string {
  const duration = -Math.log(SETTLED) / ((damping * 2 * Math.PI) / response);
  const stops = Array.from({ length: SAMPLES }, (_, i) =>
    Number(springPosition((i / (SAMPLES - 1)) * duration, response, damping).toFixed(4)));
  stops[SAMPLES - 1] = 1;
  return `${Math.round(duration * 1000)}ms linear(${stops.join(',')})`;
}
