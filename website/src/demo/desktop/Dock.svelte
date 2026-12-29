<script lang="ts">
  import type { ImageMetadata } from 'astro';
  import claudeIcon from '../../assets/apps/claude.webp';
  import codexIcon from '../../assets/apps/codex.webp';
  import devinIcon from '../../assets/apps/devin.webp';
  import teletableIcon from '../../assets/apps/teletable.webp';
  import { useDemo } from '../demo.svelte';
  import { AGENTS } from '../scripts';
  import type { Provider } from '../sprites';

  const demo = useDemo();

  const AGENT_APPS: { provider: Provider; icon: ImageMetadata }[] = [
    { provider: 'claude', icon: claudeIcon },
    { provider: 'codex', icon: codexIcon },
    { provider: 'devin', icon: devinIcon },
  ];
  const BOUNCE_MS = 700;

  let bouncing = $state<Provider | null>(null);

  const isOpen = (provider: Provider) => demo.windows.some((appWindow) => appWindow.provider === provider);

  function launch(provider: Provider) {
    if (!isOpen(provider)) {
      bouncing = provider;
      setTimeout(() => { if (bouncing === provider) bouncing = null; }, BOUNCE_MS);
    }
    demo.openWindow(provider);
  }

  const togglePanel = () => (demo.panel.isOpen ? demo.closePanel() : demo.openPanel());
</script>

{#snippet app(src: string, name: string, isRunning: boolean)}
  <img {src} alt="" width="60" height="60" draggable="false" />
  <span class="label">{name}</span>
  {#if isRunning}<span class="running"></span>{/if}
{/snippet}

<nav aria-label="Dock">
  <button type="button" onclick={togglePanel}>{@render app('/app-icon.webp', 'Notchi', true)}</button>
  {#each AGENT_APPS as { provider, icon } (provider)}
    <button type="button" class={{ bouncing: bouncing === provider }} onclick={() => launch(provider)}>
      {@render app(icon.src, AGENTS[provider].name, isOpen(provider))}
    </button>
  {/each}
  <span class="divider"></span>
  <a href="https://teletable.app" target="_blank" rel="noopener">{@render app(teletableIcon.src, 'Teletable', false)}</a>
</nav>

<style>
  nav {
    position: absolute;
    bottom: 10px;
    left: 50%;
    z-index: 900;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 9px 10px 11px;
    border-radius: 22px;
    background: rgb(255 255 255 / 0.3);
    backdrop-filter: blur(18px) saturate(1.5);
    box-shadow: inset 0 0 0 0.5px rgb(255 255 255 / 0.65), 0 0 0 0.5px rgb(0 0 0 / 0.14), 0 6px 20px rgb(0 0 0 / 0.14);
    translate: -50%;
  }

  button,
  a {
    position: relative;
    display: block;
    width: 50px;
    height: 50px;
    padding: 0;
    border: 0;
    border-radius: 12px;
    background: none;
    cursor: pointer;
    transform-origin: bottom;
    --focus-gap: 3px;
    transition: scale 0.18s cubic-bezier(0.2, 0.9, 0.3, 1.2), translate 0.18s cubic-bezier(0.2, 0.9, 0.3, 1.2);
  }

  button:hover,
  a:hover {
    scale: 1.16;
    translate: 0 -3px;
  }

  button:active img,
  a:active img {
    filter: brightness(0.75);
  }

  .bouncing {
    animation: bounce 0.7s cubic-bezier(0.3, 0, 0.5, 1);
  }

  @keyframes bounce {
    0%, 55%, 100% { translate: 0; }
    25% { translate: 0 -26px; }
    75% { translate: 0 -10px; }
  }

  @media (prefers-reduced-motion: reduce) {
    .bouncing { animation: none; }
  }

  /* Mac icon files leave a margin around the shape itself. */
  img {
    display: block;
    width: 60px;
    height: 60px;
    margin: -5px;
  }

  .running {
    position: absolute;
    bottom: -7px;
    left: 50%;
    width: 4px;
    height: 4px;
    border-radius: 50%;
    background: rgb(0 0 0 / 0.65);
    translate: -50%;
  }

  .divider {
    width: 1px;
    height: 40px;
    background: rgb(0 0 0 / 0.16);
  }

  .label {
    position: absolute;
    bottom: calc(100% + 12px);
    left: 50%;
    padding: 3px 10px;
    border-radius: 7px;
    background: rgb(246 248 250 / 0.92);
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.2), 0 3px 10px rgb(0 0 0 / 0.18);
    color: rgb(0 0 0 / 0.86);
    font: 500 11.5px/16px var(--font-system);
    white-space: nowrap;
    opacity: 0;
    translate: -50%;
    pointer-events: none;
  }

  button:hover .label,
  button:focus-visible .label,
  a:hover .label,
  a:focus-visible .label {
    opacity: 1;
  }

  @container screen (width < 440px) {
    nav { gap: 5px; padding-inline: 8px; }
  }
</style>
