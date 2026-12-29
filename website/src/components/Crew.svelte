<script lang="ts">
  import { AGENTS } from '../demo/scripts';
  import Sprite from '../demo/Sprite.svelte';
  import type { Mood, Provider, Task } from '../demo/sprites';
  import { prefersReducedMotion } from '../lib/motion';

  interface Moment {
    name: string;
    when: string;
    task: Task;
    mood: Mood;
  }

  const MOMENTS: Moment[] = [
    { name: 'Working', when: 'It’s busy with your prompt', task: 'working', mood: 'neutral' },
    { name: 'Reading', when: 'It’s looking something up on the web', task: 'reading', mood: 'neutral' },
    { name: 'Waiting', when: 'It needs your permission, or an answer', task: 'waiting', mood: 'neutral' },
    { name: 'Compacting', when: 'It’s squeezing down a full context window', task: 'compacting', mood: 'neutral' },
    { name: 'Sleeping', when: 'Nothing has happened for five minutes', task: 'sleeping', mood: 'neutral' },
    { name: 'Happy', when: 'You said something nice', task: 'idle', mood: 'happy' },
    { name: 'Elated', when: 'You said it like you meant it', task: 'idle', mood: 'elated' },
    { name: 'Sad', when: 'You said something else', task: 'idle', mood: 'sad' },
    { name: 'Sobbing', when: 'You kept going', task: 'idle', mood: 'sob' },
  ];
  const CREW: Provider[] = ['codex', 'devin', 'claude'];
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
  <div class="words">
    <h2>One glance is enough.</h2>
    <p>Each agent gets a mascot that acts out what it’s doing. Their moods come from your prompts, so be kind.</p>
    <ul>
      {#each MOMENTS as { name, when }, index (name)}
        <li>
          <button
            type="button"
            aria-pressed={shown === index}
            onclick={() => show(index)}
            onfocus={() => show(index)}
            onpointerenter={({ pointerType }) => { if (pointerType === 'mouse') show(index); }}
          >
            <span class="name">{name}</span><span class="when">{when}</span>
          </button>
        </li>
      {/each}
    </ul>
  </div>

  <div class="crew" aria-hidden="true">
    {#each CREW as provider, index (provider)}
      <div class="member {provider}">
        <span class="shadow"></span>
        <Sprite {provider} task={taskFor(provider)} mood={moment.mood} size={256} phase={index * 0.45} />
        <span class="tag">{AGENTS[provider].name}</span>
      </div>
    {/each}
  </div>
</section>

<style>
  section {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 608px;
    align-items: end;
    gap: 48px;
    padding-top: 176px;
  }

  p {
    max-width: 30em;
    margin: 20px 0 28px;
    color: var(--ink-soft);
    font-size: 19px;
    line-height: 1.45;
  }

  ul {
    margin: 0 -14px;
    padding: 0;
    list-style: none;
  }

  button {
    display: flex;
    align-items: baseline;
    gap: 14px;
    width: 100%;
    padding: 5px 14px;
    border: 0;
    border-radius: 9px;
    background: none;
    color: var(--ink);
    font: inherit;
    text-align: left;
    cursor: pointer;
    --focus-gap: -3px;
  }

  button[aria-pressed='true'] {
    background: var(--ink);
    color: var(--field);
    --focus-color: var(--field);
  }

  .name {
    flex: none;
    width: 148px;
    font-weight: 650;
    font-size: 24px;
    letter-spacing: -0.03em;
    line-height: 32px;
  }

  .when {
    font-size: 16px;
    line-height: 1.3;
  }

  .crew {
    position: relative;
    height: 480px;
  }

  .member {
    position: absolute;
  }

  .codex { bottom: 176px; left: 0; }
  .devin { right: 0; bottom: 200px; }
  .claude { bottom: 0; left: 176px; }

  .shadow {
    position: absolute;
    bottom: -12px;
    left: 32px;
    width: 192px;
    height: 24px;
    background: conic-gradient(var(--shade) 25%, transparent 0 50%, var(--shade) 0 75%, transparent 0) 0 0 / 8px 8px;
    clip-path: polygon(16px 0, calc(100% - 16px) 0, calc(100% - 16px) 4px, 100% 4px, 100% 16px, calc(100% - 16px) 16px, calc(100% - 16px) 24px, 16px 24px, 16px 16px, 0 16px, 0 4px, 16px 4px);
  }

  .tag {
    position: absolute;
    top: calc(100% + 16px);
    left: 0;
    width: 100%;
    font-weight: 500;
    font-size: 16px;
    line-height: 20px;
    text-align: center;
  }

  @media (width < 1200px) {
    section {
      grid-template-columns: minmax(0, 1fr);
      gap: 76px;
    }

    .crew {
      order: -1;
      width: 608px;
      margin-inline: auto;
    }
  }

  @media (width < 700px) {
    section { gap: 56px; padding-top: 80px; }
    p { margin: 16px 0 20px; font-size: 17px; }
    .name { width: 112px; font-size: 19px; line-height: 26px; }
    .when { font-size: 14px; }
    .crew { zoom: 0.55; }
    .tag { font-size: 26px; line-height: 32px; }
  }

  @media (width < 360px) {
    .crew { zoom: 0.46; }
  }
</style>
