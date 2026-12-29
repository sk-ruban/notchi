// Sample spend for the usage page's chart. Dollars per day for the last 30 days, oldest first, one row per model.
import type { Provider } from '../sprites';

interface ModelSpend {
  model: string;
  color: string;
  days: number[];
}

export interface Series {
  name: string;
  color: string;
  days: number[];
}

export type UsageTab = Provider | 'all';

const TOKENS_PER_DOLLAR = 1_180_000;

const MODELS: Record<Provider, ModelSpend[]> = {
  claude: [
    { model: 'Opus 5.6', color: 'rgb(199 92 48)', days: [12, 18, 1, 0, 22, 31, 27, 14, 19, 0, 3, 35, 42, 28, 16, 24, 2, 0, 38, 29, 33, 41, 22, 5, 0, 26, 37, 30, 18, 21] },
    { model: 'Sonnet 5.6', color: 'rgb(219 133 94)', days: [3, 5, 0, 0, 4, 1, 9, 2, 0, 0, 0, 12, 8, 3, 0, 6, 0, 0, 4, 11, 0, 9, 5, 0, 0, 7, 3, 12, 2, 6] },
    { model: 'Haiku 5.5', color: 'rgb(242 179 133)', days: [0, 1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 3, 0, 0, 1, 0, 0, 0, 0, 2, 0, 4, 0, 0, 0, 0, 1, 3, 0, 1] },
  ],
  codex: [
    { model: '6.1-terra', color: 'rgb(64 71 184)', days: [4, 0, 0, 6, 9, 3, 0, 0, 11, 7, 0, 0, 5, 14, 9, 2, 0, 0, 0, 8, 12, 6, 0, 3, 0, 10, 4, 7, 13, 5] },
    { model: '6-luna', color: 'rgb(102 111 241)', days: [1, 0, 0, 2, 0, 1, 0, 0, 3, 0, 0, 0, 2, 1, 4, 0, 0, 0, 0, 2, 0, 3, 0, 0, 0, 1, 0, 2, 4, 1] },
  ],
  devin: [
    { model: 'SWE-2.1', color: 'rgb(245 204 66)', days: [0, 0, 2, 0, 3, 5, 0, 1, 0, 0, 0, 4, 2, 0, 6, 0, 0, 0, 3, 0, 5, 2, 0, 0, 0, 4, 0, 3, 6, 2] },
  ],
};

const PROVIDER_COLORS: Record<Provider, string> = {
  claude: 'rgb(199 92 48)',
  codex: 'rgb(102 111 241)',
  devin: 'rgb(245 204 66)',
};
const PROVIDER_NAMES: Record<Provider, string> = { claude: 'Claude', codex: 'Codex', devin: 'Devin' };
export const PROVIDERS = Object.keys(MODELS) as Provider[];

const DAYS = 30;
// Whole dollars are easier to edit above, but real bills are never round.
const withCents = (days: number[]) => days.map((dollars, day) => (dollars ? dollars + ((day * 37 + dollars * 13) % 100) / 100 : 0));
for (const models of Object.values(MODELS)) models.forEach((spend) => { spend.days = withCents(spend.days); });

const sum = (values: number[]) => values.reduce((total, value) => total + value, 0);
const dayTotal = (series: { days: number[] }[], day: number) => sum(series.map(({ days }) => days[day]));
const allDays = (models: ModelSpend[]) => Array.from({ length: DAYS }, (_, day) => dayTotal(models, day));

export function seriesFor(tab: UsageTab): Series[] {
  if (tab !== 'all') return MODELS[tab].map(({ model, color, days }) => ({ name: model, color, days }));
  return PROVIDERS.map((provider) => ({ name: PROVIDER_NAMES[provider], color: PROVIDER_COLORS[provider], days: allDays(MODELS[provider]) }));
}

export function totalsFor(tab: UsageTab, day: number | null) {
  const models = tab === 'all' ? PROVIDERS.flatMap((provider) => MODELS[provider]) : MODELS[tab];
  const shownDay = day ?? DAYS - 1;
  const dayDollars = dayTotal(models, shownDay);
  const windowDollars = sum(models.flatMap(({ days }) => days));
  const spendOf = ({ days }: ModelSpend) => (day === null ? sum(days) : days[day]);
  const top = models.reduce((a, b) => (spendOf(b) > spendOf(a) ? b : a));
  return {
    dayDollars,
    dayTokens: dayDollars * TOKENS_PER_DOLLAR,
    windowDollars,
    windowTokens: windowDollars * TOKENS_PER_DOLLAR,
    topModel: spendOf(top) > 0 ? top.model : '—',
  };
}

export function breakdown() {
  return PROVIDERS.map((provider) => {
    const { windowDollars, windowTokens, topModel } = totalsFor(provider, null);
    return { name: PROVIDER_NAMES[provider], color: PROVIDER_COLORS[provider], windowDollars, windowTokens, topModel };
  });
}
