<script lang="ts">
  import { untrack } from 'svelte';
  import { useDemo } from '../demo.svelte';
  import { currentMood } from '../mood';
  import { AGENTS } from '../scripts';
  import { runningDelegates } from '../session';
  import type { Provider } from '../sprites';
  import Sprite from '../Sprite.svelte';
  import TerrainFill from '../TerrainFill.svelte';
  import { arrive } from '../transitions';

  const demo = useDemo();

  const SPRITE = 64;
  const MINI = SPRITE / 2;
  const VISIBLE_MINIS = 3;

  /** Across the island from 0 to 1, and how far up from its bottom edge. */
  const SPOTS: Record<Provider, { x: number; rise: number }> = {
    claude: { x: 0.5, rise: 14 },
    codex: { x: 0.16, rise: 27 },
    devin: { x: 0.84, rise: 21 },
  };

  // In sprite widths from the parent, nearest first, starting on the side that faces the middle.
  const MINI_SLOTS = [0.6, -0.6, 1.1];
  const miniOffset = (provider: Provider, index: number) =>
    MINI_SLOTS[index] * SPRITE * (SPOTS[provider].x < 0.5 ? 1 : -1);

  // Whoever was in the notch as this opened. Fixed from then on, or the entrance would replay as sessions take turns.
  const fromNotch = untrack(() => demo.current?.provider);

  // Farthest first, so nearer mascots overlap the ones behind them.
  const inhabitants = $derived(
    demo.sessions
      .map((session) => ({ session, provider: session.provider, minis: runningDelegates(session) }))
      .sort((a, b) => SPOTS[b.provider].rise - SPOTS[a.provider].rise),
  );
  const glow = (provider: Provider) =>
    demo.panel.showsActivity && demo.current?.provider === provider ? 0.7 : demo.hovered === provider ? 0.3 : 0;
</script>

<div class="island">
  <TerrainFill terrain={demo.settings.terrain} />
  <div class="mascots">
    {#each inhabitants as { session, provider, minis } (provider)}
      <div class={['spot', { 'from-notch': provider === fromNotch }]} style:left="{10 + SPOTS[provider].x * 80}%" style:bottom="{SPOTS[provider].rise}px">
        <button
          type="button"
          aria-label="{AGENTS[provider].name}, {session.task}"
          onclick={() => demo.openSession(provider)}
          onpointerenter={() => { demo.hovered = provider; }}
          onpointerleave={() => { demo.hovered = null; }}
        >
          <span class="glow" style:opacity={glow(provider)}></span>
          <Sprite {provider} task={session.task} mood={currentMood(session.mood)} size={SPRITE} />
        </button>
        {#each minis.slice(0, VISIBLE_MINIS) as mini, index (mini.id)}
          <span class="mini" style:left="{miniOffset(provider, index)}px" in:arrive={{ scale: 0.1, duration: 320 }} out:arrive={{ scale: 0.1, duration: 240 }}>
            <Sprite {provider} task="working" size={MINI} phase={index * 0.4} />
          </span>
        {/each}
      </div>
    {/each}
  </div>
</div>

<style>
  .island {
    position: absolute;
    inset: 0;
  }

  .mascots {
    position: absolute;
    inset: 0 calc(-1 * var(--flare-open));
  }

  .spot {
    position: absolute;
    width: 0;
    animation: walk-on 0.35s cubic-bezier(0.2, 0.9, 0.3, 1.2) backwards;
  }

  /* The mascot leaving the notch hands over to the one here once it has faded. */
  .from-notch {
    animation: hand-over 0.07s ease-out 0.07s backwards;
  }

  @keyframes walk-on {
    from { opacity: 0; translate: 0 10px; }
  }

  @keyframes hand-over {
    from { opacity: 0; filter: blur(5px); }
  }

  @media (prefers-reduced-motion: reduce) {
    .spot { animation: none; }
  }

  button {
    position: absolute;
    bottom: 0;
    left: -32px;
    display: block;
    padding: 0;
    border: 0;
    background: none;
    border-radius: 12px;
    cursor: pointer;
    transform-origin: bottom;
    transition: scale var(--spring-tap);
    --focus-gap: -4px;
  }

  button:active {
    scale: 1.15;
  }

  .glow {
    position: absolute;
    bottom: -4px;
    left: 7.5%;
    width: 85%;
    height: 25%;
    border-radius: 50%;
    background: rgb(102 179 255);
    filter: blur(8px);
    transition: opacity 0.15s;
  }

  .mini {
    position: absolute;
    bottom: -3px;
    margin-left: -16px;
    transform-origin: bottom;
  }
</style>
