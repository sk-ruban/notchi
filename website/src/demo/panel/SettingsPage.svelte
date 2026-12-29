<script lang="ts">
  import { TERRAINS } from '../../lib/terrain';
  import { useDemo } from '../demo.svelte';
  import Icon from '../Icon.svelte';
  import type { IconName } from '../icons';
  import TerrainFill from '../TerrainFill.svelte';

  const demo = useDemo();
  const { settings } = demo;

  const switches: { icon: IconName; title: string; isOn: () => boolean; toggle: () => void }[] = [
    { icon: 'bell', title: 'Notification Sound', isOn: () => !settings.isMuted, toggle: demo.toggleMute },
    { icon: 'leaf', title: 'Show Island', isOn: () => settings.showsIsland, toggle: () => { settings.showsIsland = !settings.showsIsland; } },
    { icon: 'branch', title: 'Show Git Branch & PR', isOn: () => settings.showsBranch, toggle: () => { settings.showsBranch = !settings.showsBranch; } },
  ];
</script>

<section aria-label="Settings">
  <p class="row"><Icon name="photo" size={14} />Island Background</p>
  <div class="terrains">
    {#each TERRAINS as { id, name } (id)}
      <button
        type="button"
        aria-label={name}
        aria-pressed={settings.terrain === id}
        onclick={({ clientX, clientY }) => demo.setTerrain(id, { x: clientX, y: clientY })}
      >
        <span class="preview"><TerrainFill terrain={id} /></span>
      </button>
    {/each}
  </div>
  <hr />
  {#each switches as { icon, title, isOn, toggle } (title)}
    <button type="button" class="row" role="switch" aria-checked={isOn()} onclick={toggle}>
      <Icon name={icon} size={14} />{title}<span class="switch"></span>
    </button>
  {/each}
</section>

<style>
  section {
    display: grid;
    align-content: start;
    gap: 8px;
    padding: 5px 14px;
  }

  .row {
    display: flex;
    align-items: center;
    gap: 11px;
    width: 100%;
    margin: 0;
    padding: 4px 3px;
    border: 0;
    background: none;
    color: var(--app-text);
    font: 400 12px/18px var(--font-system);
    text-align: left;
  }

  button {
    cursor: pointer;
  }

  .row :global(svg) {
    color: var(--app-text-secondary);
  }

  .terrains {
    display: grid;
    grid-template-columns: repeat(3, 1fr);
    gap: 8px;
  }

  .terrains button {
    padding: 6px;
    border: 0;
    border-radius: 8px;
    background: rgb(255 255 255 / 0.04);
  }

  .terrains button[aria-pressed='true'] {
    box-shadow: inset 0 0 0 1px var(--app-green);
  }

  .preview {
    position: relative;
    display: block;
    height: 48px;
    overflow: hidden;
    border-radius: 4px;
  }

  hr {
    width: 100%;
    margin: 0;
    border: 0;
    border-top: 1px solid rgb(255 255 255 / 0.08);
  }

  .switch {
    position: relative;
    width: 32px;
    height: 18px;
    margin-left: auto;
    border-radius: 9px;
    background: rgb(255 255 255 / 0.15);
    transition: background 0.15s ease-in-out;
  }

  .switch::before {
    content: '';
    position: absolute;
    top: 2px;
    left: 2px;
    width: 14px;
    height: 14px;
    border-radius: 50%;
    background: #fff;
    transition: translate 0.15s ease-in-out;
  }

  [aria-checked='true'] .switch {
    background: var(--app-green);
  }

  [aria-checked='true'] .switch::before {
    translate: 14px;
  }
</style>
