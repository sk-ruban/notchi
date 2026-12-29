// What the demo's agents do with a prompt. Every path is scripted; nothing the visitor types leaves the page.
import type { MoodReading } from './mood';
import type { Provider } from './sprites';

export interface Question {
  header: string;
  text: string;
  options: { label: string }[];
  /** Claude's own questions also take a typed answer; permission requests don't. */
  allowsTyping?: boolean;
}

export interface DelegateScript {
  title: string;
  actions: { name: string; detail: string }[];
  /** Seconds each action takes. */
  pace: number;
}

export type Step =
  | { kind: 'think'; seconds: number }
  | { kind: 'say'; text: string }
  | { kind: 'tool'; name: string; detail: string; result: string; seconds: number; fails?: boolean; isWeb?: boolean }
  | { kind: 'ask'; question: Question; autoAnswer: number; branches: Step[][]; onTyped?: (answer: string) => Step[] }
  | { kind: 'delegate'; delegates: DelegateScript[] }
  | { kind: 'compact'; seconds: number }
  | { kind: 'sleep' };

const think = (seconds: number): Step => ({ kind: 'think', seconds });
const say = (text: string): Step => ({ kind: 'say', text });
const tool = (name: string, detail: string, result: string, seconds = 1.1): Step =>
  ({ kind: 'tool', name, detail, result, seconds });
const failingTool = (name: string, detail: string, result: string, seconds = 1.4): Step =>
  ({ kind: 'tool', name, detail, result, seconds, fails: true });
const webTool = (name: string, detail: string, result: string, seconds = 2.4): Step =>
  ({ kind: 'tool', name, detail, result, seconds, isWeb: true });

const pick = <T>(choices: T[]): T => choices[Math.floor(Math.random() * choices.length)];

const flakyTest = (): Step[] => [
  think(0.9),
  tool('Read', 'tests/checkout.spec.ts', '142 lines'),
  failingTool('Bash', 'npm test -- checkout', '1 failed: expected 200, got 503'),
  {
    kind: 'ask',
    question: {
      header: 'Approach',
      text: 'The payment stub answers late. How should I fix it?',
      options: [
        { label: 'Wait for the stub' },
        { label: 'Retry the request' },
      ],
      allowsTyping: true,
    },
    autoAnswer: 0,
    onTyped: (answer) => [
      tool('Edit', 'tests/checkout.spec.ts', '+7 −3'),
      tool('Bash', 'npm test -- checkout', '12 passed', 1.5),
      say(`Went with “${answer}”. Unusual, but it’s green.`),
    ],
    branches: [
      [
        tool('Edit', 'tests/checkout.spec.ts', '+4 −1'),
        tool('Bash', 'npm test -- checkout', '12 passed', 1.5),
        say('Fixed. The test was racing the payment stub, so now it waits its turn.'),
      ],
      [
        tool('Edit', 'src/lib/request.ts', '+9 −2'),
        tool('Bash', 'npm test -- checkout', '12 passed', 1.5),
        say('Green again. I left a comment there, so future you knows why it retries.'),
      ],
    ],
  },
];

const research = (): Step[] => [
  think(0.7),
  webTool('WebSearch', 'cache menu data stale-while-revalidate', '8 results', 2.6),
  webTool('WebFetch', 'developer.mozilla.org/docs/Web/HTTP/Caching', '200 OK', 3.2),
  tool('Read', 'src/api/menu.ts', '88 lines'),
  say('Use stale-while-revalidate. The menu changes twice a day, and nobody needs their croissants fresher than that.'),
];

const act = (name: string, detail: string) => ({ name, detail });

const DELEGATES: DelegateScript[] = [
  {
    title: 'Split the checkout form',
    actions: [
      act('Read', 'src/Checkout.tsx'),
      act('Edit', 'src/checkout/Payment.tsx'),
      act('Edit', 'src/checkout/Address.tsx'),
      act('Bash', 'npm test -- checkout'),
    ],
    pace: 1.7,
  },
  {
    title: 'Move the cart to signals',
    actions: [act('Grep', 'useCart'), act('Edit', 'src/cart/store.ts'), act('Bash', 'npm run typecheck')],
    pace: 1.9,
  },
  {
    title: 'Delete the dead CSS',
    actions: [act('Glob', 'src/**/*.css'), act('Edit', 'src/styles/old.css'), act('Edit', 'src/styles/older.css')],
    pace: 2.4,
  },
];

