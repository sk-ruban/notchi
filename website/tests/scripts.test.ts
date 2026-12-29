import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readMood } from '../src/demo/mood.ts';
import { scriptFor, SUGGESTIONS, type Step } from '../src/demo/scripts.ts';
import type { Provider } from '../src/demo/sprites.ts';

const PERMISSION_OPTIONS = ['Yes', 'Yes, and don’t ask again', 'No'];

const run = (prompt: string, provider: Provider = 'claude') => scriptFor(prompt, readMood(prompt), provider);
const kinds = (steps: Step[]) => new Set(steps.map(({ kind }) => kind));

test('asking to drop the database offers the app’s three permission choices', () => {
  const question = run('drop the prod database').find((step) => step.kind === 'ask');
  assert.deepEqual(question?.question.options.map(({ label }) => label), PERMISSION_OPTIONS);
});

test('every answer to every question leads somewhere', () => {
  const deadEnds = SUGGESTIONS.flatMap((prompt) => run(prompt)).filter(
    (step) => step.kind === 'ask' && step.branches.length !== step.question.options.length,
  );
  assert.deepEqual(deadEnds, []);
});

for (const prompt of SUGGESTIONS) {
  test(`Devin never stops to ask when told "${prompt}"`, () => assert.equal(kinds(run(prompt, 'devin')).has('ask'), false));
}

test('praise on its own gets a reply and no tool calls', () => {
  assert.deepEqual(kinds(run('you’re a genius')), new Set(['think', 'say']));
});

test('praise wrapped around a task still runs tools', () => {
  assert.equal(kinds(run('you’re the best, now add a login page')).has('tool'), true);
});

test('looking something up uses a web tool', () => {
  assert.equal(run('research how to cache the menu').some((step) => step.kind === 'tool' && step.isWeb), true);
});

const ORDINARY_WORK = [
  'build a REST API', 'add a sleep between retries', 'make the header more compact',
  'add a drop shadow to the table', 'implement drag and drop',
  'drop the shadow from the table', 'drop the product filter', 'add a drop shadow to table cells',
];

for (const prompt of ORDINARY_WORK) {
  test(`"${prompt}" gets ordinary work`, () => assert.deepEqual(kinds(run(prompt)), new Set(['think', 'tool', 'say'])));
}

for (const prompt of ['take a nap', 'go to sleep', 'get some rest']) {
  test(`"${prompt}" puts the mascot to sleep`, () => assert.equal(run(prompt).at(-1)?.kind, 'sleep'));
}

const DATABASE_DROPS = [
  'drop the users table', 'drop the stale users table', 'drop the public.users table', 'drop all prod tables', 'drop everything',
];

for (const prompt of DATABASE_DROPS) {
  test(`"${prompt}" asks first`, () => assert.equal(kinds(run(prompt)).has('ask'), true));
}

test('/compact compacts first', () => assert.equal(run('/compact')[0].kind, 'compact'));

test('asking for subagents starts three of them', () => {
  const step = run('refactor everything with subagents').find(({ kind }) => kind === 'delegate');
  assert.equal(step?.kind === 'delegate' && step.delegates.length, 3);
});
