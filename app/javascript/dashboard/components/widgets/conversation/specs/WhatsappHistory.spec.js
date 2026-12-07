import { mount, shallowMount, flushPromises } from '@vue/test-utils';
import { createI18n } from 'vue-i18n';
import { createStore } from 'vuex';
import ConversationApi from 'dashboard/api/inbox/conversation';
import spanishAgents from 'dashboard/i18n/locale/es/agentMgmt.json';
import spanishChatList from 'dashboard/i18n/locale/es/chatlist.json';
import spanishComponents from 'dashboard/i18n/locale/es/components.json';
import spanishContacts from 'dashboard/i18n/locale/es/contact.json';
import spanishConversation from 'dashboard/i18n/locale/es/conversation.json';
import spanishIntegrations from 'dashboard/i18n/locale/es/integrations.json';
import spanishReports from 'dashboard/i18n/locale/es/report.json';
import spanishSettings from 'dashboard/i18n/locale/es/settings.json';
import englishConversation from 'dashboard/i18n/locale/en/conversation.json';
import ConversationBox from '../ConversationBox.vue';
import WhatsappHistory from '../WhatsappHistory.vue';

vi.mock('dashboard/api/inbox/conversation', () => ({
  default: {
    getWhatsappHistory: vi.fn(),
    whatsappHistoryAttachmentUrl: (conversationId, attachmentId) =>
      `/api/v1/accounts/7/conversations/${conversationId}/whatsapp_history/attachments/${attachmentId}`,
  },
}));

const localizedHistory = () =>
  createI18n({
    legacy: false,
    locale: 'es',
    fallbackLocale: 'en',
    missingWarn: false,
    fallbackWarn: false,
    messages: {
      es: {
        ...spanishAgents,
        ...spanishChatList,
        ...spanishComponents,
        ...spanishContacts,
        ...spanishConversation,
        ...spanishIntegrations,
        ...spanishReports,
        ...spanishSettings,
      },
      en: englishConversation,
    },
  });

const message = (id, attachments = []) => ({
  id,
  direction: 'incoming',
  sender: 'contact',
  content: `Message ${id}`,
  created_at: '2024-08-05T10:00:00Z',
  attachments,
});

const page = (payload, hasMore = false) => ({
  data: { payload, meta: { has_more: hasMore } },
});

describe('WhatsappHistory', () => {
  let wrapper;

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval'] });
    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');
  });

  afterEach(() => {
    wrapper?.unmount();
    vi.restoreAllMocks();
    vi.useRealTimers();
  });

  it('loads previous messages and refreshes the current chat without duplicating IDs', async () => {
    const audio = { id: 41, file_type: 'audio', filename: 'audio.ogg' };
    ConversationApi.getWhatsappHistory
      .mockResolvedValueOnce(page([message(8), message(10, [audio])], true))
      .mockResolvedValueOnce(page([message(7), message(8)]))
      .mockResolvedValueOnce(
        page(
          Array.from({ length: 25 }, (_, index) => message(index + 11)),
          true
        )
      )
      .mockResolvedValueOnce(page([message(35), message(36)]));
    wrapper = mount(WhatsappHistory, {
      props: { conversationId: 31 },
      global: {
        plugins: [localizedHistory()],
      },
    });

    await flushPromises();
    expect(wrapper.text()).toContain('Cargar más');
    expect(wrapper.text()).toContain('Contacto');
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[0].slice(0, 2)
    ).toEqual([31, {}]);
    expect(wrapper.get('audio').attributes('src')).toBe(
      '/api/v1/accounts/7/conversations/31/whatsapp_history/attachments/41'
    );

    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[1].slice(0, 2)
    ).toEqual([31, { before: 8 }]);

    await vi.advanceTimersByTimeAsync(5000);
    await flushPromises();
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[2].slice(0, 2)
    ).toEqual([31, { after: 10 }]);
    await vi.advanceTimersByTimeAsync(5000);
    await flushPromises();
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[3].slice(0, 2)
    ).toEqual([31, { after: 35 }]);
    expect(
      wrapper
        .findAll('[data-message-id]')
        .map(row => Number(row.attributes('data-message-id')))
    ).toEqual([
      7,
      8,
      10,
      ...Array.from({ length: 26 }, (_, index) => index + 11),
    ]);

    vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden');
    document.dispatchEvent(new Event('visibilitychange'));
    await vi.advanceTimersByTimeAsync(20000);
    expect(ConversationApi.getWhatsappHistory).toHaveBeenCalledTimes(4);
  });

  it('shows the projection by default and switches to the local history when selected', async () => {
    const chat = { id: 31, account_id: 7, whatsapp_history_available: true };
    const setActiveChat = vi.fn();
    const store = createStore({
      getters: {
        getSelectedChat: () => chat,
        'dashboardApps/getRecords': () => [],
      },
      actions: {
        setActiveChat,
        'conversationLabels/get': vi.fn(),
        'dashboardApps/get': vi.fn(),
      },
    });
    wrapper = shallowMount(ConversationBox, {
      global: {
        plugins: [store, localizedHistory()],
        mocks: { $route: { query: {} } },
      },
    });

    expect(wrapper.get('[data-testid="whatsapp-current-history"]').text()).toBe(
      'WhatsApp'
    );
    expect(wrapper.findComponent(WhatsappHistory).exists()).toBe(true);

    const localHistory = wrapper.get('[data-testid="whatsapp-local-history"]');
    expect(localHistory.text()).toBe('Historial');
    await localHistory.trigger('click');
    expect(wrapper.findComponent(WhatsappHistory).exists()).toBe(false);
    expect(setActiveChat).toHaveBeenCalledWith(
      expect.any(Object),
      expect.objectContaining({ data: chat, loadLocalHistory: true })
    );
  });
});
