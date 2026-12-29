import svelte from '@astrojs/svelte';
import { defineConfig } from 'astro/config';

export default defineConfig({
  output: 'static',
  site: 'https://notchi.app',
  integrations: [svelte()],
  vite: {
    // The demo's sprites come from the app's asset catalog, one folder up.
    server: { fs: { allow: ['..'] } },
  },
});
