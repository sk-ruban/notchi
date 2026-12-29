import assert from 'node:assert/strict';
import { test } from 'node:test';
import { wait } from '../src/demo/wait.ts';

const LONGER_THAN_THE_TEST_SECONDS = 60;
const REASON = new Error('stopped');

test('a wait that starts after its signal aborted rejects with the reason', async () => {
  await assert.rejects(wait(LONGER_THAN_THE_TEST_SECONDS, AbortSignal.abort(REASON)), REASON);
});

test('aborting partway through a wait rejects with the reason', async () => {
  const run = new AbortController();
  const waiting = wait(LONGER_THAN_THE_TEST_SECONDS, run.signal);
  run.abort(REASON);
  await assert.rejects(waiting, REASON);
});
