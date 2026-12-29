<script lang="ts">
  import type { Series } from './costs';
  import { dollars } from './format';

  interface Props {
    series: Series[];
    height: number;
    /** The day being pointed at or picked with the arrow keys, counted from the oldest. */
    selectedDay: number | null;
  }

  let { series, height, selectedDay = $bindable() }: Props = $props();

  const SEGMENT_GAP = 1;

  const days = $derived(series[0].days.length);
  const totals = $derived(Array.from({ length: days }, (_, day) => series.reduce((total, { days }) => total + days[day], 0)));
  const highest = $derived(Math.max(...totals));
  const today = $derived(days - 1);
  const shownDay = $derived(selectedDay ?? today);
  const shownSeries = $derived(series.filter(({ days }) => days[shownDay] > 0));

  // What the chart shows for a day, for anyone who can't see it.
  const summary = $derived.by(() => {
    const daysAgo = today - shownDay;
    const when = daysAgo === 0 ? 'Today' : daysAgo === 1 ? 'Yesterday' : `${daysAgo} days ago`;
    return [`${when}, ${dollars(totals[shownDay])}`, ...shownSeries.map(({ name, days }) => `${name} ${dollars(days[shownDay])}`)].join(', ');
  });

  function select(day: number) {
    selectedDay = Math.min(Math.max(day, 0), today);
  }

  function selectAt(event: PointerEvent) {
    const { left, width } = (event.currentTarget as HTMLElement).getBoundingClientRect();
    select(Math.floor(((event.clientX - left) / width) * days));
  }

  function onkeydown(event: KeyboardEvent) {
    const days: Record<string, number> = {
      ArrowLeft: shownDay - 1, ArrowDown: shownDay - 1, ArrowRight: shownDay + 1, ArrowUp: shownDay + 1, Home: 0, End: today,
    };
    if (!(event.key in days)) return;
    event.preventDefault();
    select(days[event.key]);
  }

  function clear() {
    selectedDay = null;
  }
</script>

<div
  class="chart"
  style:height="{height}px"
  style:grid-template-columns="repeat({days}, 1fr)"
  role="slider"
  tabindex="0"
  aria-label="Spend per day for the last {days} days"
  aria-valuemin={1}
  aria-valuemax={days}
  aria-valuenow={shownDay + 1}
  aria-valuetext={summary}
  {onkeydown}
  onpointermove={selectAt}
  onpointerdown={selectAt}
  onpointerleave={clear}
  onblur={clear}
>
  {#each totals as _, day (day)}
    <span class={['day', { faded: selectedDay !== null && selectedDay !== day }]}>
      {#each series as { name, color, days } (name)}
        {#if days[day] > 0}
          <span style:height="{(days[day] / highest) * height - SEGMENT_GAP}px" style:background={color}></span>
        {/if}
      {/each}
    </span>
  {/each}
  {#if selectedDay !== null && shownSeries.length}
    <ul class={['bubble', { right: shownDay < days / 2 }]}>
      {#each shownSeries as { name, color, days } (name)}
        <li><span style:background={color}></span>{name} {dollars(days[shownDay])}</li>
      {/each}
    </ul>
  {/if}
</div>

<style>
  .chart {
    position: relative;
    display: grid;
    gap: 3px;
    touch-action: pan-y;
    --focus-gap: 4px;
  }

  .day {
    display: flex;
    flex-direction: column-reverse;
    gap: 1px;
    transition: opacity 0.15s ease-out;
  }

  .day span {
    min-height: 1px;
    border-radius: 2px;
  }

  .faded {
    opacity: 0.55;
  }

  .bubble {
    position: absolute;
    top: 2px;
    left: 2px;
    display: grid;
    gap: 3px;
    margin: 0;
    padding: 5px 8px;
    border-radius: 6px;
    background: rgb(33 33 33);
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 0.12);
    color: var(--app-text);
    font: 400 10px/12px var(--font-system);
    list-style: none;
    pointer-events: none;
  }

  .bubble.right {
    right: 2px;
    left: auto;
  }

  li {
    display: flex;
    align-items: center;
    gap: 4px;
  }

  li span {
    width: 6px;
    height: 6px;
    border-radius: 50%;
  }
</style>
