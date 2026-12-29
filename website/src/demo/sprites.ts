// Mirrors the app's NotchiState.swift: which sheet a mascot plays, how fast, and how it moves.

export type Provider = 'claude' | 'codex' | 'devin';
export type Task = 'idle' | 'working' | 'reading' | 'compacting' | 'waiting' | 'sleeping' | 'waving';
export type Mood = 'neutral' | 'happy' | 'elated' | 'sad' | 'sob';

export interface SpriteSheet {
  src: string;
  frames: number;
}

export type SpriteLibrary = Record<string, SpriteSheet>;

const FRAMES_PER_SECOND: Record<Task, number> = {
  idle: 3,
  waiting: 3,
  reading: 3,
  working: 4,
  sleeping: 2,
  compacting: 6,
  waving: 9.6,
};

// The happier sheets have many more frames, so they play faster to keep the same pace.
const EXPRESSIVE_FRAMES_PER_SECOND = 7;
const EXPRESSIVE_SHEETS = /_idle_(happy|elated)$|^codex_working_happy$/;

const NEARBY_MOOD: Partial<Record<Mood, Mood>> = { elated: 'happy', sob: 'sad' };

/** Not every mascot is drawn in every mood, so fall back to the closest one that is. */
export function sheetName(library: SpriteLibrary, provider: Provider, task: Task, mood: Mood): string {
  const nearby = NEARBY_MOOD[mood] ?? mood;
  const candidates = [task, 'idle'].flatMap((action) =>
    [mood, nearby, 'neutral'].map((feeling) => `${provider}_${action}_${feeling}`));
  return candidates.find((name) => name in library) ?? `${provider}_idle_neutral`;
}

export function loopSeconds(name: string, task: Task, frames: number): number {
  return frames / (EXPRESSIVE_SHEETS.test(name) ? EXPRESSIVE_FRAMES_PER_SECOND : FRAMES_PER_SECOND[task]);
}

export interface SpriteMotion {
  bobSeconds: number;
  bobPixels: number;
  swayDegrees: number;
  trembles: boolean;
}

const STILL = { seconds: 0, pixels: 0 };

const ISLAND_BOB: Record<Task, { seconds: number; pixels: number }> = {
  idle: { seconds: 1.5, pixels: 1 },
  waiting: { seconds: 1.5, pixels: 1 },
  reading: { seconds: 1.5, pixels: 1 },
  working: { seconds: 1, pixels: 1.5 },
  sleeping: STILL,
  compacting: STILL,
  waving: STILL,
};

const NOTCH_BOB: Record<Task, { seconds: number; pixels: number }> = {
  idle: { seconds: 1.5, pixels: 1.5 },
  waiting: { seconds: 1.5, pixels: 0.5 },
  reading: { seconds: 1.5, pixels: 0.5 },
  working: { seconds: 0.4, pixels: 0.5 },
  sleeping: STILL,
  compacting: STILL,
  waving: STILL,
};

const SWAY_DEGREES: Record<Mood, number> = { neutral: 0.5, happy: 1, elated: 1.25, sad: 0.25, sob: 0.15 };

/** In the notch a mascot only bobs; on the island it also sways from its feet. */
export function spriteMotion(task: Task, mood: Mood, place: 'notch' | 'island'): SpriteMotion {
  const { seconds, pixels } = (place === 'notch' ? NOTCH_BOB : ISLAND_BOB)[task];
  return {
    bobSeconds: seconds,
    bobPixels: mood === 'sob' ? 0 : pixels,
    swayDegrees: place === 'notch' || task === 'sleeping' || task === 'compacting' ? 0 : SWAY_DEGREES[mood],
    trembles: mood === 'sob',
  };
}
