<script lang="ts">
  import Icon from '../Icon.svelte';
  import type { Question } from '../scripts';
  import type { Answer } from '../session';

  interface Props {
    question: Question;
    /** Codex can only be answered in its own app, so its card is for reading. */
    isReadOnly: boolean;
    onanswer: (answer: Answer) => void;
    usesNumberKeys?: boolean;
  }

  let { question, isReadOnly, onanswer, usesNumberKeys = true }: Props = $props();

  let isTyping = $state(false);
  let typed = $state('');
  let shakes = $state(0);

  const typingNumber = $derived(question.options.length + 1);

  function choose(option: number) {
    if (isReadOnly) shakes++;
    else onanswer({ option });
  }

  function submitTyped(event: SubmitEvent) {
    event.preventDefault();
    if (typed.trim()) onanswer({ typed: typed.trim() });
  }

  function onkeydown(event: KeyboardEvent) {
    const isEditing = event.target instanceof HTMLInputElement || event.target instanceof HTMLTextAreaElement;
    const number = Number(event.key);
    if (!usesNumberKeys || isEditing || event.metaKey || event.ctrlKey || event.altKey || !number) return;
    if (number <= question.options.length) choose(number - 1);
    else if (number === typingNumber && question.allowsTyping && !isReadOnly) isTyping = true;
  }

  const focus = (node: HTMLInputElement) => node.focus({ preventScroll: true });
</script>

<svelte:window {onkeydown} />

<div class="card">
  <p class="header">{question.header}</p>
  <p class="question">{question.text}</p>
  <div class="options">
    {#each question.options as { label }, index (label)}
      <button type="button" class="option" onclick={() => choose(index)}>
        <span class="number">{index + 1}</span>
        <span class="text"><span class="label">{label}</span></span>
      </button>
    {/each}
    {#if question.allowsTyping && !isReadOnly}
      {#if isTyping}
        <form class="option" onsubmit={submitTyped}>
          <span class="number">{typingNumber}</span>
          <span class="text">
            <span class="label">Type something</span>
            <input bind:value={typed} placeholder="Type answer" aria-label="Your answer" autocomplete="off" {@attach focus} />
          </span>
          <button type="submit" class="send" aria-label="Submit answer" disabled={!typed.trim()}><Icon name="enter" size={12} /></button>
        </form>
      {:else}
        <button type="button" class="option" onclick={() => { isTyping = true; }}>
          <span class="number">{typingNumber}</span>
          <span class="text">
            <span class="label">Type something</span>
            <span class="detail">Type a custom answer</span>
          </span>
        </button>
      {/if}
    {/if}
  </div>
  {#if isReadOnly}
    {#key shakes}
      <p class={['hint', { shakes: shakes > 0 }]}>Reply directly in the Codex app or CLI</p>
    {/key}
  {/if}
</div>

<style>
  .card {
    margin: 4px 0;
    padding: 10px;
    border-radius: 8px;
    background: rgb(255 255 255 / 0.04);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--accent) 30%, transparent);
  }

  p {
    margin: 0;
  }

  .header {
    margin-bottom: 5px;
    color: var(--accent);
    font: 600 10px/12px var(--font-system);
    letter-spacing: 0.5px;
    text-transform: uppercase;
  }

  .question {
    margin-bottom: 6px;
    color: var(--app-text);
    font: 500 12px/16px var(--font-system);
    overflow-wrap: anywhere;
  }

  .options {
    display: grid;
    gap: 6px;
  }

  .option {
    display: flex;
    align-items: center;
    gap: 9px;
    width: 100%;
    padding: 5px 7px;
    border: 0;
    border-radius: 8px;
    background: color-mix(in srgb, var(--accent) 22%, transparent);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--accent) 16%, transparent);
    color: var(--app-text);
    text-align: left;
    cursor: pointer;
    transition: background 0.12s ease-out, box-shadow 0.12s ease-out, scale 0.16s ease-out;
  }

  .option:hover,
  .option:focus-visible {
    background: color-mix(in srgb, var(--accent) 34%, transparent);
    box-shadow:
      inset 0 0 0 1px color-mix(in srgb, var(--accent) 46%, transparent),
      0 2px 5px color-mix(in srgb, var(--accent) 14%, transparent);
  }

  button.option:active {
    background: color-mix(in srgb, var(--accent) 46%, transparent);
    scale: 0.985;
  }

  form.option {
    cursor: default;
  }

  .number {
    flex: none;
    width: 20px;
    border-radius: 5px;
    background: var(--accent-deep);
    color: rgb(255 255 255 / 0.82);
    font: 600 9px/20px var(--font-system);
    font-variant-numeric: tabular-nums;
    text-align: center;
  }

  .text {
    display: grid;
    flex: 1;
    gap: 2px;
    min-width: 0;
  }

  .label {
    font: 500 11px/14px var(--font-system);
  }

  .detail {
    color: var(--app-text-secondary);
    font: 400 10px/13px var(--font-system);
  }

  input {
    width: 100%;
    padding: 0;
    border: 0;
    outline: 0;
    background: none;
    color: #fff;
    font: 400 10px/14px var(--font-system);
  }

  input::placeholder {
    color: rgb(255 255 255 / 0.35);
  }

  .send {
    display: grid;
    place-items: center;
    width: 20px;
    height: 20px;
    padding: 0;
    border: 0;
    background: none;
    color: var(--app-text);
    cursor: pointer;
  }

  .send:disabled {
    color: var(--app-text-dim);
  }

  .hint {
    margin-top: 7px;
    color: var(--app-text-secondary);
    font: italic 500 10px/13px var(--font-system);
  }

  .shakes {
    animation: shake 0.35s ease-in-out;
  }

  @keyframes shake {
    20%, 60% { translate: 4px; }
    40%, 80% { translate: -4px; }
  }
</style>
