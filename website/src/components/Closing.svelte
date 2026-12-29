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
  <h2>Wake them up.</h2>
  {@render children()}
  <div class="crew" aria-hidden="true">
    {#each CREW as provider, index (provider)}
      <span><Sprite {provider} task={isAwake ? 'idle' : 'sleeping'} mood={isAwake ? 'elated' : 'neutral'} size={192} phase={index * 0.7} /></span>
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

  .crew {
    z-index: 1;
    display: flex;
    justify-content: center;
    gap: 40px;
    /* The hill keeps its size on phones, so they have to sink into it by the same distance. */
    margin: -8px 0 calc(-64px / var(--zoom));
    zoom: var(--zoom);
    --zoom: 1;
  }

  section::after {
    content: '';
    width: 100%;
    height: 120px;
    background: var(--shade);
    mask: url('../assets/terrain/page-hill.png') 50% 0 / 1248px 120px;
    image-rendering: pixelated;
  }

  @media (width < 700px) {
    section { gap: 28px; padding: 128px 0 0; }
    h2 { font-size: min(56px, 15vw); }
    .crew { --zoom: 0.5; }
  }

  @media (width < 360px) {
    .crew { --zoom: 0.42; }
  }
</style>
