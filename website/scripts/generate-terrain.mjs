// Draws the page terrain and the demo desktop's wallpapers. Run with `npm run terrain` after editing.
// The base colors are sampled from the app's own island tiles, so the page and the notch match.
import { createCanvas, createRandom, dithers, ramp, savePng, stamp } from './pixel-canvas.mjs';

const OUTPUT = new URL('../src/assets/terrain/', import.meta.url);

const WALLPAPER = { width: 312, height: 200 };
const TILE_SIZE = 160;

/** Adds the midpoint between neighbors, so each dithered band only has a small step to hide. */
const smooth = (colors) =>
  colors.flatMap((color, i) => (i === 0 ? color : [mix(colors[i - 1], color), color]));

function mix(a, b) {
  const channels = [1, 3, 5].map((at) => Math.round((parseInt(a.slice(at, at + 2), 16) + parseInt(b.slice(at, at + 2), 16)) / 2));
  return `#${channels.map((channel) => channel.toString(16).padStart(2, '0')).join('')}`;
}

function fillSky(canvas, stops, horizon) {
  const colors = smooth(smooth(stops));
  for (let y = 0; y < horizon; y++) {
    for (let x = 0; x < canvas.width; x++) canvas.put(x, y, ramp(colors, y / horizon, x, y));
  }
}

/** Fills from a ridge line down. `shade(x, y, depth)` picks the color, where depth 0 is the ridge itself. */
function fillBelow(canvas, ridge, shade, bottom = canvas.height) {
  for (let x = 0; x < canvas.width; x++) {
    const top = Math.round(ridge(x));
    for (let y = Math.max(top, 0); y < bottom; y++) canvas.put(x, y, shade(x, y, y - top));
  }
}

function fillDisc(canvas, cx, cy, radius, shade) {
  for (let y = Math.floor(cy - radius); y <= cy + radius; y++) {
    for (let x = Math.floor(cx - radius); x <= cx + radius; x++) {
      const distance = Math.hypot(x + 0.5 - cx, y + 0.5 - cy) / radius;
      if (distance > 1) continue;
      const color = shade(x, y, distance);
      if (color) canvas.put(x, y, color);
    }
  }
}

/** Layered sines read as rolling land without the jaggedness of noise. */
const rolling = (base, waves) => (x) =>
  waves.reduce((y, [length, height, phase]) => y + Math.sin((x / length) * Math.PI * 2 + phase) * height, base);

/** Slopes between points: straight for mountains, or eased in and out for hills. */
const peaks = (points, ease = (t) => t) => (x) => {
  const next = Math.max(points.findIndex(([px]) => px >= x), 1);
  const [x0, y0] = points[next - 1];
  const [x1, y1] = points[next];
  return y0 + ease((x - x0) / (x1 - x0)) * (y1 - y0);
};
const gently = (t) => t * t * (3 - 2 * t);

/** Puffs along a flat base, lit from above. */
function drawCloud(canvas, left, base, puffs, { light, body, shade }) {
  const inside = (x, y) => y <= base && puffs.some(([dx, dy, r]) => Math.hypot(x - left - dx, (y - base + dy) * 1.15) <= r);
  const extent = Math.max(...puffs.map(([dx, , r]) => dx + r)) + 2;
  const height = Math.max(...puffs.map(([, dy, r]) => dy + r)) + 2;
  for (let y = base - height; y <= base; y++) {
    for (let x = left - 2; x <= left + extent; x++) {
      if (!inside(x, y)) continue;
      const nearBase = base - y;
      const lit = !inside(x, y - 2) || !inside(x - 1, y - 2);
      if (lit) canvas.put(x, y, light);
      else if (nearBase < 2 || (nearBase < 5 && dithers(x, y, 0.55 - nearBase * 0.08))) canvas.put(x, y, shade);
      else canvas.put(x, y, body);
    }
  }
}

const CLOUDS = [
  { left: 14, base: 40, puffs: [[7, 1, 6], [15, 5, 9], [26, 4, 8], [35, 1, 6]] },
  { left: 92, base: 64, puffs: [[4, 0, 4], [10, 3, 6], [18, 1, 5]] },
  { left: 206, base: 33, puffs: [[6, 0, 5], [14, 4, 8], [25, 7, 10], [37, 3, 8], [46, 0, 5]] },
  { left: 268, base: 66, puffs: [[5, 1, 5], [13, 3, 6], [21, 0, 5]] },
];

