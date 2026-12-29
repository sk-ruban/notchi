import type { MoodScores } from './mood';
// The extension lets "npm test" load this file directly.
import { AGENTS, type Question } from './scripts.ts';
import type { Provider, Task } from './sprites';

export interface ToolItem {
  kind: 'tool';
  id: number;
  name: string;
  detail: string;
  result: string;
  status: 'running' | 'success' | 'error';
}

export interface ReplyItem {
  kind: 'reply';
  id: number;
  text: string;
}

export interface Delegate {
  id: number;
  title: string;
  feed: ToolItem[];
  status: ToolItem['status'];
  startedAt: number;
  finishedAt: number | null;
}

export interface DelegatesItem {
  kind: 'delegates';
  id: number;
  delegates: Delegate[];
}

export type FeedItem = ToolItem | ReplyItem | DelegatesItem;
export type TranscriptItem = FeedItem | { kind: 'prompt'; id: number; text: string };

export type Answer = { option: number } | { typed: string };

export interface Session {
  provider: Provider;
  task: Task;
  mood: MoodScores;
  prompt: string | null;
  promptedAt: number;
  lastActiveAt: number;
  verb: string;
  contextTokens: number;
  question: Question | null;
  /** What the notch shows: only the current prompt's activity. */
  feed: FeedItem[];
  /** What the terminal shows: everything since it opened. */
  transcript: TranscriptItem[];
}

const FIRST_VERB: Record<Provider, string> = { claude: 'Clauding', codex: 'Codexing', devin: 'Devining' };

export function createSession(provider: Provider, now: number): Session {
  return {
    provider,
    task: 'idle',
    mood: { happy: 0, sad: 0 },
    prompt: null,
    promptedAt: now,
    lastActiveAt: now,
    verb: FIRST_VERB[provider],
    contextTokens: AGENTS[provider].contextTokens,
    question: null,
    feed: [],
    transcript: [],
  };
}

export const isBusy = (session: Session): boolean => session.task !== 'idle' && session.task !== 'sleeping';

export const allDelegates = (session: Session): Delegate[] =>
  session.feed.flatMap((item) => (item.kind === 'delegates' ? item.delegates : []));

export const runningDelegates = (session: Session): Delegate[] =>
  allDelegates(session).filter(({ finishedAt }) => finishedAt === null);

/** How a subagent is doing, in words. */
export const DELEGATE_STATUS: Record<Delegate['status'], string> = { running: 'Running', success: 'Completed', error: 'Interrupted' };

/** Counts subagents one by one, because they join an entry that is already there. */
export const countEntries = (items: TranscriptItem[]): number =>
  items.reduce((count, item) => count + (item.kind === 'delegates' ? item.delegates.length : 1), 0);

/** The one-line summary under a session's name in the list. */
export function activityPreview(session: Session): string | null {
  const last = session.feed.at(-1);
  if (!last) return null;
  if (last.kind === 'tool') return last.detail;
  if (last.kind === 'reply') return last.text;
  return `${last.delegates.length} subagents`;
}

/** "3s", "1m 12s": how the app writes how long something has been running. Nothing before the first second. */
export function elapsedLabel(startedAt: number, now: number): string | null {
  const seconds = Math.floor((now - startedAt) / 1000);
  if (seconds < 1) return null;
  const minutes = Math.floor(seconds / 60);
  return minutes > 0 ? `${minutes}m ${seconds % 60}s` : `${seconds}s`;
}

const compactNumber = new Intl.NumberFormat('en-US', { notation: 'compact' });

/** "61K", "1.1B", rounded the way the app shows token counts. */
export const tokensLabel = (tokens: number): string => compactNumber.format(tokens);
