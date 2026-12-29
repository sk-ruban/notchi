<!-- The glow Notchi launches with, from LaunchIridescentGlow.swift. Fills the element it's in, and goes behind the shape it lights up. -->
<span class="glow squircle" aria-hidden="true"><span class="halo"></span><span class="edge"></span></span>

<style>
  .glow {
    position: absolute;
    inset: 0;
    z-index: -1;
    pointer-events: none;
    animation: bloom 1s ease-out;
  }

  .halo,
  .edge,
  .glow::after {
    position: absolute;
    inset: calc(-1 * var(--reach, 0px));
    border-radius: inherit;
    corner-shape: inherit;
  }

  .halo,
  .edge {
    overflow: hidden;
    filter: blur(var(--blur));
  }

  .glow::after {
    content: '';
    box-shadow: 0 0 1px 1px rgb(255 255 255 / 0.5);
  }

  .halo {
    --reach: 9px;
    --blur: 12px;
    opacity: 0.7;
  }

  .edge {
    --reach: 4px;
    --blur: 4px;
    opacity: 0.86;
  }

  /* Turned as a whole, not by redrawing the gradient, so the page never repaints while it plays. */
  .halo::before,
  .edge::before {
    content: '';
    position: absolute;
    top: 50%;
    left: 50%;
    width: 110%;
    aspect-ratio: 1;
    background: conic-gradient(
      rgb(189 130 255),
      rgb(255 173 235) 18%,
      rgb(255 199 148) 34%,
      rgb(115 224 255) 52%,
      rgb(145 161 255) 70%,
      rgb(240 163 255) 86%,
      rgb(189 130 255)
    );
    translate: -50% -50%;
    animation: turn 6s linear infinite;
  }

  @keyframes turn {
    to { rotate: 1turn; }
  }

  @keyframes bloom {
    from { opacity: 0; }
  }

  @media (prefers-reduced-motion: reduce) {
    .glow, .halo::before, .edge::before { animation: none; }
  }
</style>
