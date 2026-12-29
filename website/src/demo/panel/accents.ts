import type { Provider } from '../sprites';

const ACCENTS: Record<Provider, { base: string; deep: string }> = {
  claude: { base: 'rgb(217 120 87)', deep: 'rgb(199 92 48)' },
  codex: { base: 'rgb(102 111 241)', deep: 'rgb(64 71 184)' },
  devin: { base: 'rgb(245 204 66)', deep: 'rgb(204 158 26)' },
};

/** Sets the app's color for an agent on everything inside an element. */
export const accentStyle = (provider: Provider) =>
  `--accent:${ACCENTS[provider].base};--accent-deep:${ACCENTS[provider].deep}`;
