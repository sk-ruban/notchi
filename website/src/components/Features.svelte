<script lang="ts">
  import { accentStyle } from '../demo/panel/accents';
  import { seriesFor, totalsFor } from '../demo/panel/costs';
  import CostChart from '../demo/panel/CostChart.svelte';
  import { dollars } from '../demo/panel/format';
  import QuestionCard from '../demo/panel/QuestionCard.svelte';
  import UsageRing from '../demo/panel/UsageRing.svelte';
  import { tokensLabel } from '../demo/session';
  import Sprite from '../demo/Sprite.svelte';
  import { prefersReducedMotion } from '../lib/motion';
  import HangingNotch from './HangingNotch.svelte';

  const PERMISSION = {
    header: 'Permission Request',
    text: 'git push origin main',
    options: [{ label: 'Yes' }, { label: 'Yes, and don’t ask again' }, { label: 'No' }],
  };
  const THANKS = ['Pushed. That went out before you even switched windows.', 'Pushed. It won’t ask about this one again.', 'Okay, it stays on your machine.'];
  const ASKS_AGAIN_AFTER_MS = 3_600;

  let answered = $state<number | null>(null);
  let permission: HTMLElement;

  function answer(choice: { option: number } | { typed: string }) {
    if (!('option' in choice)) return;
    // The pressed button is about to go, so focus waits on the notch around it.
    if (permission.contains(document.activeElement)) permission.focus({ preventScroll: true });
    answered = choice.option;
    setTimeout(() => { answered = null; }, ASKS_AGAIN_AFTER_MS);
  }

  const USED_AT_FIRST = 46;
  const USED_AT_WARNING = 82;
  const FILLS_EVERY_MS = 45;

  let used = $state(USED_AT_WARNING);

  function fillLimit() {
    if (prefersReducedMotion()) return;
    used = USED_AT_FIRST;
    const timer = setInterval(() => {
      used++;
      if (used >= USED_AT_WARNING) clearInterval(timer);
    }, FILLS_EVERY_MS);
  }

  const series = seriesFor('all');
  let day = $state<number | null>(null);
  const totals = $derived(totalsFor('all', day));
</script>

<section>
  <h2 class="column">It hangs around for the boring parts too.</h2>
  <div class="edge">
    <div class="column notches">
      <article>
        <HangingNotch>
          <div class="permission" bind:this={permission} role="group" aria-label={PERMISSION.header} aria-live="polite" tabindex="-1" style={accentStyle('claude')}>
            <div class="island">
              <Sprite provider="claude" task={answered === null ? 'waiting' : 'idle'} mood={answered === null ? 'neutral' : 'happy'} size={64} />
            </div>
            {#if answered === null}
              <QuestionCard question={PERMISSION} isReadOnly={false} onanswer={answer} usesNumberKeys={false} />
            {:else}
              <p class="thanks">{THANKS[answered]}</p>
            {/if}
          </div>
        </HangingNotch>
        <h3>Answer from the notch</h3>
        <p>Claude’s questions and permission requests show up here. Click one, and it carries on without you leaving what you were doing.</p>
      </article>

      <article>
        <HangingNotch onarrive={fillLimit}>
          <div class="limit">
            <UsageRing percent={used} />
            <Sprite provider="claude" task={used >= USED_AT_WARNING ? 'waiting' : 'working'} mood={used >= USED_AT_WARNING ? 'sad' : 'neutral'} size={32} place="notch" />
            <p><strong>{100 - used}% of your session left</strong>Resets in 48m</p>
          </div>
        </HangingNotch>
        <h3>See the limit coming</h3>
        <p>A ring beside the notch fills as you use up your plan. With 20% to go it speaks up, and tells you when the limit resets.</p>
      </article>

      <article>
        <HangingNotch>
          <div class="costs">
            <dl>
              <div><dt>{day === null ? 'Today' : 'That day'}</dt><dd>{dollars(totals.dayDollars)}</dd></div>
              <div><dt>30d</dt><dd>{dollars(totals.windowDollars)}</dd></div>
              <div><dt>30d toks</dt><dd>{tokensLabel(totals.windowTokens)}</dd></div>
            </dl>
            <CostChart {series} height={120} bind:selectedDay={day} />
          </div>
        </HangingNotch>
        <h3>Know what it costs</h3>
        <p>Daily spend and tokens for all three agents over the last 30 days, worked out from the logs already on your Mac.</p>
      </article>
    </div>
  </div>
</section>

<style>
  section {
    padding-top: 176px;
  }

  h3 {
    margin: 26px 0 6px;
  }

  article p {
    max-width: 24em;
  }

  article > p {
    color: var(--ink-soft);
  }

  /* The top edge of a very wide screen, with three notches hanging off it. */
  .edge {
    margin-top: 48px;
    background: linear-gradient(#000 0 28px, transparent 28px);
  }

  .notches {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    grid-template-rows: auto auto auto;
    column-gap: 28px;
    /* A pixel under the edge, so no seam shows between the two blacks. */
    padding-top: 27px;
  }

  article {
    display: grid;
    grid-row: span 3;
    grid-template-rows: subgrid;
  }

  .permission {
    padding: 0 12px 14px;
    border-radius: 24px;
    /* The ring goes inside, because the notch's shape cuts off anything outside it. */
    --focus-gap: -8px;
  }

  .island {
    display: grid;
    place-items: end center;
    height: 72px;
    padding-bottom: 2px;
  }

  .thanks {
    display: grid;
    place-items: center;
    height: 156px;
    margin: 0;
    padding: 0 24px;
    font: 500 14px/20px var(--font-system);
    text-align: center;
  }

  .limit {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 18px 20px 20px;
  }

  .limit p {
    color: var(--app-text-secondary);
    font: 400 12px/16px var(--font-system);
    white-space: nowrap;
  }

  .limit strong {
    display: block;
    color: var(--app-text);
    font: 600 14px/18px var(--font-system);
    font-variant-numeric: tabular-nums;
  }

  .costs {
    padding: 14px 16px 18px;
  }

  dl {
    display: flex;
    justify-content: space-between;
    margin: 0 0 14px;
  }

  dt,
  dd {
    margin: 0;
    font: 400 11px/14px var(--font-system);
  }

  dt {
    color: var(--app-text-secondary);
  }

  dd {
    font-weight: 600;
    font-size: 16px;
    line-height: 21px;
    font-variant-numeric: tabular-nums;
  }

  @media (width < 1000px) {
    .notches {
      grid-template-columns: minmax(0, 440px);
      grid-template-rows: none;
      justify-content: center;
      row-gap: 56px;
    }

    article {
      display: block;
      grid-row: auto;
    }

    /* Each one brings its own piece of screen edge once they stack. */
    article + article {
      padding-top: 12px;
      background: linear-gradient(#000 0 12px, transparent 12px);
    }
  }

  @media (width < 700px) {
    section { padding-top: 112px; }
    .edge { margin-top: 36px; }
  }
</style>
