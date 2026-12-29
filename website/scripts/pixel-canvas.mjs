import { mkdirSync, writeFileSync } from 'node:fs';
import { deflateSync } from 'node:zlib';

/** A grid of palette colors ("#rrggbb", or null for transparent) that can save itself as an indexed PNG. */
export function createCanvas(width, height, fill = null) {
  const pixels = new Array(width * height).fill(fill);
  const contains = (x, y) => x >= 0 && y >= 0 && x < width && y < height;

  const get = (x, y) => (contains(x, y) ? pixels[y * width + x] : null);
  const put = (x, y, color) => {
    if (contains(x, y)) pixels[y * width + x] = color;
  };

  return { width, height, pixels, get, put };
}

// Ordered dithering keeps gradients to a few flat colors, the way 16-bit skies were drawn.
const BAYER = [
  [0, 32, 8, 40, 2, 34, 10, 42],
  [48, 16, 56, 24, 50, 18, 58, 26],
  [12, 44, 4, 36, 14, 46, 6, 38],
  [60, 28, 52, 20, 62, 30, 54, 22],
  [3, 35, 11, 43, 1, 33, 9, 41],
  [51, 19, 59, 27, 49, 17, 57, 25],
  [15, 47, 7, 39, 13, 45, 5, 37],
  [63, 31, 55, 23, 61, 29, 53, 21],
];

/** True for `amount` (0 to 1) of the pixels, spread evenly. */
export const dithers = (x, y, amount) => amount > (BAYER[y & 7][x & 7] + 0.5) / 64;

/** The dithered color at `t` (0 to 1) along evenly spaced `colors`. */
export function ramp(colors, t, x, y) {
  const position = Math.min(Math.max(t, 0), 1) * (colors.length - 1);
  const index = Math.min(Math.floor(position), colors.length - 2);
  return dithers(x, y, position - index) ? colors[index + 1] : colors[index];
}

/** A repeatable random source, so regenerating the art only changes what was edited. */
export function createRandom(seed) {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Stamps ASCII art: each character looks up a color in `key`; anything else is left alone. */
export function stamp(canvas, art, key, left, top, { wraps = false } = {}) {
  art.forEach((row, dy) => {
    [...row].forEach((character, dx) => {
      const color = key[character];
      if (!color) return;
      const x = wraps ? (left + dx + canvas.width) % canvas.width : left + dx;
      const y = wraps ? (top + dy + canvas.height) % canvas.height : top + dy;
      canvas.put(x, y, color);
    });
  });
}

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const INDEXED_COLOR = 3;
const MAX_PALETTE = 256;

const CRC_TABLE = Uint32Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let bit = 0; bit < 8; bit++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c;
});

function crc32(buffer) {
  let crc = 0xffffffff;
  for (const byte of buffer) crc = CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, crc]);
}

/** Encodes the canvas as an indexed PNG, which keeps flat pixel art to a few kilobytes. */
function encodePng({ width, height, pixels }) {
  const palette = [...new Set(pixels)].sort((a, b) => (a === null ? -1 : b === null ? 1 : a.localeCompare(b)));
  if (palette.length > MAX_PALETTE) throw new Error(`${palette.length} colors do not fit an indexed PNG`);
  const indexes = new Map(palette.map((color, index) => [color, index]));

  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = INDEXED_COLOR;

  const rows = Buffer.alloc((width + 1) * height);
  pixels.forEach((color, i) => {
    const y = Math.floor(i / width);
    rows[y * (width + 1) + 1 + (i % width)] = indexes.get(color);
  });

  const rgb = Buffer.from(palette.map((color) => (color ?? '#000000').slice(1)).join(''), 'hex');
  const alpha = palette[0] === null ? [chunk('tRNS', Buffer.from([0]))] : [];

  return Buffer.concat([
    PNG_SIGNATURE,
    chunk('IHDR', header),
    chunk('PLTE', rgb),
    ...alpha,
    chunk('IDAT', deflateSync(rows, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

export function savePng(folder, name, canvas) {
  const png = encodePng(canvas);
  mkdirSync(folder, { recursive: true });
  writeFileSync(new URL(`${name}.png`, folder), png);
  console.log(`${name}.png  ${canvas.width}x${canvas.height}  ${(png.length / 1024).toFixed(1)} KB`);
}
