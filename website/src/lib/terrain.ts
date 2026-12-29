import { prefersReducedMotion } from './motion';

export type Terrain = 'grass' | 'water' | 'ground';

export interface Point {
  x: number;
  y: number;
}

export const TERRAINS: { id: Terrain; name: string }[] = [
  { id: 'grass', name: 'Grassland' },
  { id: 'water', name: 'Water' },
  { id: 'ground', name: 'Ground' },
];

const BLOCK = 16;
const SPREAD_MS = 700;
/** How ragged the leading edge is, as a share of the whole spread. */
const RAGGEDNESS = 0.22;

let spread = 0;
/** What was last asked for. The page itself only catches up halfway through a spread. */
let wanted: Terrain | undefined;

function settleField(terrain: Terrain): void {
  const root = document.documentElement;
  root.dataset.field = terrain;
  const color = getComputedStyle(root).getPropertyValue(`--field-${terrain}`);
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', color);
}

/** Rethemes the page, with the new terrain growing block by block from where the visitor clicked. */
export function applyTerrain(terrain: Terrain, from?: Point): void {
  const root = document.documentElement;
  const canvas = document.querySelector<HTMLCanvasElement>('[data-terrain-spread]');
  const context = canvas?.getContext('2d');
  if (terrain === (wanted ?? root.dataset.terrain)) return;
  wanted = terrain;
  if (!canvas || !context || !from || prefersReducedMotion()) {
    root.dataset.terrain = terrain;
    settleField(terrain);
    return;
  }

  const thisSpread = ++spread;
  const columns = Math.ceil(innerWidth / BLOCK);
  const rows = Math.ceil(innerHeight / BLOCK);
  canvas.width = columns;
  canvas.height = rows;
  context.fillStyle = getComputedStyle(root).getPropertyValue(`--field-${terrain}`);

  const origin = { x: from.x / BLOCK, y: from.y / BLOCK };
  const reach = Math.max(...[[0, 0], [columns, 0], [0, rows], [columns, rows]].map(([x, y]) => Math.hypot(x - origin.x, y - origin.y)));
  const blocks = Array.from({ length: columns * rows }, (_, i) => {
    const x = i % columns;
    const y = Math.floor(i / columns);
    const distance = Math.hypot(x + 0.5 - origin.x, y + 0.5 - origin.y) / reach;
    return { x, y, at: distance * (1 - RAGGEDNESS) + Math.random() * RAGGEDNESS };
  }).sort((a, b) => a.at - b.at);

  const startedAt = performance.now();
  let painted = 0;
  const paint = (time: number) => {
    if (thisSpread !== spread) return;
    const progress = Math.min((time - startedAt) / SPREAD_MS, 1);
    while (painted < blocks.length && blocks[painted].at <= progress) {
      context.fillRect(blocks[painted].x, blocks[painted].y, 1, 1);
      painted++;
    }
    // Text switches once most of what it sits on has.
    if (progress > 0.5) root.dataset.terrain = terrain;
    if (progress < 1) requestAnimationFrame(paint);
    else {
      settleField(terrain);
      context.clearRect(0, 0, columns, rows);
    }
  };
  requestAnimationFrame(paint);
}
