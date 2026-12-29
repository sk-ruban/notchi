import { getContext, setContext } from 'svelte';
import { applyTerrain, type Point, type Terrain } from '../lib/terrain';
import { readMood, recordMood } from './mood';
import { scriptFor, type DelegateScript, type Step } from './scripts';
import { createSession, isBusy, type Answer, type Delegate, type DelegatesItem, type FeedItem, type Session, type ToolItem } from './session';
import { playSound, type Sound } from './sound';
import type { Provider, Task } from './sprites';
import { nextVerb } from './verbs';
import { wait } from './wait';

const SLEEP_AFTER_SECONDS = 45;
const TOKENS_PER_TOOL = 2_600;
const COMPACTED_TOKENS = 18_000;
const REPLY_SECONDS = 0.5;
const DELEGATES_START_APART_SECONDS = 0.5;

/** How long the self-playing intro leaves a question up before answering it. */
const INTRO_ANSWER_SECONDS = 3.8;

const LIMIT_PER_PROMPT = 9;
const LIMIT_WARNING_AT = 80;
const LIMIT_RESETS_AT = 97;
const HEADS_UP_SECONDS = 6;

export type PanelPage = 'settings' | 'usage' | 'sessions' | 'activity';

export interface AppWindow {
  provider: Provider;
  isMinimized: boolean;
  isZoomed: boolean;
  /** How far it has been dragged from where it opened. */
  offset: Point;
  order: number;
}

export interface UsageLimits {
  session: number;
  weekly: number;
}

const createWindow = (provider: Provider): AppWindow =>
  ({ provider, isMinimized: false, isZoomed: false, offset: { x: 0, y: 0 }, order: 1 });

