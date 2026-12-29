<script lang="ts">
  import type { Snippet } from 'svelte';

  let { children, onarrive }: { children: Snippet; onarrive?: () => void } = $props();

  const OPENS_WHEN_VISIBLE = 0.4;

  let isOpen = $state(false);

  function openOnArrival(element: HTMLElement) {
    const observer = new IntersectionObserver(([{ isIntersecting }]) => {
      if (!isIntersecting) return;
      isOpen = true;
      onarrive?.();
      observer.disconnect();
    }, { threshold: OPENS_WHEN_VISIBLE });
    observer.observe(element);
    return () => observer.disconnect();
  }
</script>

<!-- Always takes its full space, so nothing below moves when it opens. -->
<div class="space" {@attach openOnArrival}>
  <div class={['shape squircle', { open: isOpen }]}>
    <div class="content">{@render children()}</div>
  </div>
</div>

<style>
  .space {
    display: grid;
  }

  /* Starts as small as a closed notch, and springs open the way the notch does. */
  .shape {
    --round: 24px;
    --focus-color: #fff;
    --focus-width: 2px;
    --focus-gap: 2px;
    display: grid;
    background: #000;
    color: var(--app-text);
    clip-path: inset(0 calc(50% - 64px) calc(100% - 38px) round 19px);
    transition: clip-path var(--spring-open);
  }

  /* Any rounder and it would cut into the squircle's own corners. */
  .shape.open {
    clip-path: inset(0 round 18px);
  }

  .content {
    display: grid;
    align-content: center;
    opacity: 0;
    translate: 0 -12px;
    transition: opacity 0.22s ease-out 0.1s, translate 0.22s ease-out 0.1s;
  }

  .open .content {
    opacity: 1;
    translate: 0;
  }

  @media (prefers-reduced-motion: reduce) {
    .shape, .content { transition: none; }
  }

  @media (scripting: none) {
    .shape { clip-path: none; }
    .content { opacity: 1; translate: 0; }
  }
</style>
