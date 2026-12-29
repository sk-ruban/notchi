import assert from 'node:assert/strict';
import { test } from 'node:test';
import { loopSeconds, sheetName, spriteMotion, type SpriteLibrary } from '../src/demo/sprites.ts';

const libraryOf = (...names: string[]): SpriteLibrary =>
  Object.fromEntries(names.map((name) => [name, { src: `${name}.png`, frames: 6 }]));

const LIBRARY = libraryOf(
  'devin_idle_neutral', 'devin_idle_happy', 'devin_idle_sad',
  'devin_working_neutral', 'devin_working_happy',
  'devin_waiting_sad',
);

const SHEET_BY_STATE = [
  { task: 'working', mood: 'elated', sheet: 'devin_working_happy' },
  { task: 'waiting', mood: 'sob', sheet: 'devin_waiting_sad' },
  { task: 'working', mood: 'sad', sheet: 'devin_working_neutral' },
  { task: 'reading', mood: 'happy', sheet: 'devin_idle_happy' },
  { task: 'compacting', mood: 'neutral', sheet: 'devin_idle_neutral' },
] as const;

for (const { task, mood, sheet } of SHEET_BY_STATE) {
  test(`${mood} while ${task} plays ${sheet} when nothing closer is drawn`, () => {
    assert.equal(sheetName(LIBRARY, 'devin', task, mood), sheet);
  });
}

const LOOP_BY_SHEET = [
  { name: 'claude_idle_neutral', task: 'idle', frames: 6, seconds: 2 },
  { name: 'claude_idle_happy', task: 'idle', frames: 14, seconds: 2 },
  { name: 'codex_working_happy', task: 'working', frames: 14, seconds: 2 },
  { name: 'claude_working_happy', task: 'working', frames: 6, seconds: 1.5 },
  { name: 'devin_sleeping_neutral', task: 'sleeping', frames: 6, seconds: 3 },
] as const;

for (const { name, task, frames, seconds } of LOOP_BY_SHEET) {
  test(`${name} loops every ${seconds} seconds`, () => assert.equal(loopSeconds(name, task, frames), seconds));
}

test('a sleeping mascot stays completely still', () => {
  assert.deepEqual(spriteMotion('sleeping', 'neutral', 'island'), { bobSeconds: 0, bobPixels: 0, swayDegrees: 0, trembles: false });
});

test('a sobbing mascot trembles instead of bobbing', () => {
  const { bobPixels, trembles } = spriteMotion('idle', 'sob', 'island');
  assert.deepEqual({ bobPixels, trembles }, { bobPixels: 0, trembles: true });
});