function createDemo() {
  const sessions = $state<Session[]>([]);
  // The Claude terminal is already open when the desktop appears, before anything has been typed in it.
  const windows = $state<AppWindow[]>([createWindow('claude')]);
  /** What is typed in each terminal but not sent yet. */
  const drafts = $state<Record<Provider, string>>({ claude: '', codex: '', devin: '' });
  const limits = $state<Record<Provider, UsageLimits>>({
    claude: { session: 44, weekly: 31 },
    codex: { session: 18, weekly: 12 },
    devin: { session: 26, weekly: 40 },
  });
  const settings = $state({ terrain: 'grass' as Terrain, showsIsland: true, showsBranch: true, isMuted: true });
  const panel = $state({
    isOpen: false,
    isPinned: false,
    isActivityHidden: false,
    showsSettings: false,
    showsUsage: false,
    showsActivity: false,
    openDelegateId: null as number | null,
  });
  const launch = $state({ glows: false, greets: false as false | 'preparing' | 'waving' });

  let now = $state(Date.now());
  let selected = $state<Provider | null>(null);
  let hovered = $state<Provider | null>(null);
  let headsUp = $state<{ provider: Provider; percentLeft: number } | null>(null);
  let isPlayingIntro = $state(false);

  const latest = $derived(
    sessions.length ? sessions.reduce((a, b) => (b.lastActiveAt > a.lastActiveAt ? b : a)) : null,
  );
  const current = $derived(sessions.find(({ provider }) => provider === selected) ?? latest);
  const page = $derived<PanelPage>(
    panel.showsSettings ? 'settings'
    : panel.showsUsage ? 'usage'
    : sessions.length > 1 && !panel.showsActivity ? 'sessions'
    : 'activity',
  );
  const canGoBack = $derived(
    page === 'settings' || page === 'usage' || panel.openDelegateId !== null || (sessions.length > 1 && panel.showsActivity),
  );

  const runs = new Map<Provider, AbortController>();
  const pendingAnswers = new Map<Provider, (answer: Answer) => void>();
  const sleepTimers = new Map<Provider, ReturnType<typeof setTimeout>>();
  const warned = new Set<Provider>();
  let lastId = 0;
  let headsUpTimer: ReturnType<typeof setTimeout> | undefined;

  const nextId = () => ++lastId;
  const find = (provider: Provider) => sessions.find((session) => session.provider === provider);
  const play = (sound: Sound) => { if (!settings.isMuted) playSound(sound); };

  function touch(session: Session, task: Task) {
    session.task = task;
    session.lastActiveAt = Date.now();
    now = session.lastActiveAt;
    clearTimeout(sleepTimers.get(session.provider));
    if (task === 'idle') {
      sleepTimers.set(session.provider, setTimeout(() => { session.task = 'sleeping'; }, SLEEP_AFTER_SECONDS * 1000));
    }
  }

  /** Adds to both places an event shows up, and returns the live copy so later updates reach both. */
  function record<T extends FeedItem>(session: Session, item: T): T {
    const live = $state(item);
    session.feed.push(live);
    session.transcript.push(live);
    return live;
  }

  function say(session: Session, text: string) {
    record(session, { kind: 'reply', id: nextId(), text });
    session.verb = nextVerb(session.verb);
  }

  /** Waits for a tool call to finish, and marks it interrupted if the run is stopped first. */
  async function waitForTool(item: ToolItem, seconds: number, signal: AbortSignal) {
    try {
      await wait(seconds, signal);
    } catch (interruption) {
      item.status = 'error';
      item.result = 'Interrupted';
      throw interruption;
    }
  }

  async function useTool(session: Session, step: Extract<Step, { kind: 'tool' }>, signal: AbortSignal) {
    // Codex has no reading sprite, so it keeps working while it browses, as in the app.
    touch(session, step.isWeb && session.provider !== 'codex' ? 'reading' : 'working');
    const item = record<ToolItem>(session, { kind: 'tool', id: nextId(), name: step.name, detail: step.detail, result: step.result, status: 'running' });
    await waitForTool(item, step.seconds, signal);
    item.status = step.fails ? 'error' : 'success';
    session.contextTokens += TOKENS_PER_TOOL;
  }

  async function ask(session: Session, step: Extract<Step, { kind: 'ask' }>, signal: AbortSignal): Promise<Step[]> {
    session.question = step.question;
    touch(session, 'waiting');
    play('question');

    const answered = new Promise<Answer>((resolve) => pendingAnswers.set(session.provider, resolve));
    const interrupted = new Promise<never>((_, reject) =>
      signal.addEventListener('abort', () => reject(signal.reason), { once: true }));
    if (isPlayingIntro) {
      setTimeout(() => { if (isPlayingIntro) answer(session.provider, { option: step.autoAnswer }); }, INTRO_ANSWER_SECONDS * 1000);
    }

    try {
      const choice = await Promise.race([answered, interrupted]);
      return 'typed' in choice ? step.onTyped?.(choice.typed) ?? step.branches[0] : step.branches[choice.option];
    } finally {
      session.question = null;
      pendingAnswers.delete(session.provider);
      if (!signal.aborted) touch(session, 'working');
    }
  }

  async function runDelegate(delegates: Delegate[], { title, actions, pace }: DelegateScript, signal: AbortSignal) {
    delegates.push({ id: nextId(), title, feed: [], status: 'running', startedAt: Date.now(), finishedAt: null });
    const delegate = delegates.at(-1)!;
    try {
      for (const { name, detail } of actions) {
        delegate.feed.push({ kind: 'tool', id: nextId(), name, detail, result: '', status: 'running' });
        const item = delegate.feed.at(-1)!;
        await waitForTool(item, pace, signal);
        item.status = 'success';
      }
      delegate.status = 'success';
    } catch (interruption) {
      delegate.status = 'error';
      throw interruption;
    } finally {
      delegate.finishedAt = Date.now();
    }
  }

  async function delegateWork(session: Session, scripts: DelegateScript[], signal: AbortSignal) {
    const { delegates } = record<DelegatesItem>(session, { kind: 'delegates', id: nextId(), delegates: [] });
    await Promise.all(scripts.map(async (script, index) => {
      await wait(index * DELEGATES_START_APART_SECONDS, signal);
      await runDelegate(delegates, script, signal);
    }));
  }

  async function compact(session: Session, seconds: number, signal: AbortSignal) {
    touch(session, 'compacting');
    await wait(seconds, signal);
    session.contextTokens = COMPACTED_TOKENS;
    touch(session, 'working');
  }

  async function perform(session: Session, steps: Step[], signal: AbortSignal): Promise<void> {
    for (const step of steps) {
      if (step.kind === 'think') await wait(step.seconds, signal);
      else if (step.kind === 'tool') await useTool(session, step, signal);
      else if (step.kind === 'ask') await perform(session, await ask(session, step, signal), signal);
      else if (step.kind === 'delegate') await delegateWork(session, step.delegates, signal);
      else if (step.kind === 'compact') await compact(session, step.seconds, signal);
      else if (step.kind === 'sleep') session.task = 'sleeping';
      else {
        say(session, step.text);
        await wait(REPLY_SECONDS, signal);
      }
    }
  }

  function spendLimit(provider: Provider) {
    const limit = limits[provider];
    limit.session += LIMIT_PER_PROMPT;
    limit.weekly = Math.min(limit.weekly + 1, 100);
    if (limit.session >= LIMIT_RESETS_AT) {
      limit.session = LIMIT_PER_PROMPT;
      warned.delete(provider);
    } else if (limit.session >= LIMIT_WARNING_AT && !warned.has(provider)) {
      warned.add(provider);
      headsUp = { provider, percentLeft: 100 - limit.session };
      clearTimeout(headsUpTimer);
      headsUpTimer = setTimeout(() => { headsUp = null; }, HEADS_UP_SECONDS * 1000);
    }
  }

  async function submit(provider: Provider, text: string) {
    const prompt = text.trim();
    if (!prompt) return;
    openWindow(provider);
    const session = find(provider)!;
    runs.get(provider)?.abort();
    const run = new AbortController();
    runs.set(provider, run);

    const mood = readMood(prompt);
    session.mood = recordMood(session.mood, mood);
    drafts[provider] = '';
    session.prompt = prompt;
    session.promptedAt = Date.now();
    session.feed = [];
    session.transcript.push({ kind: 'prompt', id: nextId(), text: prompt });
    panel.openDelegateId = null;
    touch(session, 'working');

    try {
      await perform(session, scriptFor(prompt, mood, provider), run.signal);
      if (session.task !== 'sleeping') touch(session, 'idle');
      play('done');
      spendLimit(provider);
    } catch (error) {
      if (!run.signal.aborted) throw error;
    }
  }

  function interrupt(provider: Provider) {
    const session = find(provider);
    if (!session || !isBusy(session)) return;
    runs.get(provider)?.abort();
    touch(session, 'idle');
  }

  function answer(provider: Provider, choice: Answer) {
    pendingAnswers.get(provider)?.(choice);
  }

  function focusWindow(provider: Provider) {
    const target = windows.find((appWindow) => appWindow.provider === provider);
    if (!target) return;
    target.isMinimized = false;
    target.order = Math.max(0, ...windows.map(({ order }) => order)) + 1;
  }

  function openWindow(provider: Provider) {
    if (!windows.some((appWindow) => appWindow.provider === provider)) {
      windows.push(createWindow(provider));
    }
    if (!find(provider)) {
      sessions.push(createSession(provider, Date.now()));
      touch(find(provider)!, 'idle');
    }
    focusWindow(provider);
  }

  function endSession(provider: Provider) {
    runs.get(provider)?.abort();
    clearTimeout(sleepTimers.get(provider));
    const session = sessions.findIndex((candidate) => candidate.provider === provider);
    if (session >= 0) sessions.splice(session, 1);
    const appWindow = windows.findIndex((candidate) => candidate.provider === provider);
    if (appWindow >= 0) windows.splice(appWindow, 1);
    drafts[provider] = '';
    if (selected === provider) selected = null;
    if (sessions.length < 2) panel.showsActivity = false;
  }

  function wake(provider: Provider) {
    const session = find(provider);
    if (session?.task === 'sleeping') touch(session, 'idle');
  }

  function openPanel() {
    headsUp = null;
    panel.isOpen = true;
  }

  function closePanel() {
    Object.assign(panel, {
      isOpen: false, isPinned: false, showsSettings: false, showsUsage: false, showsActivity: false, openDelegateId: null,
    });
    hovered = null;
  }

  function openUsage(provider: Provider) {
    selected = provider;
    panel.isActivityHidden = false;
    panel.showsUsage = true;
    openPanel();
  }

  /** What clicking a mascot or its row does: show that session here and bring its terminal forward. */
  function openSession(provider: Provider) {
    selected = provider;
    panel.showsUsage = false;
    panel.openDelegateId = null;
    panel.showsActivity = true;
    wake(provider);
    focusWindow(provider);
  }

  function openSettings() {
    panel.showsUsage = false;
    panel.showsSettings = true;
  }

  function goBack() {
    if (panel.showsSettings) panel.showsSettings = false;
    else if (panel.showsUsage) panel.showsUsage = false;
    else if (panel.openDelegateId !== null) panel.openDelegateId = null;
    else {
      panel.showsActivity = false;
      selected = null;
    }
  }

  function toggleMute() {
    settings.isMuted = !settings.isMuted;
    play('unmute');
  }

  function setTerrain(terrain: Terrain, from?: Point) {
    settings.terrain = terrain;
    applyTerrain(terrain, from);
  }

  return {
    sessions, windows, drafts, limits, settings, panel, launch,
    get now() { return now; },
    get latest() { return latest; },
    get current() { return current; },
    get page() { return page; },
    get canGoBack() { return canGoBack; },
    get headsUp() { return headsUp; },
    get hovered() { return hovered; },
    set hovered(provider) { hovered = provider; },
    get isPlayingIntro() { return isPlayingIntro; },
    set isPlayingIntro(playing) { isPlayingIntro = playing; },
    tick: () => { now = Date.now(); },
    find, submit, interrupt, answer, openWindow, focusWindow, endSession, wake,
    openPanel, closePanel, openUsage, openSession, openSettings, goBack, toggleMute, setTerrain,
  };
}

export type Demo = ReturnType<typeof createDemo>;

const DEMO = Symbol('demo');

export const provideDemo = (): Demo => setContext(DEMO, createDemo());
export const useDemo = (): Demo => getContext<Demo>(DEMO);
