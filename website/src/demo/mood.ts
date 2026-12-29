// The app asks a small model how a prompt feels. The demo runs offline, so a word list stands in for it,
// feeding the same scores and thresholds as the app's EmotionState.swift.
import type { Mood } from './sprites';

export interface MoodScores {
  happy: number;
  sad: number;
}

export interface MoodReading {
  feeling: 'happy' | 'sad' | 'neutral';
  intensity: number;
}

const HAPPY_AT = 0.6;
const ELATED_AT = 0.9;
const SAD_AT = 0.45;
const SOB_AT = 0.9;
const FADE_ON_OTHER_FEELING = 0.9;
const FADE_ON_NEUTRAL = 0.85;

const STRONG = 0.75;
const CLEAR = 0.6;
const MILD = 0.3;

const PRAISE: [RegExp, number][] = [
  [/\b(love|amazing|incredible|genius|brilliant|perfect|awesome|legend|best|goat|gorgeous|adorable)\b/g, STRONG],
  [/\b(thanks?|thank you|thx|great|beautiful|nice|wow|yay|cute|well done|good (job|work|bot|boy|crab)|it works|worked)\b/g, CLEAR],
  [/\b(good|cool|please|neat|sweet|works)\b/g, MILD],
  // \u2764 is the heart in ❤️ without its invisible half, which ☀️ and many others share.
  [/[\u2764💛🧡🥰😍🎉🙌👏]/gu, STRONG],
];

const SCORN: [RegExp, number][] = [
  [/\b(hate|terrible|awful|useless|stupid|dumb|idiot|garbage|trash|worst|pathetic|moron|suck(s|ed)?|worthless|fired|shut up)\b/g, STRONG],
  [/\b(wtf|ugh|horrible|disappointed|annoying|ridiculous|crap|damn|lazy|liar|f+u+c+k\w*|sh[i1]t\w*|bad (job|bot|boy|crab))\b/g, CLEAR],
  [/\b(broken|broke|wrong|still|again|fail(s|ed|ing)?|bad|slow|ugly|why)\b/g, MILD],
  [/[😡🤬😤👎💔]/gu, STRONG],
];

const NEGATED = /\b(not|isn'?t|don'?t|doesn'?t|didn'?t|never|no)\s+(\w+\s+)?$/;
const SHOUTING_BONUS = 0.25;
const LETTERS_BEFORE_SHOUTING_COUNTS = 4;

function weigh(text: string, words: [RegExp, number][]): { kept: number; flipped: number } {
  let kept = 0;
  let flipped = 0;
  for (const [pattern, weight] of words) {
    for (const match of text.matchAll(pattern)) {
      if (NEGATED.test(text.slice(0, match.index))) flipped += weight;
      else kept += weight;
    }
  }
  return { kept, flipped };
}

function isShouting(text: string): boolean {
  const shoutedWord = text.match(/\b[A-Z]{2,}\b/g)?.join('') ?? '';
  return shoutedWord.length >= LETTERS_BEFORE_SHOUTING_COUNTS || /!{2,}|\?!|!\?/.test(text);
}

export function readMood(prompt: string): MoodReading {
  const text = prompt.toLowerCase().replaceAll('’', '\'');
  const praise = weigh(text, PRAISE);
  const scorn = weigh(text, SCORN);
  const happy = praise.kept + scorn.flipped;
  const sad = scorn.kept + praise.flipped;
  if (happy === sad) return { feeling: 'neutral', intensity: 0 };

  const intensity = Math.max(happy, sad) + (isShouting(prompt) ? SHOUTING_BONUS : 0);
  return { feeling: happy > sad ? 'happy' : 'sad', intensity: Math.min(intensity, 1) };
}

export function recordMood(scores: MoodScores, { feeling, intensity }: MoodReading): MoodScores {
  if (feeling === 'neutral') return { happy: scores.happy * FADE_ON_NEUTRAL, sad: scores.sad * FADE_ON_NEUTRAL };
  const other = feeling === 'happy' ? 'sad' : 'happy';
  return {
    ...scores,
    [feeling]: Math.min(scores[feeling] + intensity, 1),
    [other]: scores[other] * FADE_ON_OTHER_FEELING,
  };
}

export function currentMood({ happy, sad }: MoodScores): Mood {
  if (happy >= sad) {
    if (happy >= ELATED_AT) return 'elated';
    return happy >= HAPPY_AT ? 'happy' : 'neutral';
  }
  if (sad >= SOB_AT) return 'sob';
  return sad >= SAD_AT ? 'sad' : 'neutral';
}
