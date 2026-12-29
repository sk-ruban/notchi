// Draws the feature icons, each acting out its own title. Run with `npm run icons` after editing.
// Pixel size, outline and light follow the mascots' sheets, and so does the format: one row of square frames.
import { createCanvas, savePng, stamp } from './pixel-canvas.mjs';

const OUTPUT = new URL('../src/assets/features/', import.meta.url);

const SIZE = 40;
const FRAMES = 12;

// CRAB, BLUE and BUBBLE are sampled from the mascots, and the rest are mixed to match.
// `lit` and `dark` outline the side facing the light and the side facing away.
const CRAB = { light: '#f6ac81', body: '#f47b42', shade: '#c5522f', lit: '#7f3f32', dark: '#332121' };
const BLUE = { light: '#8fb6f2', body: '#4379d4', shade: '#3452a8', lit: '#314751', dark: '#1b2336' };
const CARDBOARD = { light: '#f8d79f', body: '#e6ac69', shade: '#c47f4f', lit: '#6d4540', dark: '#2d1a24' };
const GOLD = { light: '#ffeaa6', body: '#fcc545', shade: '#d98e2b', lit: '#7d5023', dark: '#3a2418' };
const STEEL = { light: '#ffffff', body: '#cfd5de', shade: '#949dac', lit: '#4b5563', dark: '#1f2530' };
const BLACK = { light: '#69748a', body: '#1f232c', shade: '#12151b', lit: '#07080a', dark: '#07080a' };
const HEART = { body: '#ff6b81', lit: '#7f2f45', dark: '#3a1524' };
const BUBBLE = { lit: '#603b30', dark: '#522a1f' };
const EYE = '#332121';
const WHITE = '#ffffff';

const EYES = {
  open: ['le', 'le', 'ee', 'ee'],
  happy: ['.ee.', 'e..e'],
  closed: ['eeee'],
  wide: ['lle', 'lle', 'lle', 'eee', 'eee', 'eee'],
  wideHappy: ['.eee.', 'ee.ee', 'e...e'],
};

const GLYPHS = {
  A: ['...##...', '...##...', '..####..', '..#..#..', '.##..##.', '.######.', '##....##', '##....##'],
  あ: ['...#.....', '.#######.', '...#.....', '...#.##..', '..#####..', '.##.#..#.', '#.#.#..#.', '#.##...#.', '.##..##..'],
  ế: ['......##', '..#..#..', '.#.#....', '........', '..####..', '.##..##.', '.######.', '.##.....', '..####..'],
  文: ['.....##.....', '......##....', '############', '..##....##..', '...##..##...', '....####....', '.....##.....', '....####....', '..###..###..', '###......###'],
  한: ['...##...##..', '.######.##..', '........##..', '..####..####', '.##..##.##..', '..####..##..', '........##..', '.##.........', '.##.........', '.##########.'],
  Z: ['#####', '...#.', '..#..', '.#...', '#####'],
  z: ['.....', '####.', '..#..', '.#...', '####.'],
};

const layer = () => createCanvas(SIZE, SIZE);

function fill(canvas, x, y, width, height, color) {
  for (let dy = 0; dy < height; dy++) {
    for (let dx = 0; dx < width; dx++) canvas.put(x + dx, y + dy, color);
  }
}

/** A solid lit from the top left, with the shadow climbing its far corner like it does on the mascots. */
function block(canvas, x, y, width, height, { light, body, shade }, corner = 0) {
  fill(canvas, x, y, width, height, body);
  fill(canvas, x, y + height - 2, width, 2, shade);
  for (let step = 1; step <= corner; step++) {
    fill(canvas, x + width - 3 * (corner - step + 1), y + height - 2 - step, 3 * (corner - step + 1), 1, shade);
  }
  fill(canvas, x, y, width, 1, light);
  fill(canvas, x, y, 1, height - 2, light);
}

/** Stacks centered rows of [y, width], for round shapes. */
function dome(canvas, center, rows, { light, body, shade }) {
  for (const [y, width] of rows) {
    const x = center - width / 2;
    fill(canvas, x, y, width, 1, body);
    fill(canvas, x, y, 2, 1, light);
    fill(canvas, x + width - 3, y, 3, 1, shade);
  }
}

/** Puts a shape on the frame inside a two-pixel outline. */
function place(frame, shape, { lit, dark }, { dx = 0, dy = 0 } = {}) {
  for (let y = 0; y < SIZE; y++) {
    for (let x = 0; x < SIZE; x++) {
      const touches = (stepX, stepY) => shape.get(x + stepX, y + stepY) ?? shape.get(x + 2 * stepX, y + 2 * stepY);
      const color = shape.get(x, y)
        ?? (touches(-1, 0) || touches(0, -1) ? dark : touches(1, 0) || touches(0, 1) ? lit : null);
      if (color) frame.put(x + dx, y + dy, color);
    }
  }
}

