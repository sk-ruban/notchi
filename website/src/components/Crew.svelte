<script lang="ts">
  import { AGENTS } from '../demo/scripts';
  import Sprite from '../demo/Sprite.svelte';
  import type { Mood, Provider, Task } from '../demo/sprites';
  import { prefersReducedMotion } from '../lib/motion';

  const MOMENTS: { name: string; task: Task; mood: Mood }[] = [
    { name: 'Working', task: 'working', mood: 'neutral' },
    { name: 'Reading', task: 'reading', mood: 'neutral' },
    { name: 'Waiting', task: 'waiting', mood: 'neutral' },
    { name: 'Compacting', task: 'compacting', mood: 'neutral' },
    { name: 'Sleeping', task: 'sleeping', mood: 'neutral' },
    { name: 'Happy', task: 'idle', mood: 'happy' },
    { name: 'Elated', task: 'idle', mood: 'elated' },
    { name: 'Sad', task: 'idle', mood: 'sad' },
    { name: 'Sobbing', task: 'idle', mood: 'sob' },
  ];
  const CREW: Provider[] = ['codex', 'claude', 'devin'];
  const NEXT_EVERY_MS = 2_800;

  let section: HTMLElement;
  let shown = $state(0);
  let isBrowsing = $state(false);

  const moment = $derived(MOMENTS[shown]);
  // Codex isn't drawn reading; the app shows it working instead.
  const taskFor = (provider: Provider) => (moment.task === 'reading' && provider === 'codex' ? 'working' : moment.task);

  $effect(() => {
    if (isBrowsing || prefersReducedMotion()) return;
    let timer: ReturnType<typeof setInterval> | undefined;
    const observer = new IntersectionObserver(([{ isIntersecting }]) => {
      clearInterval(timer);
      if (isIntersecting) timer = setInterval(() => { shown = (shown + 1) % MOMENTS.length; }, NEXT_EVERY_MS);
    }, { threshold: 0.3 });
    observer.observe(section);
    return () => {
      observer.disconnect();
      clearInterval(timer);
    };
  });

  function show(index: number) {
    isBrowsing = true;
    shown = index;
  }
</script>

<section class="column" bind:this={section}>
  <h2>One glance is enough.</h2>
  <p>Each agent gets a mascot that acts out what it’s doing. Their moods come from your prompts, so be kind.</p>

  <div class="stage">
    <ul>
      {#each MOMENTS as { name }, index (name)}
        <li>
          <button
            type="button"
            aria-pressed={shown === index}
            onclick={() => show(index)}
            onfocus={() => show(index)}
            onpointerenter={({ pointerType }) => { if (pointerType === 'mouse') show(index); }}
          >{name}</button>
        </li>
      {/each}
    </ul>

    <div class="crew" aria-hidden="true">
      {#each CREW as provider, index (provider)}
        <div class={['member', provider, { floats: provider === 'claude' && moment.mood === 'sob' }]}>
          <span class="shadow"></span>
          <Sprite {provider} task={taskFor(provider)} mood={moment.mood} size={256} phase={index * 0.45} />
          <span class="tag">{AGENTS[provider].name}</span>
        </div>
      {/each}
    </div>
  </div>
</section>

<style>
  section {
    padding-top: 176px;
  }

  p {
    max-width: 37em;
    margin-top: 20px;
    color: var(--ink-soft);
    font-size: 19px;
    line-height: 1.45;
    text-wrap: pretty;
  }

  .stage {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    gap: 40px;
    margin-top: 48px;
  }

  ul {
    margin: 0 0 0 -14px;
    padding: 0;
    list-style: none;
  }

  button {
    width: 100%;
    padding: 6px 14px;
    border: 0;
    border-radius: 9px;
    background: none;
    color: var(--ink);
    font: 650 26px/32px var(--font-body);
    letter-spacing: -0.03em;
    text-align: left;
    cursor: pointer;
    --focus-gap: -3px;
  }

  button[aria-pressed='true'] {
    background: var(--ink);
    color: var(--field);
    --focus-color: var(--field);
  }

  /* Resized in steps, not fluidly, because a mascot's pixels only come out even at certain sizes. */
  .crew {
    display: flex;
    align-items: end;
    align-self: center;
    justify-content: center;
    max-width: 880px;
    /* The mascots' frames start with empty room, which can overlap the gap above. Any more and a bubble would reach the text. */
    margin-top: -72px;
    zoom: var(--zoom);
    --zoom: 1;
  }

  .member {
    position: relative;
  }

  /* A loose triangle, with Claude in front of the other two. */
  .codex { margin-bottom: 168px; }
  .claude { margin-inline: -24px; }
  .devin { margin-bottom: 192px; }

  /* Claude's sobbing sheet is drawn 7 pixels higher in its frame than the rest, clear of its own shadow. */
  .floats :global(.sprite) {
    position: relative;
    top: 28px;
  }

  .shadow {
    position: absolute;
    top: 244px;
    left: 32px;
    width: 192px;
    height: 24px;
    background: conic-gradient(var(--shade) 25%, transparent 0 50%, var(--shade) 0 75%, transparent 0) 0 0 / 8px 8px;
    clip-path: polygon(16px 0, calc(100% - 16px) 0, calc(100% - 16px) 4px, 100% 4px, 100% 16px, calc(100% - 16px) 16px, calc(100% - 16px) 24px, 16px 24px, 16px 16px, 0 16px, 0 4px, 16px 4px);
  }

  /* The names stay the same size however big the mascots are. */
  .tag {
    display: block;
    margin-top: 16px;
    font-weight: 500;
    font-size: calc(17px / var(--zoom));
    line-height: calc(22px / var(--zoom));
    text-align: center;
  }

  @media (width < 1024px) {
    .crew { --zoom: 0.75; }
  }

  @media (width < 820px) {
    .stage { gap: 24px; }
    button { font-size: 22px; }
    .crew { --zoom: 0.625; }
  }

  @media (width < 700px) {
    section { padding-top: 80px; }
    p { margin-top: 16px; font-size: 17px; }
    .stage { gap: 12px; margin-top: 28px; }
    .crew { --zoom: 0.5; }
  }

  /* Too narrow for the triangle, so they stand in a zigzag as tall as the list. */
  @media (width < 560px) {
    .crew { flex-direction: column; align-items: stretch; margin-top: 0; }
    .member { margin: -40px 0 0 auto; }
    .claude { margin: -40px auto 0 0; }
    .devin { margin-top: -28px; }
    .tag { font-size: calc(14px / var(--zoom)); line-height: calc(18px / var(--zoom)); }
  }

  /* Nearly below one another here, so Claude's speech bubble has to clear the name above it. */
  @media (width < 390px) {
    .claude { margin-top: 0; }
  }
</style>
