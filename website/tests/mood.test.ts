import assert from 'node:assert/strict';
import { test } from 'node:test';
import { currentMood, readMood, recordMood, type MoodScores } from '../src/demo/mood.ts';

const CALM: MoodScores = { happy: 0, sad: 0 };

const moodAfter = (prompts: string[], from = CALM) =>
  currentMood(prompts.reduce((scores, prompt) => recordMood(scores, readMood(prompt)), from));

const MOOD_BY_PROMPT = {
  'thanks': 'happy',
  'you’re a genius': 'happy',
  'you are a genius, thank you!!': 'elated',
  'I LOVE this': 'elated',
  'fix the broken checkout test': 'neutral',
  'add a settings page': 'neutral',
  'ugh, wrong file again': 'sob',
  'this is ugly, why': 'sad',
  'why is this STILL broken?!': 'sob',
  'you are useless and I hate this': 'sob',
  'that’s not bad': 'neutral',
  'this isn’t great, it’s terrible': 'sob',
  '💛': 'happy',
  '❤️': 'happy',
  '☀️': 'neutral',
};

for (const [prompt, mood] of Object.entries(MOOD_BY_PROMPT)) {
  test(`"${prompt}" leaves the mascot ${mood}`, () => assert.equal(moodAfter([prompt]), mood));
}

test('one compliment does not undo a sob', () => {
  assert.equal(moodAfter(['you are useless and I hate this', 'thanks']), 'sob');
});

test('enough compliments turn a sob into elation', () => {
  assert.equal(moodAfter(['you are useless and I hate this', 'thanks, I love you']), 'elated');
});

test('a barely happy mascot is neutral again after a neutral prompt', () => {
  assert.equal(moodAfter(['add a settings page'], { happy: 0.65, sad: 0 }), 'neutral');
});