function drawClouds(colors) {
  const canvas = createCanvas(WALLPAPER.width, 80);
  CLOUDS.forEach(({ left, base, puffs }) => drawCloud(canvas, left, base, puffs, colors));
  return canvas;
}

const TREE = [
  '....oooooo....',
  '..oohhhhmmoo..',
  '.ohhhhmmmmmmo.',
  '.ohhmmmmmmmdo.',
  'ohhmmmmmmmmddo',
  'ohmmmmhhmmmddo',
  'ommmmmmmmmdddo',
  'ommmmmmmmddddo',
  '.oddmmmdddddo.',
  '..ooddddddoo..',
  '....oottoo....',
  '.....ottto....',
  '.....otto.....',
];

const TUFTS = [
  ['..t..', 't.t.t', 't...t'],
  ['.t...', '.t.t.', 't...t'],
  ['..t..', 't.t..', '.t..t'],
];

function drawGrassWallpaper() {
  const canvas = createCanvas(WALLPAPER.width, WALLPAPER.height);
  const random = createRandom(7);
  fillSky(canvas, ['#69b6ec', '#86c7f0', '#a9d9f2', '#cfebf0', '#f0f4da', '#fff0c4'], 138);

  const sun = { x: 236, y: 112 };
  fillDisc(canvas, sun.x, sun.y, 30, (x, y, d) => (dithers(x, y, (1 - d) * 0.75) ? '#fff6d8' : null));
  fillDisc(canvas, sun.x, sun.y, 12, () => '#fffbe9');

  const mountains = peaks([[0, 112], [26, 98], [48, 109], [78, 88], [104, 108], [130, 100], [158, 114], [196, 104], [226, 116], [262, 97], [290, 110], [312, 102]]);
  fillBelow(canvas, mountains, (x, y, depth) => {
    const facesSun = mountains(x + 1) > mountains(x);
    if (depth < 5 && mountains(x) < 103) return facesSun ? '#f4fbf4' : '#cfe6ea';
    return ramp(facesSun ? ['#9ccfd2', '#a9d8cf'] : ['#7fbac8', '#93cac7'], depth / 34, x, y);
  });

  const farHills = rolling(124, [[150, 7, 0.6], [61, 2.5, 2.1]]);
  fillBelow(canvas, farHills, (x, y, depth) => (depth < 1 ? '#a5ddb9' : ramp(['#7fc9a6', '#6dba9a'], depth / 24, x, y)));

  const midHills = rolling(143, [[210, 9, 3.4], [83, 3, 0.4]]);
  fillBelow(canvas, midHills, (x, y, depth) => (depth < 1 ? '#8fd6af' : ramp(['#5fb28e', '#54a584'], depth / 30, x, y)));

  const treeColors = { o: '#1f5a49', h: '#5fb488', m: '#3d9470', d: '#2c7a5d', t: '#7a5138' };
  [[22, 0], [35, 3], [52, 1], [262, 2], [279, 0], [292, 4]].forEach(([x, drop]) =>
    stamp(canvas, TREE, treeColors, x, Math.round(midHills(x + 7)) - 10 + drop));

  const meadow = rolling(166, [[260, 7, 1.2], [97, 2, 0]]);
  fillBelow(canvas, meadow, (x, y, depth) => {
    if (depth < 1) return '#a6e0bd';
    return dithers(x, y, 0.45 - depth / 26) ? '#8fd3b0' : '#77c3a1';
  });
  for (let i = 0; i < 46; i++) {
    const x = Math.floor(random() * canvas.width);
    const y = Math.round(meadow(x) + 6 + random() * (canvas.height - meadow(x) - 8));
    const tone = random() < 0.5 ? '#46a27d' : '#b0e4c3';
    stamp(canvas, TUFTS[i % TUFTS.length], { t: tone }, x, y);
  }
  for (let i = 0; i < 26; i++) {
    const x = Math.floor(random() * canvas.width);
    const y = Math.round(meadow(x) + 5 + random() * 26);
    const petal = ['#ffffff', '#ffd76b', '#f9a27a'][i % 3];
    canvas.put(x, y, petal);
    canvas.put(x + 1, y, petal);
    canvas.put(x, y + 1, '#46a27d');
  }
  return canvas;
}

