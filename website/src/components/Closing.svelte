<script lang="ts">
  import type { Snippet } from 'svelte';
  import Sprite from '../demo/Sprite.svelte';
  import type { Provider } from '../demo/sprites';

  let { children }: { children: Snippet } = $props();

  const CREW: Provider[] = ['codex', 'claude', 'devin'];

  let isAwake = $state(false);
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -- the mascots stirring is decoration around the link -->
<section
  onpointerover={({ target }) => { isAwake = (target as Element).closest('a') !== null; }}
  onpointerleave={() => { isAwake = false; }}
  onfocusin={() => { isAwake = true; }}
  onfocusout={() => { isAwake = false; }}
>
  <h2>Give your agents a face.</h2>
  {@render children()}
  <div class="hill" aria-hidden="true">
    {#each CREW as provider, index (provider)}
      <span class={provider}><Sprite {provider} task={isAwake ? 'idle' : 'sleeping'} mood={isAwake ? 'elated' : 'neutral'} size={192} phase={index * 0.7} /></span>
    {/each}
  </div>
</section>

<style>
  section {
    display: grid;
    justify-items: center;
    gap: 32px;
    padding-top: 208px;
    text-align: center;
  }

  h2 {
    font-size: clamp(56px, 8.4vw, 112px);
  }

  /* Scales as a whole, so the mascots stay on the hill's level parts. generate-terrain.mjs draws those where they lie. */
  .hill {
    position: relative;
    display: flex;
    justify-content: center;
    gap: 40px;
    width: 100%;
    height: 268px;
    margin-top: -8px;
    zoom: var(--zoom);
    --zoom: 1;
  }

  .hill::before {
    content: '';
    position: absolute;
    inset: auto 0 0;
    height: 120px;
    background: var(--shade);
    mask: url('../assets/terrain/page-hill.png') 50% 0 / 1248px 120px;
    image-rendering: pixelated;
  }

  /* Claude has the top; the others lie a little lower on either side. */
  .hill > span {
    position: relative;
    top: var(--drop, 0px);
  }

  .codex { --drop: 16px; }
  .devin { --drop: 20px; }

  @media (width < 700px) {
    section { gap: 28px; padding: 128px 0 0; }
    h2 { font-size: min(56px, 14vw); }
    .hill { --zoom: 0.5; }
  }

  @media (width < 360px) {
    .hill { --zoom: 0.42; }
  }
</style>
