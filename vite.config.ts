import { defineConfig } from 'vite';
import ruby from 'vite-plugin-ruby';
import vue from '@vitejs/plugin-vue';
import { aliases, vueOptions } from './vite.shared';
import yaml from '@rollup/plugin-yaml';

export default defineConfig({
  plugins: [ruby(), vue(vueOptions), yaml()],
  css: {
    preprocessorOptions: {
      scss: {
        api: 'modern-compiler',
      },
    },
  },
  resolve: { alias: aliases },
  build: {
    rollupOptions: {
      output: {
        manualChunks(id) {
          // Group the lazy catalogs so selecting a language makes one request.
          const locale = id.match(
            /\/dashboard\/i18n\/locale\/([^/]+)\/[^/]+\.json$/
          )?.[1];
          if (locale && locale !== 'en') return `dashboard-locale-${locale}`;
          return undefined;
        },
      },
    },
  },
});