const PALM = [
  '.....gg...ggg....',
  '..gggGGg.gGGGgg..',
  '.gGGg.gGgGg..gGg.',
  'gGg.gggGGGggg..gg',
  'g..gGGgtTgGGGg...',
  '..gGg..tT..ggGg..',
  '..gg...tT....gg..',
  '..g....Tt.....g..',
  '.......Tt........',
  '......Ttt........',
  '......Tt.........',
  '......Tt.........',
  '.....Ttt.........',
  '.....Tt..........',
  '.....Ttt.........',
];

const BOAT = [
  '....w.....',
  '....ww....',
  '...wwwW...',
  '...wwwWW..',
  '..wwwwWWW.',
  '....m.....',
  'bbbbbbbbbb',
  '.BBBBBBBB.',
];

function drawWaterWallpaper() {
  const canvas = createCanvas(WALLPAPER.width, WALLPAPER.height);
  const random = createRandom(21);
  const horizon = 112;
  fillSky(canvas, ['#7fc6f2', '#9ad5f4', '#b9e4f4', '#daf1ee', '#fbf3d6', '#ffe8bd'], horizon);

  const sun = { x: 92, y: 96 };
  fillDisc(canvas, sun.x, sun.y, 30, (x, y, d) => (dithers(x, y, (1 - d) * 0.8) ? '#fff6d8' : null));
  fillDisc(canvas, sun.x, sun.y, 11, () => '#fffbe9');

  for (let y = horizon; y < canvas.height; y++) {
    const depth = (y - horizon) / (canvas.height - horizon);
    for (let x = 0; x < canvas.width; x++) canvas.put(x, y, ramp(['#6fb0ea', '#5098e0', '#4883da', '#4878d8', '#4370cf'], depth, x, y));
  }

  // Ripples lengthen toward the viewer, which is what makes flat bands read as distance.
  for (let y = horizon + 2; y < canvas.height; y += 2) {
    const depth = (y - horizon) / (canvas.height - horizon);
    const count = Math.round(20 - depth * 11);
    for (let i = 0; i < count; i++) {
      const length = Math.round(2 + depth * 12 * random() + depth * 5);
      const left = Math.floor(random() * (canvas.width + length)) - length;
      const tone = random() < 0.62 ? '#6db1ee' : '#8fc9f5';
      for (let dx = 0; dx < length; dx++) canvas.put(left + dx, y, tone);
      if (length > 7) for (let dx = 2; dx < length - 3; dx++) canvas.put(left + dx, y + 1, '#4169c4');
    }
  }

  for (let y = horizon; y < horizon + 58; y++) {
    const depth = (y - horizon) / 58;
    const half = 5 + depth * 17;
    for (let x = Math.floor(sun.x - half); x <= sun.x + half; x++) {
      const falloff = 1 - Math.abs(x - sun.x) / half;
      if ((y + Math.floor(x / 5)) % 3 !== 0 && dithers(x, y, falloff * (0.95 - depth * 0.8))) canvas.put(x, y, '#fff1cd');
    }
  }

  const island = { left: 206, width: 74, base: 128 };
  const shore = (x) => island.base - Math.max(0, Math.sin(((x - island.left) / island.width) * Math.PI)) * 13;
  for (let x = island.left; x < island.left + island.width; x++) {
    const top = Math.round(shore(x));
    for (let y = top; y <= island.base; y++) {
      const depth = y - top;
      const sandy = island.base - y < 4;
      canvas.put(x, y, sandy ? (dithers(x, y, 0.3) ? '#e3c58d' : '#f4deab') : depth < 1 ? '#a6e0bd' : ramp(['#77c3a1', '#54a584'], depth / 9, x, y));
    }
    if (x % 5 !== 0) canvas.put(x, island.base + 1, '#d9f1fb');
    if (x % 7 < 4) canvas.put(x + 2, island.base + 3, '#8fc9f5');
  }
  const palmColors = { g: '#2c7a5d', G: '#4fae83', t: '#b9875a', T: '#8a5f3f' };
  stamp(canvas, PALM, palmColors, 226, 102);
  stamp(canvas, PALM.map((row) => [...row].reverse().join('')), palmColors, 243, 105);

  stamp(canvas, BOAT, { w: '#ffffff', W: '#d6e8f4', m: '#7a5138', b: '#f37a43', B: '#b9512a' }, 142, 107);
  for (let dx = -3; dx < 14; dx++) if (dx % 4 !== 0) canvas.put(142 + dx, 115, '#d9f1fb');
  return canvas;
}

