import type { Demo } from './demo.svelte';
import { FIRST_PROMPT } from './scripts';
import { isBusy } from './session';
import { wait } from './wait';

const GREETS_AFTER_SECONDS = 1;
const WAVES_FOR_SECONDS = 2.6;
const GLOWS_FOR_SECONDS = 5;
const SECONDS_PER_LETTER = 0.042;
const SUBMITS_AFTER_SECONDS = 0.45;
const OPENS_AFTER_SECONDS = 1.3;
const CLOSES_AFTER_SECONDS = 4.2;
const POLL_SECONDS = 0.2;

/**
 * Plays the app's launch greeting and one full run. Once `signal` aborts it does nothing more by itself,
 * but a run already under way carries on, so the visitor who stepped in gets to answer its question.
 */
export async function playIntro(demo: Demo, signal: AbortSignal): Promise<void> {
  const session = () => demo.find('claude');
  let typed = '';

  if (signal.aborted) return;
  try {
    demo.launch.glows = true;
    demo.launch.greets = 'preparing';
    setTimeout(() => { demo.launch.glows = false; }, GLOWS_FOR_SECONDS * 1000);
    await wait(GREETS_AFTER_SECONDS, signal);
    demo.launch.greets = 'waving';
    await wait(WAVES_FOR_SECONDS, signal);
    demo.launch.greets = false;

    for (let length = 1; length <= FIRST_PROMPT.length; length++) {
      typed = FIRST_PROMPT.slice(0, length);
      demo.drafts.claude = typed;
      await wait(SECONDS_PER_LETTER, signal);
    }
    await wait(SUBMITS_AFTER_SECONDS, signal);
    demo.isPlayingIntro = true;
    demo.submit('claude', FIRST_PROMPT);

    await wait(OPENS_AFTER_SECONDS, signal);
    demo.openPanel();
    while (session() && isBusy(session()!)) await wait(POLL_SECONDS, signal);
    await wait(CLOSES_AFTER_SECONDS, signal);
    demo.closePanel();
  } catch (error) {
    if (!signal.aborted) throw error;
    demo.launch.greets = false;
    // Whatever the visitor has typed over it is theirs to keep.
    if (demo.drafts.claude === typed) demo.drafts.claude = '';
  } finally {
    demo.isPlayingIntro = false;
  }
}
