<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import { prefersReducedMotion } from '../../lib/motion';
  import { TERRAINS } from '../../lib/terrain';
  import { SPRITES } from '../art';
  import { provideDemo } from '../demo.svelte';
  import { keepFocus } from '../focus';
  import { playIntro } from '../intro';
  import Notch from '../panel/Notch.svelte';
  import { isBusy } from '../session';
  import Dock from './Dock.svelte';
  import MenuBar from './MenuBar.svelte';
  import TerminalWindow from './TerminalWindow.svelte';

  const demo = provideDemo();
  const intro = new AbortController();

  const STARTS_WHEN_VISIBLE = 0.35;
  const CLOCK_MS = 250;
  /** Keys the demo answers to wherever the focus is: numbers pick an answer, and Escape closes or interrupts. */
  const WORKS_FROM_ANYWHERE = /^(\d|Escape)$/;

  let screen: HTMLElement;
  let screenWidth = $state(0);
  let isOffscreen = $state(false);

  const isRunning = $derived(demo.sessions.some(isBusy));

  $effect(() => {
    if (!isRunning) return;
    const timer = setInterval(demo.tick, CLOCK_MS);
    return () => clearInterval(timer);
  });

  onMount(() => {
    // Every sheet is a few kilobytes; having them ready keeps a mascot from blinking out when its state changes.
    const preload = () => Object.values(SPRITES).forEach(({ src }) => { new Image().src = src; });
    const idle = 'requestIdleCallback' in window ? requestIdleCallback(preload) : setTimeout(preload, 500);

    let hasStarted = prefersReducedMotion();
    const observer = new IntersectionObserver(([{ isIntersecting, intersectionRatio }]) => {
      isOffscreen = !isIntersecting;
      if (hasStarted || intersectionRatio < STARTS_WHEN_VISIBLE) return;
      hasStarted = true;
      playIntro(demo, intro.signal);
    }, { threshold: [0, STARTS_WHEN_VISIBLE] });
    observer.observe(screen);

    return () => {
      observer.disconnect();
      if (typeof idle === 'number') window.cancelIdleCallback?.(idle);
      intro.abort();
    };
  });

  // Dragged windows go back to where they opened when the screen changes width, or one could end up out of reach.
  $effect(() => {
    void screenWidth;
    untrack(() => demo.windows.forEach((appWindow) => { appWindow.offset = { x: 0, y: 0 }; }));
  });

  /** The visitor touched something, so the demo is theirs from here on, including any run it had started. */
  function takeOver() {
    demo.isPlayingIntro = false;
    intro.abort();
  }

  function onpointerdown(event: PointerEvent) {
    takeOver();
    const isOnWallpaper = event.target === event.currentTarget;
    if (isOnWallpaper && demo.panel.isOpen && !demo.panel.isPinned) demo.closePanel();
  }
</script>

<svelte:window onkeydown={({ key }) => { if (WORKS_FROM_ANYWHERE.test(key)) takeOver(); }} />

<!-- svelte-ignore a11y_no_static_element_interactions -- clicking the wallpaper closes the panel, as does Escape -->
<div class={['screen', { offscreen: isOffscreen }]} bind:this={screen} bind:clientWidth={screenWidth} {onpointerdown} onkeydowncapture={takeOver}>
  {#each TERRAINS as { id } (id)}
    <div class={['wallpaper', id, { shown: demo.settings.terrain === id }]}><div class="clouds"></div></div>
  {/each}
  <MenuBar />
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -- only follows presses on the controls inside -->
  <div class="windows" onclickcapture={keepFocus} onkeydowncapture={keepFocus}>
    {#each demo.windows as appWindow (appWindow.provider)}
      {#if !appWindow.isMinimized}<TerminalWindow {appWindow} />{/if}
    {/each}
  </div>
  <Dock />
  <Notch />
</div>

<style>
  .screen {
    position: relative;
    width: 100%;
    height: 100%;
    overflow: hidden;
    border-radius: var(--screen-radius);
    background: #86c7f0;
    container: screen / size;
    user-select: none;
    --focus-color: #000;
    --focus-width: 2px;
    --focus-gap: 2px;
  }

  .wallpaper,
  .clouds {
    position: absolute;
    inset: 0;
    image-rendering: pixelated;
    pointer-events: none;
  }

  /* All three stay loaded, and change in visible steps like the rest of the page. */
  .wallpaper {
    background: var(--scene) center bottom / 1248px 800px;
    opacity: 0;
    transition: opacity 0.6s steps(6);
  }

  .wallpaper.shown {
    z-index: 0;
    opacity: 1;
  }

  .clouds {
    background: var(--clouds) 0 0 / 1248px 320px repeat-x;
    animation: drift 420s steps(312) infinite;
  }

  .wallpaper:not(.shown) .clouds {
    animation-play-state: paused;
  }

  .grass {
    --scene: url('../../assets/terrain/wallpaper-grass.png');
    --clouds: url('../../assets/terrain/clouds-cool.png');
  }

  .water {
    --scene: url('../../assets/terrain/wallpaper-water.png');
    --clouds: url('../../assets/terrain/clouds-cool.png');
  }

  .ground {
    --scene: url('../../assets/terrain/wallpaper-ground.png');
    --clouds: url('../../assets/terrain/clouds-warm.png');
  }

  @keyframes drift {
    to { background-position-x: 1248px; }
  }

  /* Holds no space itself, so clicks between windows reach the wallpaper. */
  .windows {
    display: contents;
  }

  .offscreen :global(*) {
    animation-play-state: paused !important;
  }

  @media (prefers-reduced-motion: reduce) {
    .clouds { animation: none; }
  }
</style>