/** A bowl seen at an angle: a lit far rim, a shadowed near wall, and a flat floor. */
function drawCrater(canvas, cx, cy, radius, squash) {
  const height = radius * squash;
  for (let y = Math.floor(cy - height - 2); y <= cy + height + 2; y++) {
    for (let x = Math.floor(cx - radius - 2); x <= cx + radius + 2; x++) {
      const dx = (x + 0.5 - cx) / radius;
      const dy = (y + 0.5 - cy) / height;
      const distance = Math.hypot(dx, dy);
      if (distance > 1.12) continue;
      if (distance > 0.94) canvas.put(x, y, dy < 0.1 ? '#cdc79f' : '#b8b089');
      else if (distance > 0.62) canvas.put(x, y, dy < -0.05 ? (dithers(x, y, 0.35) ? '#8a8163' : '#787058') : dithers(x, y, 0.3) ? '#a69d78' : '#b1a983');
      else canvas.put(x, y, dithers(x, y, 0.2) ? '#9a916e' : '#908870');
    }
  }
}

function drawGroundWallpaper() {
  const canvas = createCanvas(WALLPAPER.width, WALLPAPER.height);
  const random = createRandom(5);
  const horizon = 124;
  fillSky(canvas, ['#e2a07c', '#ebb488', '#f2c899', '#f7dbae', '#fbeac6', '#fdf3da'], horizon + 8);

  const planet = { x: 232, y: 66, radius: 34 };
  fillDisc(canvas, planet.x, planet.y, planet.radius, (x, y, d) => {
    const lit = (x - planet.x) * -0.5 + (y - planet.y) * -0.6;
    const band = Math.sin((y - planet.y + (x - planet.x) * 0.28) * 0.42) > 0.35;
    if (d > 0.97) return '#f6cfa6';
    if (lit < -14 && dithers(x, y, (-lit - 14) / 15)) return band ? '#dd9f7d' : '#e2a986';
    return band ? '#f0bd93' : '#f5cba1';
  });
  fillDisc(canvas, 128, 40, 7, (x, y) => ((x - 128) * 0.6 + (y - 40) * 0.7 > 2 ? '#e6ac85' : '#fbe3bd'));

  const mesas = peaks([[0, 112], [18, 111], [24, 100], [58, 99], [66, 112], [112, 116], [120, 107], [139, 106], [147, 117], [216, 119], [224, 109], [262, 107], [270, 117], [292, 112], [312, 110]]);
  fillBelow(canvas, mesas, (x, y, depth) => (depth < 1 ? '#e3b48f' : ramp(['#c99a7c', '#d3a888'], depth / 22, x, y)));

  const dunes = rolling(128, [[190, 5, 1.1], [71, 2, 0.2]]);
  fillBelow(canvas, dunes, (x, y, depth) => (depth < 1 ? '#d8cfa5' : ramp(['#bdb48c', '#aba27d'], depth / 26, x, y)));

  const plain = rolling(150, [[280, 6, 4], [90, 2, 1]]);
  fillBelow(canvas, plain, (x, y, depth) => (depth < 1 ? '#c8c09a' : dithers(x, y, 0.4 - depth / 30) ? '#b8b089' : '#a8a07b'));

  drawCrater(canvas, 60, 172, 24, 0.42);
  drawCrater(canvas, 236, 182, 32, 0.42);
  drawCrater(canvas, 158, 162, 11, 0.4);
  drawCrater(canvas, 122, 190, 14, 0.42);
  drawCrater(canvas, 290, 158, 9, 0.38);

  for (let i = 0; i < 60; i++) {
    const x = Math.floor(random() * canvas.width);
    const y = Math.round(plain(x) + 3 + random() * 44);
    canvas.put(x, y, '#cdc79f');
    canvas.put(x + 1, y, '#b8b089');
    canvas.put(x, y + 1, '#787058');
    canvas.put(x + 1, y + 1, '#787058');
  }
  return canvas;
}

