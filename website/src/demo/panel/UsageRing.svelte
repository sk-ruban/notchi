<script lang="ts">
  import { usageColor } from './usage';

  let { percent }: { percent: number } = $props();

  const CRITICAL = 90;
  // Too full to read by its arc alone, so it grows and shows the number.
  const isCritical = $derived(percent >= CRITICAL);
  const size = $derived(isCritical ? 20 : 15);
  const line = $derived(isCritical ? 2 : 3);
</script>

<svg class="ring" viewBox="0 0 {size + line} {size + line}" width={size + line} height={size + line} style:color={usageColor(percent)} aria-hidden="true">
  <g fill="none" stroke="currentColor" stroke-width={line} transform="rotate(-90 {(size + line) / 2} {(size + line) / 2})">
    <circle cx={(size + line) / 2} cy={(size + line) / 2} r={size / 2} opacity="0.28" />
    <circle cx={(size + line) / 2} cy={(size + line) / 2} r={size / 2} pathLength="100" stroke-dasharray="{percent} 100" stroke-linecap="round" />
  </g>
  {#if isCritical}
    <text x="50%" y="50%" dy="0.36em" text-anchor="middle" fill="currentColor">{percent >= 100 ? '!' : percent}</text>
  {/if}
</svg>

<style>
  .ring {
    display: block;
    overflow: visible;
    transition: color 0.3s ease-in-out;
  }

  circle {
    transition: stroke-dasharray 0.3s ease-in-out;
  }

  text {
    font: 700 10px ui-rounded, 'SF Pro Rounded', var(--font-system);
  }
</style>
