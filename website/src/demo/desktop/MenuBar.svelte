<script lang="ts">
  import { onMount } from 'svelte';
  import { TERRAINS } from '../../lib/terrain';
  import AppleLogo from '../AppleLogo.svelte';
  import { useDemo } from '../demo.svelte';
  import { keepFocus } from '../focus';
  import Icon from '../Icon.svelte';
  import { SUGGESTIONS } from '../scripts';

  const demo = useDemo();

  type Menu = 'prompts' | 'island';

  let openMenu = $state<Menu | null>(null);
  let bar = $state<HTMLElement>();
  let clock = $state({ day: '', time: '' });

  const frontProvider = $derived(
    demo.windows.filter(({ isMinimized }) => !isMinimized).sort((a, b) => b.order - a.order)[0]?.provider ?? 'claude',
  );

  onMount(() => {
    const showTime = () => {
      const now = new Date();
      clock = {
        day: now.toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric' }).replace(',', ''),
        time: now.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' }),
      };
    };
    showTime();
    const timer = setInterval(showTime, 1_000);
    return () => clearInterval(timer);
  });

  function onpointerdown(event: PointerEvent) {
    if (openMenu && !bar?.contains(event.target as Node)) openMenu = null;
  }

  function onkeydown(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !openMenu) return;
    openMenu = null;
    // An open menu is in front of everything, so nothing behind it gets this Escape.
    event.stopImmediatePropagation();
  }

  function choose(action: () => void) {
    action();
    openMenu = null;
  }
</script>

<svelte:window {onpointerdown} {onkeydown} />

{#snippet menu(id: Menu, title: string, items: { label: string; isChecked?: boolean; run: (event: MouseEvent) => void }[])}
  <div class="menu">
    <button
      type="button"
      class="title"
      aria-expanded={openMenu === id}
      onclick={() => { openMenu = openMenu === id ? null : id; }}
      onpointerenter={() => { if (openMenu) openMenu = id; }}
    >{title}</button>
    {#if openMenu === id}
      <ul>
        {#each items as { label, isChecked, run } (label)}
          <li>
            <button type="button" onclick={(event) => choose(() => run(event))}>
              {#if isChecked !== undefined}<span class="check">{#if isChecked}<Icon name="check" size={12} weight={3} />{/if}</span>{/if}
              {label}
            </button>
          </li>
        {/each}
      </ul>
    {/if}
  </div>
{/snippet}

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -- only follows presses on the controls inside -->
<div class="bar" bind:this={bar} onclickcapture={keepFocus} onkeydowncapture={keepFocus}>
  <span class="logo"><AppleLogo height={17} /></span>
  <strong>Terminal</strong>
  {@render menu('prompts', 'Prompts', SUGGESTIONS.map((label) => ({ label, run: () => demo.submit(frontProvider, label) })))}
  {@render menu('island', 'Island', TERRAINS.map(({ id, name }) => ({
    label: name,
    isChecked: demo.settings.terrain === id,
    run: ({ clientX, clientY }) => demo.setTerrain(id, { x: clientX, y: clientY }),
  })))}
  <span class="spacer"></span>
  <button type="button" class="title sound" aria-label={demo.settings.isMuted ? 'Turn sound on' : 'Turn sound off'} onclick={demo.toggleMute}>
    <Icon name={demo.settings.isMuted ? 'volumeOff' : 'volume'} size={17} />
  </button>
  <time><span class="day">{clock.day}</span>{clock.time}</time>
</div>

<style>
  .bar {
    position: absolute;
    inset: 0 0 auto;
    z-index: 950;
    display: flex;
    align-items: center;
    gap: 2px;
    height: 38px;
    padding: 0 16px 0 10px;
    color: rgb(0 0 0 / 0.84);
    font: 500 13px/20px var(--font-system);
    white-space: nowrap;
  }

  .logo {
    margin: -2px 8px 0 10px;
  }

  strong {
    margin: 0 8px 0 6px;
    font-weight: 700;
  }

  .spacer {
    flex: 1;
  }

  .menu {
    position: relative;
  }

  .title {
    padding: 2px 9px;
    border: 0;
    border-radius: 6px;
    background: none;
    color: inherit;
    font: inherit;
    cursor: default;
  }

  .title:hover,
  .title[aria-expanded='true'] {
    background: rgb(0 0 0 / 0.12);
  }

  .sound {
    padding: 4px 7px;
  }

  time {
    min-width: 142px;
    padding-left: 6px;
    text-align: right;
    font-variant-numeric: tabular-nums;
  }

  .day {
    margin-right: 8px;
  }

  ul {
    position: absolute;
    top: 31px;
    left: 0;
    z-index: 1;
    min-width: 170px;
    margin: 0;
    padding: 5px;
    border-radius: 11px;
    background: rgb(246 248 250 / 0.86);
    backdrop-filter: blur(24px) saturate(1.6);
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.22), 0 10px 32px rgb(0 0 0 / 0.26);
    list-style: none;
  }

  li button {
    display: flex;
    align-items: center;
    gap: 4px;
    width: 100%;
    padding: 2px 10px;
    border: 0;
    border-radius: 7px;
    background: none;
    color: rgb(0 0 0 / 0.86);
    font: 400 13px/20px var(--font-system);
    text-align: left;
    cursor: default;
  }

  li button:hover,
  li button:focus-visible {
    outline: none;
    background: rgb(0 122 255);
    color: #fff;
  }

  .check {
    display: grid;
    place-items: center;
    width: 14px;
    margin-left: -4px;
  }

  @container screen (width < 700px) {
    .bar { padding-inline: 6px; }
    strong, .sound, .menu, .day { display: none; }
    time { min-width: 0; font-size: 12px; }
  }
</style>