/** Scatters marks over a seamless tile, keeping them apart so no clump gives away the repeat. */
function scatter(random, count, minimumGap, place) {
  const placed = [];
  for (let attempt = 0; placed.length < count && attempt < count * 60; attempt++) {
    const x = Math.floor(random() * TILE_SIZE);
    const y = Math.floor(random() * TILE_SIZE);
    const apart = (a, b) => Math.min(Math.abs(a - b), TILE_SIZE - Math.abs(a - b));
    if (placed.some(([px, py]) => Math.hypot(apart(px, x), apart(py, y)) < minimumGap)) continue;
    placed.push([x, y]);
    place(x, y, placed.length);
  }
}

function drawGrassTile() {
  const canvas = createCanvas(TILE_SIZE, TILE_SIZE, '#77c3a1');
  scatter(createRandom(3), 17, 30, (x, y, i) => {
    stamp(canvas, TUFTS[i % TUFTS.length], { t: ['#6bb794', '#87cbab', '#93d5b3'][i % 3] }, x, y, { wraps: true });
  });
  return canvas;
}

const RIPPLES = [
  ['..rrrr..', 'rr....rr'],
  ['rrr....', '...rrrr'],
  ['..rrrrrr', 'rr......'],
];

function drawWaterTile() {
  const canvas = createCanvas(TILE_SIZE, TILE_SIZE, '#3b68c6');
  scatter(createRandom(9), 17, 30, (x, y, i) => {
    stamp(canvas, RIPPLES[i % RIPPLES.length], { r: ['#4773ce', '#3561bc', '#537fd6'][i % 3] }, x, y, { wraps: true });
  });
  return canvas;
}

const PEBBLES = [
  ['.ll.', 'lbbs', '.ss.'],
  ['ll.', 'bbs', '.s.'],
  ['l.', 'bs'],
];

const SMALL_CRATER = [
  '...ssssss...',
  '.ssssssssss.',
  'sssffffffsss',
  'ssffffffffss',
  'lsffffffffsl',
  'llffffffffll',
  '.llffffffll.',
  '...llllll...',
];

function drawGroundTile() {
  const canvas = createCanvas(TILE_SIZE, TILE_SIZE, '#c2b98f');
  scatter(createRandom(12), 17, 30, (x, y, i) => {
    const art = i % 5 === 0 ? SMALL_CRATER : PEBBLES[i % PEBBLES.length];
    stamp(canvas, art, { l: '#d3cba4', b: '#b5ac84', s: '#aba27b', f: '#b8af87' }, x, y, { wraps: true });
  });
  return canvas;
}

/** The silhouette the page ends on. Used as a mask, so it takes the terrain's own color. */
function drawHill() {
  const canvas = createCanvas(WALLPAPER.width, 30);
  // Level under each of the three mascots. Closing.svelte places them, so the two have to change together.
  const ridge = peaks([[0, 26], [22, 24], [72, 13], [122, 13], [132, 9], [180, 9], [190, 14], [240, 14], [284, 25], [312, 26]], gently);
  fillBelow(canvas, ridge, (x, y, depth) => (depth > 5 || dithers(x, y, 0.35 + depth * 0.13) || depth === 0 ? '#000000' : null));
  return canvas;
}

savePng(OUTPUT, 'wallpaper-grass', drawGrassWallpaper());
savePng(OUTPUT, 'wallpaper-water', drawWaterWallpaper());
savePng(OUTPUT, 'wallpaper-ground', drawGroundWallpaper());
savePng(OUTPUT, 'clouds-cool', drawClouds({ light: '#ffffff', body: '#f3fafd', shade: '#c9e3f1' }));
savePng(OUTPUT, 'clouds-warm', drawClouds({ light: '#fff6e2', body: '#fbe6c6', shade: '#efc59c' }));
savePng(OUTPUT, 'page-grass', drawGrassTile());
savePng(OUTPUT, 'page-water', drawWaterTile());
savePng(OUTPUT, 'page-ground', drawGroundTile());
savePng(OUTPUT, 'page-hill', drawHill());