function write(canvas, word, color, centerX, centerY) {
  const art = GLYPHS[word];
  stamp(canvas, art, { '#': color }, Math.floor(centerX - art[0].length / 2), Math.floor(centerY - art.length / 2));
}

function eyes(canvas, centers, y, look, ink = EYE) {
  const art = EYES[look];
  for (const center of centers) {
    stamp(canvas, art, { e: ink, l: CRAB.light }, Math.floor(center - art[0].length / 2) + 1, y - Math.floor(art.length / 2));
  }
}

/** The mascot at icon size. Its legs are only outlined by a pixel, or no daylight would show between them. */
function drawCrab(frame, { x, y, width, height, look = 'open', arms = [], dx = 0, dy = 0 }) {
  const body = layer();
  block(body, x, y, width, height, CRAB, 2);
  for (const arm of arms) {
    const armX = arm === 'left' ? x - 2 : x + width;
    fill(body, armX, y + 6, 2, 2, CRAB.body);
    if (arm === 'left') fill(body, armX, y + 6, 1, 2, CRAB.light);
  }
  eyes(body, [x + 3, x + width - 5], y + 5, look);
  place(frame, body, CRAB, { dx, dy });

  const inset = width < 16 ? 0 : 1;
  const legs = [inset, inset + 3, width - inset - 5, width - inset - 2].map((leg) => x + leg + dx);
  for (const leg of legs) fill(frame, leg - 1, y + height + dy, 4, 4, CRAB.dark);
  for (const leg of legs) fill(frame, leg, y + height + dy, 2, 3, CRAB.shade);
}

const isBetween = (step, first, last) => step >= first && step <= last;

const LAPTOP_HOP = [0, 0, -2, -4, -5, -4, -2, 0, 0, 0, 0, 0];

function drawLaptop(frame, step) {
  const dy = LAPTOP_HOP[step];
  const screen = layer();
  block(screen, 7, 13, 26, 19, CRAB, 3);
  fill(screen, 16, 13, 8, 3, BLACK.dark);
  eyes(screen, [12.5, 25.5], 22, isBetween(step, 2, 8) ? 'wideHappy' : 'wide');
  place(frame, screen, BLACK, { dy });

  const base = layer();
  block(base, 3, 34, 34, 4, STEEL);
  fill(base, 15, 34, 10, 1, STEEL.shade);
  place(frame, base, STEEL, { dy });
}

const LEFT_TAB = 4;
const RIGHT_TAB = 21;
const TAB_WIDTH = 15;
const TAB_JUMP = [[0, 0], [0, 0], [3, -3], [8, -5], [13, -3], [17, 0], [17, 0], [17, 0], [14, -3], [9, -5], [4, -3], [0, 0]];

function drawTabs(frame, step) {
  const [dx, dy] = TAB_JUMP[step];
  const isLeft = dx < (RIGHT_TAB - LEFT_TAB) / 2;
  const openTab = isLeft ? LEFT_TAB : RIGHT_TAB;

  const tabs = layer();
  for (const tab of [LEFT_TAB, RIGHT_TAB]) {
    const isOpen = tab === openTab;
    fill(tabs, tab, 20, TAB_WIDTH, 6, isOpen ? BLACK.light : BLACK.shade);
    if (isOpen) fill(tabs, tab + 1, 21, TAB_WIDTH - 2, 5, BLACK.body);
    fill(tabs, tab + 3, 22, 2, 2, isOpen ? CRAB.body : BLACK.light);
    fill(tabs, tab + 6, 23, 6, 1, BLACK.light);
  }

  const window = layer();
  fill(window, 3, 26, 34, 12, BLACK.light);
  fill(window, 4, 27, 32, 10, BLACK.body);
  fill(window, openTab + 1, 26, TAB_WIDTH - 2, 1, BLACK.body);
  stamp(window, ['oo...', '.oo..', '..oo.', '.oo..', 'oo...'], { o: isLeft ? CRAB.body : BLUE.light }, 7, 29);
  fill(window, isLeft ? 14 : 24, 29, 3, 5, WHITE);
  if (!isLeft) fill(window, 14, 31, 8, 1, BLACK.light);

  place(frame, tabs, BLACK);
  place(frame, window, BLACK);
  drawCrab(frame, { x: 4, y: 6, width: 14, height: 9, look: dy < 0 ? 'happy' : 'open', arms: ['left', 'right'], dx, dy });
}

