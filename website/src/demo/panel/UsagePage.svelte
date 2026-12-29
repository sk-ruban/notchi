<script lang="ts">
  import { untrack } from 'svelte';
  import { useDemo } from '../demo.svelte';
  import { tokensLabel } from '../session';
  import type { Provider } from '../sprites';
  import CostChart from './CostChart.svelte';
  import { breakdown, PROVIDERS, seriesFor, totalsFor, type UsageTab } from './costs';
  import { dollars } from './format';
  import { usageColor } from './usage';

  const demo = useDemo();

  const CHART_HEIGHT = 105;
  const DAY_MS = 86_400_000;
  const TAB_NAMES: Record<UsageTab, string> = { claude: 'Claude', codex: 'Codex', devin: 'Devin', all: 'All' };
  const TABS: UsageTab[] = [...PROVIDERS, 'all'];

  let tab = $state<UsageTab>(untrack(() => demo.current?.provider ?? 'claude'));
  let selectedDay = $state<number | null>(null);

  const series = $derived(seriesFor(tab));
  const totals = $derived(totalsFor(tab, selectedDay));
  const dayLabel = $derived(
    selectedDay === null
      ? null
      : new Date(demo.now - (series[0].days.length - 1 - selectedDay) * DAY_MS).toLocaleDateString('en-US', { month: 'short', day: 'numeric' }),
  );

  const stats = $derived([
    { title: dayLabel ?? 'Today', value: dollars(totals.dayDollars) },
    { title: dayLabel ? `${dayLabel} toks` : 'Today’s toks', value: tokensLabel(totals.dayTokens) },
    { title: '30d', value: dollars(totals.windowDollars) },
    { title: '30d toks', value: tokensLabel(totals.windowTokens) },
    { title: 'Top model', value: totals.topModel },
  ]);

  /** `passed` marks how much of the window's time is gone, so the bar can be read as ahead or behind. */
  const limitRows = (provider: Provider) => [
    { title: provider === 'devin' ? 'Daily' : 'Session', percent: demo.limits[provider].session, resetsIn: '2h 14m', passed: 55 },
    { title: 'Weekly', percent: demo.limits[provider].weekly, resetsIn: '3d 6h', passed: 53 },
    ...(provider === 'claude' ? [{ title: 'Opus', percent: 22, resetsIn: '3d 6h', passed: 53 }] : []),
  ];
</script>

<section aria-label="Usage">
  <div class="tabs">
    {#each TABS as option (option)}
      <button type="button" aria-pressed={tab === option} onclick={() => { tab = option; selectedDay = null; }}>{TAB_NAMES[option]}</button>
    {/each}
  </div>

  <dl>
    {#each stats as { title, value }, index (index)}
      <div><dt>{title}</dt><dd>{value}</dd></div>
    {/each}
  </dl>

  <CostChart {series} height={CHART_HEIGHT} bind:selectedDay />

  {#if tab === 'all'}
    <ul class="breakdown">
      {#each breakdown() as { name, color, windowDollars, windowTokens, topModel } (name)}
        <li>
          <span class="dot" style:background={color}></span>{name}
          <span class="summary">{dollars(windowDollars)} · {tokensLabel(windowTokens)} toks · {topModel}</span>
        </li>
      {/each}
    </ul>
  {:else}
    <div class={['limits', { 'two-columns': tab === 'claude' }]}>
      {#each limitRows(tab) as { title, percent, resetsIn, passed } (title)}
        <div class="limit" style:--usage={usageColor(percent)}>
          <span class="name">{title}</span><span class="resets">resets in {resetsIn}</span><span class="percent">{percent}%</span>
          <span class="track">
            <span class="fill" style:width="{percent}%"></span>
            <span class="passed" style:left="{passed}%" title="{passed}% of the time has passed"></span>
          </span>
        </div>
      {/each}
    </div>
  {/if}
</section>

<style>
  section {
    display: flex;
    flex: 1;
    flex-direction: column;
    gap: 7px;
    min-height: 0;
    padding-top: 8px;
  }

  .tabs {
    display: flex;
    gap: 4px;
    margin-left: -6px;
  }

  .tabs button {
    padding: 4px 6px;
    border: 0;
    border-radius: 6px;
    background: none;
    color: var(--app-text-dim);
    font: 600 14px/17px var(--font-system);
    cursor: pointer;
  }

  .tabs button[aria-pressed='true'] {
    background: rgb(255 255 255 / 0.08);
    color: var(--app-text);
  }

  dl {
    display: grid;
    grid-template-columns: 20fr 20fr 23fr 19fr 20fr;
    gap: 10px;
    margin: 0;
  }

  dt,
  dd {
    margin: 0;
    white-space: nowrap;
  }

  dt {
    color: var(--app-text-secondary);
    font: 400 10px/12px var(--font-system);
  }

  dd {
    color: var(--app-text);
    font: 600 14px/19px var(--font-system);
    font-variant-numeric: tabular-nums;
  }

  .limits {
    display: grid;
    gap: 10px 14px;
    padding-top: 4px;
  }

  .two-columns {
    grid-template-columns: 1fr 1fr;
  }

  .limit {
    display: grid;
    grid-template-columns: auto 1fr auto;
    align-items: baseline;
    gap: 6px;
  }

  .name {
    color: var(--app-text);
    font: 600 14px/16px var(--font-system);
  }

  .resets {
    color: var(--app-text-secondary);
    font: 400 10px/16px var(--font-system);
    white-space: nowrap;
  }

  .percent {
    color: var(--usage);
    font: 600 11px/16px var(--font-mono);
  }

  .track {
    position: relative;
    grid-column: 1 / -1;
    height: 5px;
    border-radius: 3px;
    background: rgb(255 255 255 / 0.04);
  }

  .fill {
    position: absolute;
    inset: 0 auto 0 0;
    border-radius: inherit;
    background: var(--usage);
  }

  .passed {
    position: absolute;
    top: -2px;
    bottom: -2px;
    width: 2px;
    margin-left: -1px;
    border-radius: 1px;
    background: var(--app-text);
    box-shadow: 0 0 0 1.5px #000;
  }

  .breakdown {
    display: grid;
    gap: 10px;
    margin: 0;
    padding: 5px 0 0;
    list-style: none;
  }

  .breakdown li {
    display: flex;
    align-items: center;
    gap: 6px;
    color: var(--app-text);
    font: 600 13px/16px var(--font-system);
  }

  .dot {
    width: 6px;
    height: 6px;
    border-radius: 50%;
  }

  .summary {
    margin-left: auto;
    color: var(--app-text-secondary);
    font: 400 11px/16px var(--font-system);
  }
</style>
