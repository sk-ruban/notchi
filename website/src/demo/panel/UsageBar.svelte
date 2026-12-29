<script lang="ts">
  import Icon from '../Icon.svelte';
  import { usageColor } from './usage';

  let { percent, resetsIn, onopen }: { percent: number; resetsIn: string; onopen: () => void } = $props();
</script>

<button type="button" onclick={onopen} style:--usage={usageColor(percent)}>
  <span class="label">Resets in {resetsIn}</span>
  <span class="numbers"><Icon name="chart" size={11} weight={2.4} /><span class="percent">{percent}%</span></span>
  <span class="track"><span class="fill" style:width="{percent}%"></span></span>
</button>

<style>
  button {
    display: grid;
    grid-template-columns: 1fr auto;
    gap: 6px;
    width: 100%;
    padding: 5px 0;
    border: 0;
    background: none;
    color: var(--app-text-secondary);
    font: 500 11px/14px var(--font-system);
    text-align: left;
    cursor: pointer;
  }

  .numbers {
    display: flex;
    align-items: center;
    gap: 6px;
  }

  .percent {
    color: var(--usage);
    font: 600 11px/14px var(--font-mono);
  }

  .track {
    grid-column: 1 / -1;
    height: 4px;
    border-radius: 2px;
    background: rgb(255 255 255 / 0.04);
  }

  .fill {
    display: block;
    height: 100%;
    border-radius: inherit;
    background: var(--usage);
    transition: width 0.5s cubic-bezier(0.2, 0.8, 0.2, 1), background 0.3s;
  }
</style>
