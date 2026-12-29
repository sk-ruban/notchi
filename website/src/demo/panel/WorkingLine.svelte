<script lang="ts">
  import type { Task } from '../sprites';

  interface Props {
    task: Task;
    verb: string;
    elapsed: string | null;
    color: string;
  }

  let { task, verb, elapsed, color }: Props = $props();

  const label = $derived(
    task === 'compacting' ? 'Compacting' : task === 'waiting' ? 'Waiting' : elapsed ? `${verb} for ${elapsed}` : verb,
  );
</script>

<p class="line" style:color>
  <span class={['symbol', { still: task === 'waiting' }]} aria-hidden="true"></span>
  <span class={['label', { shimmers: task !== 'waiting' }]} data-text={label}>{label}<span class="dots" aria-hidden="true"></span></span>
</p>

<style>
  .line {
    display: flex;
    align-items: center;
    gap: 3px;
    margin: auto 0 0 -1px;
    padding-top: 6px;
    font: italic 500 12px/18px var(--font-system);
    white-space: nowrap;
  }

  .symbol {
    width: 14px;
    text-align: center;
    font: 700 14px/18px var(--font-system);
  }

  .symbol::before {
    content: '·';
    animation: symbols 0.9s steps(1) infinite;
  }

  .symbol.still::before {
    content: '✳';
    animation: none;
  }

  @keyframes symbols {
    0% { content: '·'; }
    16.6% { content: '✢'; }
    33.3% { content: '✳'; }
    50% { content: '∗'; }
    66.6% { content: '✻'; }
    83.3% { content: '✽'; }
  }

  .dots::before {
    content: '.';
    animation: dots 1.2s steps(1) infinite;
  }

  @keyframes dots {
    0% { content: '.'; }
    33.3% { content: '..'; }
    66.6% { content: '...'; }
  }

  .shimmers {
    background: linear-gradient(100deg, transparent 35%, rgb(255 255 255 / 0.55) 50%, transparent 65%) 150% 0 / 220% 100% no-repeat, currentColor;
    background-clip: text;
    -webkit-text-fill-color: transparent;
    animation: shimmer 3.5s linear infinite;
  }

  @keyframes shimmer {
    0% { background-position: 150% 0, 0 0; }
    71%, 100% { background-position: -80% 0, 0 0; }
  }

  @media (prefers-reduced-motion: reduce) {
    .symbol::before, .dots::before, .shimmers { animation: none; }
  }
</style>
