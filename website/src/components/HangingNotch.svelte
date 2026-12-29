<script lang="ts">
  import type { Snippet } from 'svelte';

  let { children, onarrive }: { children: Snippet; onarrive?: () => void } = $props();

  const DROPS_WHEN_VISIBLE = 0.4;

  let hasDropped = $state(false);

  function drop(element: HTMLElement) {
    const observer = new IntersectionObserver(([{ isIntersecting }]) => {
      if (!isIntersecting) return;
      hasDropped = true;
      onarrive?.();
      observer.disconnect();
    }, { threshold: DROPS_WHEN_VISIBLE });
    observer.observe(element);
    return () => observer.disconnect();
  }
</script>

<!-- Always takes its full space, so nothing below moves when it drops. -->
<div class="space" {@attach drop}>
  <div class={['notch', { dropped: hasDropped }]}>
    <div class="content">{@render children()}</div>
  </div>
</div>

<style>
  .notch {
    --flare: 19px;
    position: relative;
    margin-inline: var(--flare);
    border-radius: 0 0 24px 24px;
    background: #000;
    color: var(--app-text);
    --focus-color: #fff;
    --focus-width: 2px;
    --focus-gap: 2px;
    clip-path: inset(0 calc(-1 * var(--flare)) calc(100% - 38px) round 0 0 24px 24px);
    transition: clip-path var(--spring-open);
  }

  .notch.dropped {
    clip-path: inset(0 calc(-1 * var(--flare)) 0 round 0 0 24px 24px);
  }

  .notch::before,
  .notch::after {
    content: '';
    position: absolute;
    top: 0;
    width: var(--flare);
    height: var(--flare);
  }

  .notch::before {
    right: 100%;
    background: radial-gradient(circle at 0 100%, transparent calc(var(--flare) - 0.5px), #000 var(--flare));
  }

  .notch::after {
    left: 100%;
    background: radial-gradient(circle at 100% 100%, transparent calc(var(--flare) - 0.5px), #000 var(--flare));
  }

  .content {
    opacity: 0;
    translate: 0 -12px;
    transition: opacity 0.22s ease-out 0.1s, translate 0.22s ease-out 0.1s;
  }

  .dropped .content {
    opacity: 1;
    translate: 0;
  }

  @media (prefers-reduced-motion: reduce) {
    .notch, .content { transition: none; }
  }

  @media (scripting: none) {
    .notch { clip-path: none; }
    .content { opacity: 1; translate: 0; }
  }
</style>
