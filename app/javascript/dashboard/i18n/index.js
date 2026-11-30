import { watch } from 'vue';
import { createI18n } from 'vue-i18n';

// One line per dashboard locale enabled in config/initializers/languages.rb.
// A locale enabled there but missing here renders in English until its line is added.
const localeFiles = import.meta.glob(
  [
    './locale/ar/*.json',
    './locale/bg/*.json',
    './locale/ca/*.json',
    './locale/cs/*.json',
    './locale/da/*.json',
    './locale/de/*.json',
    './locale/el/*.json',
    './locale/es/*.json',
    './locale/et/*.json',
    './locale/fa/*.json',
    './locale/fi/*.json',
    './locale/fr/*.json',
    './locale/he/*.json',
    './locale/hr/*.json',
    './locale/hu/*.json',
    './locale/id/*.json',
    './locale/is/*.json',
    './locale/it/*.json',
    './locale/ja/*.json',
    './locale/ko/*.json',
    './locale/lt/*.json',
    './locale/lv/*.json',
    './locale/ml/*.json',
    './locale/nl/*.json',
    './locale/no/*.json',
    './locale/pl/*.json',
    './locale/pt/*.json',
    './locale/pt_BR/*.json',
    './locale/ro/*.json',
    './locale/ru/*.json',
    './locale/sk/*.json',
    './locale/sl/*.json',
    './locale/sr/*.json',
    './locale/sv/*.json',
    './locale/ta/*.json',
    './locale/th/*.json',
    './locale/tr/*.json',
    './locale/uk/*.json',
    './locale/uz/*.json',
    './locale/vi/*.json',
    './locale/zh_CN/*.json',
    './locale/zh_TW/*.json',
  ],
  { import: 'default' }
);

// Keep the English fallback available when a requested locale has not loaded.
const englishFiles = import.meta.glob('./locale/en/*.json', {
  eager: true,
  import: 'default',
});
const messages = { en: Object.assign({}, ...Object.values(englishFiles)) };

const loadersByLocale = {};
Object.entries(localeFiles).forEach(([path, load]) => {
  const locale = path.split('/')[2];
  (loadersByLocale[locale] ??= []).push(load);
});

export const dashboardLocales = ['en', ...Object.keys(loadersByLocale)];

export async function loadDashboardLocale(locale) {
  if (locale === 'en') return messages.en;
  const loaders = loadersByLocale[locale];
  if (!Array.isArray(loaders)) return undefined;

  const parts = await Promise.all(loaders.map(load => load()));
  return Object.assign({}, ...parts);
}

export function createDashboardI18n(locale = 'en') {
  const i18n = createI18n({
    legacy: false,
    locale,
    fallbackLocale: 'en',
    messages,
  });

  watch(
    i18n.global.locale,
    async language => {
      if (i18n.global.availableLocales.includes(language)) return;
      try {
        const catalog = await loadDashboardLocale(language);
        if (catalog) i18n.global.setLocaleMessage(language, catalog);
      } catch (error) {
        // English remains available during a failed chunk download.
        console.warn('Dashboard translations could not be loaded', error);
      }
    },
    { immediate: true }
  );

  return i18n;
}

export default messages;
