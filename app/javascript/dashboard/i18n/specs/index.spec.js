import languagesConfig from '../../../../../config/initializers/languages.rb?raw';
import messages, {
  createDashboardI18n,
  dashboardLocales,
  loadDashboardLocale,
} from '../index';

const localeFiles = import.meta.glob('../locale/*/*.json', {
  eager: true,
  import: 'default',
});

describe('dashboard i18n', () => {
  it('bundles exactly the locales enabled in the backend', () => {
    const enabledLocales = Array.from(
      languagesConfig.matchAll(/iso_639_1_code: '([^']+)', enabled: true/g),
      match => match[1]
    );

    expect([...dashboardLocales].sort()).toEqual(enabledLocales.sort());
  });

  it('merges every file of a supported locale without overwriting a key', async () => {
    const catalogs = Object.fromEntries(
      await Promise.all(
        dashboardLocales.map(async locale => [
          locale,
          await loadDashboardLocale(locale),
        ])
      )
    );
    Object.entries(localeFiles).forEach(([path, translations]) => {
      const locale = path.split('/')[2];
      if (!catalogs[locale]) return;

      Object.entries(translations).forEach(([key, value]) => {
        expect(catalogs[locale][key], `${path} ${key}`).toEqual(value);
      });
    });
  });

  it('loads only English at startup and loads another catalog when selected', async () => {
    expect(Object.keys(messages)).toEqual(['en']);
    const i18n = createDashboardI18n();
    expect(i18n.global.availableLocales).toEqual(['en']);

    i18n.global.locale.value = 'es';
    await vi.waitFor(() =>
      expect(i18n.global.availableLocales).toEqual(['en', 'es'])
    );
    expect(i18n.global.getLocaleMessage('es')).toHaveProperty('CHAT_LIST');
    i18n.dispose();
  });
});
