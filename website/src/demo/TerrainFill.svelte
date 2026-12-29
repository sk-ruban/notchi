<script lang="ts">
  import grassTile from '../assets/terrain/page-grass.png';
  import { prefersReducedMotion } from '../lib/motion';
  import type { Terrain } from '../lib/terrain';
  import { CRATER, GROUND_TILE, WATER_FRAMES } from './art';

  let { terrain }: { terrain: Terrain } = $props();

  const WATER_FRAMES_PER_SECOND = 4;
  // The app draws its 16px tiles at double size.
  const TILE = '32px';
  const GRASS_TILE = '320px';

  let frame = $state(0);

  $effect(() => {
    if (terrain !== 'water' || prefersReducedMotion()) return;
    const timer = setInterval(() => { frame = (frame + 1) % WATER_FRAMES.length; }, 1000 / WATER_FRAMES_PER_SECOND);
    return () => clearInterval(timer);
  });

  const tile = $derived({ grass: grassTile.src, water: WATER_FRAMES[frame], ground: GROUND_TILE }[terrain]);
</script>

<div class="terrain" style:background-image="url({tile})" style:background-size={terrain === 'grass' ? GRASS_TILE : TILE}>
  {#if terrain === 'ground'}
    <img src={CRATER} alt="" style:left="25%" style:top="40%" />
    <img src={CRATER} alt="" style:left="75%" style:top="65%" />
  {/if}
</div>

<style>
  .terrain {
    position: absolute;
    inset: 0;
    overflow: hidden;
    image-rendering: pixelated;
    container-type: size;
  }

  img {
    position: absolute;
    width: round(down, min(64px, 24cqw, 55cqh), 2px);
    aspect-ratio: 1;
    translate: -50% -50%;
    image-rendering: pixelated;
  }
</style>