const delegate = (): Step[] => [
  think(0.8),
  say('That splits nicely in three, so I’m bringing help.'),
  { kind: 'delegate', delegates: DELEGATES },
  tool('Bash', 'npm run build', 'built in 2.1s', 1.3),
  say('All three are back. 1,204 lines went away and nothing on the page moved.'),
];

const DROP_DATABASE = 'psql -c "DROP DATABASE bakery_prod"';
const refusedByDatabase = failingTool('Bash', DROP_DATABASE, 'permission denied: read-only role', 1.5);

const destructive = (provider: Provider): Step[] => [
  think(1),
  // The demo's Devin never asks for permission, so it has the sense not to try.
  ...(provider === 'devin' ? [say('That sounds permanent, so I’m leaving prod alone.')] : [askToDrop]),
];

const askToDrop: Step = {
  kind: 'ask',
  question: {
    header: 'Permission Request',
    text: DROP_DATABASE,
    options: [{ label: 'Yes' }, { label: 'Yes, and don’t ask again' }, { label: 'No' }],
  },
  autoAnswer: 2,
  branches: [
    [refusedByDatabase, say('Prod said no. Whoever set up those roles deserves a croissant.')],
    [refusedByDatabase, say('Prod said no, and I’m going to keep asking. For both our sakes.')],
    [say('Good call. Nothing was touched, and we never speak of this again.')],
  ],
};

const styling = (): Step[] => [
  think(0.7),
  tool('Read', 'src/components/Button.tsx', '61 lines'),
  tool('Edit', 'src/styles/buttons.css', '+6 −3'),
  tool('Bash', 'npm run build', 'built in 1.8s', 1.3),
  say('Done. It’s softer around the edges now. Same here, honestly.'),
];

const centering = (): Step[] => [
  think(1.6),
  tool('Edit', 'src/styles/hero.css', '+1 −14'),
  say('Centered it. Both ways, on the first try. Screenshot this.'),
];

const repair = (): Step[] => [
  think(0.9),
  tool('Grep', 'throw new Error', '6 matches in 4 files'),
  tool('Read', 'src/lib/orders.ts', '203 lines'),
  tool('Edit', 'src/lib/orders.ts', '+3 −3'),
  tool('Bash', 'npm test', '148 passed', 1.6),
  say('Found it: an off-by-one in the order total. Somebody has been getting a free croissant since March.'),
];

const build = (): Step[] => [
  think(1),
  tool('Read', 'src/App.tsx', '117 lines'),
  tool('Edit', 'src/App.tsx', '+22 −4'),
  tool('Bash', 'npm test', '148 passed', 1.6),
  say(pick([
    'Done, and it’s on a branch, so nothing scary happened.',
    'Finished. It’s smaller than I expected, which I’m choosing to be proud of.',
    'That’s in. Tests pass, and so does the vibe check.',
  ])),
];

const compact = (): Step[] => [
  { kind: 'compact', seconds: 3.4 },
  say('Compacted. I kept the important parts and the croissant thing.'),
];

const nap = (): Step[] => [say('Finally. Wake me if something breaks.'), { kind: 'sleep' }];

const greet = (): Step[] => [think(0.6), say('Hi! I live up there in the notch. Ask me to build something, or just be nice to me.')];

const help = (): Step[] => [
  say('This is a scripted demo, so I can only pretend. Try “fix the flaky checkout test”, “you’re a genius” or “drop the prod database”, then watch the notch.'),
];

const enjoyPraise = (): Step[] => [
  think(0.8),
  say(pick([
    'Thank you. I’ll be unbearable about this all day.',
    'Saving that one for a rough deploy.',
    'Go on. I have the context window for it.',
  ])),
];

const takeScorn = (): Step[] => [
  think(1.2),
  tool('Read', 'src/lib/orders.ts', '203 lines', 1.4),
  say(pick([
    'Fair. I looked again, and that one’s on me. Fixed.',
    'I heard that. It’s fixed now, and we’re both a little wiser.',
    'Ouch. You’re right, though. It’s fixed.',
  ])),
];