const SNORE_RISE = [0, 0, 0, -1, -1, -2, -2, -2, -1, -1, 0, 0];

function drawSleepingBell(frame, step) {
  const bell = layer();
  dome(bell, 17, [
    [14, 4], [15, 4], [16, 8], [17, 10], [18, 12], [19, 14], [20, 14], [21, 16], [22, 16], [23, 16], [24, 16], [25, 16], [26, 16],
    [27, 18], [28, 18], [29, 20],
  ], GOLD);
  fill(bell, 6, 30, 22, 2, GOLD.shade);
  fill(bell, 14, 34, 6, 4, GOLD.shade);
  eyes(bell, [12.5, 20.5], 23, 'closed');
  place(frame, bell, GOLD, { dy: isBetween(step, 3, 8) ? 1 : 0 });

  const snore = layer();
  fill(snore, 27, 5, 9, 9, WHITE);
  fill(snore, 28, 4, 7, 1, WHITE);
  fill(snore, 27, 14, 3, 1, WHITE);
  fill(snore, 27, 15, 1, 1, WHITE);
  write(snore, isBetween(step, 3, 8) ? 'z' : 'Z', BUBBLE.lit, 31.5, 9);
  place(frame, snore, BUBBLE, { dy: SNORE_RISE[step] });
}

const GREETINGS = ['A', 'A', 'A', 'A', 'あ', 'あ', 'あ', 'あ', 'ế', 'ế', 'ế', 'ế'];
const REPLIES = ['文', '文', '한', '한', '한', '한', '한', '한', '文', '文', '文', '文'];

function drawBubbles(frame, step) {
  // Each bubble nods as its word changes.
  const nods = (words) => (words[step] !== words[(step + FRAMES - 1) % FRAMES] ? -1 : 0);

  const reply = layer();
  block(reply, 18, 17, 18, 16, CRAB);
  fill(reply, 29, 33, 5, 2, CRAB.shade);
  fill(reply, 32, 35, 2, 2, CRAB.shade);
  write(reply, REPLIES[step], WHITE, 27, 25);
  place(frame, reply, CRAB, { dy: nods(REPLIES) });

  const greeting = layer();
  fill(greeting, 4, 5, 18, 14, WHITE);
  fill(greeting, 6, 19, 5, 2, WHITE);
  fill(greeting, 6, 21, 3, 1, WHITE);
  fill(greeting, 6, 22, 1, 1, WHITE);
  write(greeting, GREETINGS[step], BUBBLE.lit, 13, 12);
  place(frame, greeting, BUBBLE, { dy: nods(GREETINGS) });
}

const WORK_HOP = [0, -2, -3, -3, -2, 0, 0, 0, 0, 0, 0, 0];
const HOME_HOP = [0, 0, 0, 0, 0, 0, -2, -3, -3, -2, 0, 0];

function drawAccounts(frame, step) {
  const homeHop = HOME_HOP[step];
  drawCrab(frame, { x: 20, y: 11, width: 15, height: 13, arms: ['right'], dy: homeHop });
  fill(frame, 20, 14 + homeHop, 15, 1, EYE);
  for (const lens of [21, 28]) {
    fill(frame, lens, 14 + homeHop, 6, 4, EYE);
    fill(frame, lens + 1, 15 + homeHop, 2, 1, WHITE);
  }

  const workHop = WORK_HOP[step];
  drawCrab(frame, { x: 4, y: 20, width: 16, height: 14, arms: ['left'], dy: workHop });
  stamp(frame, ['lb....lb', 'bbbddbbb', 'bbbddbbb', 'bb....bb'], { l: BLUE.light, b: BLUE.body, d: BLUE.dark }, 8, 29 + workHop);
}

const HAMMER_IS_DOWN = [false, false, false, false, true, true, false, false, false, true, true, false];
const NAIL_TOP = [31, 31, 31, 31, 32, 32, 32, 32, 32, 33, 33, 31];

