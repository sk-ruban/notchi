<script lang="ts">
  import { SPRITES } from './art';
  import { loopSeconds, sheetName, spriteMotion, type Mood, type Provider, type Task } from './sprites';

  interface Props {
    provider: Provider;
    task?: Task;
    mood?: Mood;
    size?: number;
    place?: 'notch' | 'island';
    /** Shifts the loop so mascots side by side never move in step. */
    phase?: number;
  }

  const NEVER_MIRRORED = new Set<Task>(['reading', 'sleeping', 'waving']);

  let { provider, task = 'idle', mood = 'neutral', size = 64, place = 'island', phase = 0 }: Props = $props();

  const name = $derived(sheetName(SPRITES, provider, task, mood));
  const motion = $derived(spriteMotion(task, mood, place));
  const loop = $derived(loopSeconds(name, task, SPRITES[name].frames));

  let isMirrored = $state(false);
  // The working bubble's dots would run backwards in a mirrored sheet, so those have hand-flipped versions.
  const flippedName = $derived(`${name}_flipped`);
  const sheet = $derived(isMirrored && flippedName in SPRITES ? SPRITES[flippedName] : SPRITES[name]);

  // Faces a random way each time it starts something new.
  $effect(() => {
    void name;
    isMirrored = !NEVER_MIRRORED.has(task) && Math.random() < 0.5;
  });
</script>

<span
  class={['sprite', { trembles: motion.trembles }]}
  style:--size="{size}px"
  style:--bob="{motion.bobPixels}px"
  style:--bob-seconds="{motion.bobSeconds}s"
  style:--sway="{motion.swayDegrees}deg"
  style:--delay="{-phase}s"
>
  {#key name}
    <span
      class={['frames', { once: task === 'waving' }]}
      style:background-image="url({sheet.src})"
      style:--frames={sheet.frames}
      style:--loop="{loop}s"
      style:scale={isMirrored && sheet === SPRITES[name] ? '-1 1' : null}
    ></span>
  {/key}
</span>

<style>
  .sprite,
  .frames {
    display: block;
    width: var(--size);
    height: var(--size);
  }

  .sprite {
    flex: none;
    pointer-events: none;
    transform-origin: bottom;
    animation:
      bob var(--bob-seconds) cubic-bezier(0.65, 0, 0.35, 1) var(--delay) infinite,
      sway 2s ease-in-out var(--delay) infinite;
  }

  .trembles {
    animation: tremble 0.5s ease-in-out infinite;
  }

  .frames {
    background-size: calc(var(--frames) * 100%) 100%;
    image-rendering: pixelated;
    animation: play var(--loop) steps(var(--frames), jump-none) var(--delay) infinite;
  }

  .once {
    animation-delay: 0s;
    animation-iteration-count: 1;
    animation-fill-mode: forwards;
  }

  @keyframes play {
    from { background-position-x: 0%; }
    to { background-position-x: 100%; }
  }

  @keyframes bob {
    0%, 100% { translate: 0 var(--bob); }
    50% { translate: 0 calc(-1 * var(--bob)); }
  }

  @keyframes sway {
    0%, 50%, 100% { rotate: 0deg; }
    25% { rotate: var(--sway); }
    75% { rotate: calc(-1 * var(--sway)); }
  }

  @keyframes tremble {
    0%, 50%, 100% { translate: 0; }
    25% { translate: 0.4px; }
    75% { translate: -0.4px; }
  }

  @media (prefers-reduced-motion: reduce) {
    .sprite, .frames { animation: none; }
  }
</style>