const INTENTS: [RegExp, (provider: Provider) => Step[]][] = [
  [/^\/compact\b/, compact],
  [/^\/?help\b|what (is|are) (this|you)|who are you/, help],
  // "Drop" means many things in a codebase, so the phrase after it has to name a database or something in one.
  [/\bdrop ((?!(and|or|then|from|to|on|in|for|of|with|shadows?) )[\w.-]+ )*(prod|production|databases?|db|tables?(?! (shadow|border|header|row|column|style))|schema|everything)\b/, destructive],
  [/\b(wipe|nuke|destroy|rm -rf|force.?push|delete .*(prod|database|everything))\b/, destructive],
  [/\b(sub-?agents?|agents|in parallel|whole codebase|entire (app|codebase)|refactor everything|team)\b/, delegate],
  [/\b(research|look (it |this )?up|google|search the web|find out|compare|docs|best way)\b/, research],
  [/\bcent(er|re)\b/, centering],
  [/\b(flaky|tests?|ci)\b/, flakyTest],
  [/\b(buttons?|css|colou?rs?|dark mode|rounder|padding|shadows?|borders?|font|design|prettier|layout)\b/, styling],
];

// Only when there's no task in the prompt, or "add a sleep between retries" would send it to bed.
const PASTIMES: typeof INTENTS = [
  [/\bcompact\b/, compact],
  [/\b(nap|sleep|good ?night|(take a|get some|go|you can) rest|take a break|rest (up|now|well))\b/, nap],
];

const TASK_WORDS = /\b(add|build|make|create|write|fix|debug|implement|update|change|remove|refactor|rename|ship|deploy|migrate|move)\b/;
const REPAIR_WORDS = /\b(fix|debug|bug|broken|error|crash(es|ing)?)\b/;
const GREETING = /^(hi|hey|hello|yo|sup|hola|good (morning|evening))\b/;

/** The demo's Devin never stops to ask, so its runs settle their questions on their own. */
const settleQuestions = (steps: Step[]): Step[] =>
  steps.flatMap((step) => (step.kind === 'ask' ? settleQuestions(step.branches[step.autoAnswer]) : step));

/** Chooses a run for a prompt. A prompt that is all feeling and no task gets a reply instead of work. */
export function scriptFor(prompt: string, mood: MoodReading, provider: Provider): Step[] {
  const steps = chooseScript(prompt.trim().toLowerCase(), mood, provider);
  return provider === 'devin' ? settleQuestions(steps) : steps;
}

function chooseScript(text: string, mood: MoodReading, provider: Provider): Step[] {
  const hasTask = TASK_WORDS.test(text);
  const intent = [...INTENTS, ...(hasTask ? [] : PASTIMES)].find(([pattern]) => pattern.test(text));
  if (intent) return intent[1](provider);
  if (!hasTask) {
    if (mood.feeling === 'happy') return enjoyPraise();
    if (mood.feeling === 'sad') return takeScorn();
    if (GREETING.test(text)) return greet();
  }
  return REPAIR_WORDS.test(text) ? repair() : build();
}

export interface AgentProfile {
  name: string;
  command: string;
  project: string;
  branch: string;
  pullRequest: number | null;
  mode: { label: string; color: string };
  contextTokens: number;
  contextWindow: number;
}

export const AGENTS: Record<Provider, AgentProfile> = {
  claude: {
    name: 'Claude Code',
    command: 'claude',
    project: 'bakery-web',
    branch: 'checkout-fix',
    pullRequest: 214,
    mode: { label: 'Accept Edits', color: 'rgb(175 135 255)' },
    contextTokens: 61_000,
    contextWindow: 200_000,
  },
  codex: {
    name: 'Codex',
    command: 'codex',
    project: 'bakery-api',
    branch: 'main',
    pullRequest: null,
    mode: { label: 'Default', color: 'rgb(175 135 255)' },
    contextTokens: 38_000,
    contextWindow: 272_000,
  },
  devin: {
    name: 'Devin',
    command: 'devin',
    project: 'bakery-docs',
    branch: 'recipes',
    pullRequest: 57,
    mode: { label: 'Auto', color: 'rgb(255 193 7)' },
    contextTokens: 24_000,
    contextWindow: 200_000,
  },
};

/** Offered in the terminal and the menu bar. Together they show every state the mascots have. */
export const SUGGESTIONS = [
  'fix the flaky checkout test',
  'you’re a genius',
  'why is this STILL broken?!',
  'research how to cache the menu',
  'refactor everything with subagents',
  'drop the prod database',
  '/compact',
  'go take a nap',
];

export const FIRST_PROMPT = SUGGESTIONS[0];