function drawBuilder(frame, step) {
  const isDown = HAMMER_IS_DOWN[step];

  const nail = layer();
  fill(nail, 31, NAIL_TOP[step], 6, 2, STEEL.body);
  fill(nail, 33, NAIL_TOP[step] + 2, 2, 38 - NAIL_TOP[step] - 2, STEEL.shade);
  place(frame, nail, STEEL);

  const hammer = layer();
  if (isDown) {
    fill(hammer, 24, 25, 9, 2, CARDBOARD.body);
    block(hammer, 32, NAIL_TOP[step] - 10, 5, 10, STEEL);
  } else {
    fill(hammer, 28, 15, 2, 12, CARDBOARD.body);
    block(hammer, 25, 9, 10, 5, STEEL);
  }
  place(frame, hammer, STEEL);

  const arm = layer();
  fill(arm, 20, 25, isDown ? 5 : 9, 1, CRAB.light);
  fill(arm, 20, 26, isDown ? 5 : 9, 2, CRAB.body);
  place(frame, arm, CRAB);
  drawCrab(frame, { x: 3, y: 22, width: 18, height: 12, look: isDown ? 'happy' : 'open' });
  fill(frame, 21, 26, 2, 2, CRAB.body);

  const hat = layer();
  dome(hat, 12, [[12, 8], [13, 12], [14, 14], [15, 14], [16, 14], [17, 14], [18, 14], [19, 14]], GOLD);
  fill(hat, 10, 11, 4, 7, GOLD.light);
  fill(hat, 13, 11, 1, 7, GOLD.shade);
  fill(hat, 2, 20, 22, 2, GOLD.body);
  fill(hat, 2, 20, 22, 1, GOLD.light);
  place(frame, hat, GOLD, { dy: isDown ? 1 : 0 });
}

const HEAD_SHAKE = [0, 0, -1, -2, -1, 1, 2, 1, -1, -2, -1, 0];

function drawPadlock(frame, step) {
  const dx = HEAD_SHAKE[step];
  const shackle = layer();
  fill(shackle, 14, 7, 12, 3, STEEL.body);
  fill(shackle, 12, 9, 4, 12, STEEL.body);
  fill(shackle, 24, 9, 4, 12, STEEL.shade);
  fill(shackle, 12, 9, 1, 12, STEEL.light);
  fill(shackle, 14, 7, 12, 1, STEEL.light);
  place(frame, shackle, STEEL, { dx });

  const body = layer();
  block(body, 8, 20, 24, 18, BLUE, 3);
  eyes(body, [13, 25], 26, 'closed', BLUE.dark);
  fill(body, 18, 28, 4, 3, BLUE.dark);
  fill(body, 19, 31, 2, 3, BLUE.dark);
  place(frame, body, BLUE, { dx });
}

const CRAB_PEEK = [0, 1, -2, -5, -6, -6, -6, -6, -5, -2, 0, 0];
const HEART_TOP = [null, null, null, null, 9, 7, 6, 5, 4, null, null, null];

function drawBox(frame, step) {
  const flaps = layer();
  for (let reach = 0; reach < 9; reach++) {
    const y = 21 + Math.floor(reach * 0.6);
    fill(flaps, 2 + reach, y, 1, 4, CARDBOARD.light);
    fill(flaps, 37 - reach, y, 1, 4, CARDBOARD.shade);
  }
  place(frame, flaps, CARDBOARD);

  const inside = layer();
  fill(inside, 10, 24, 20, 3, CARDBOARD.lit);
  place(frame, inside, CARDBOARD);

  const visitor = layer();
  block(visitor, 12, 12, 16, 22, CRAB);
  eyes(visitor, [15, 23], 17, CRAB_PEEK[step] < -4 ? 'happy' : 'open');
  place(frame, visitor, CRAB, { dy: CRAB_PEEK[step] });

  const front = layer();
  block(front, 9, 27, 22, 11, CARDBOARD);
  stamp(front, ['..x...x.x..', '.x....x..x.', 'x....x....x', '.x...x...x.', '..x.x...x..'], { x: CARDBOARD.lit }, 14, 29);
  place(frame, front, CARDBOARD);

  if (HEART_TOP[step] !== null) {
    const heart = layer();
    stamp(heart, ['hh.hh', 'hhhhh', 'hhhhh', '.hhh.', '..h..'], { h: HEART.body }, 32, HEART_TOP[step]);
    fill(heart, 32, HEART_TOP[step], 1, 1, WHITE);
    place(frame, heart, HEART);
  }
}

const ICONS = {
  native: drawLaptop,
  tabs: drawTabs,
  quiet: drawSleepingBell,
  languages: drawBubbles,
  accounts: drawAccounts,
  hooks: drawBuilder,
  privacy: drawPadlock,
  'open-source': drawBox,
};

for (const [name, draw] of Object.entries(ICONS)) {
  const sheet = createCanvas(SIZE * FRAMES, SIZE);
  for (let step = 0; step < FRAMES; step++) {
    const frame = layer();
    draw(frame, step);
    for (let y = 0; y < SIZE; y++) {
      for (let x = 0; x < SIZE; x++) sheet.put(step * SIZE + x, y, frame.get(x, y));
    }
  }
  savePng(OUTPUT, name, sheet);
}
