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
    sendWhatsappHistoryReply: vi.fn(),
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

const page = (payload, hasMore = false, reply = null, replyStates = []) => ({
  data: {
    payload,
    meta: { has_more: hasMore, reply, reply_states: replyStates },
  },
});

describe('WhatsappHistory', () => {
  let wrapper;

  beforeEach(() => {
    vi.clearAllMocks();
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
      wrapper.find('[data-testid="whatsapp-history-reply"]').exists()
    ).toBe(false);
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

  it('lets a writer retry the same intent and refreshes from the previous history cursor', async () => {
    ConversationApi.getWhatsappHistory
      .mockResolvedValueOnce(page([message(8)], false, { can_send: true }))
      .mockResolvedValueOnce(
        page([message(9), message(10)], false, { can_send: true }, [
          { id: 10, state: 'accepted' },
        ])
      );
    let rejectSend;
    ConversationApi.sendWhatsappHistoryReply
      .mockImplementationOnce(
        () =>
          new Promise((_resolve, reject) => {
            rejectSend = reject;
          })
      )
      .mockResolvedValueOnce({ data: { id: 10, state: 'queued' } });
    wrapper = mount(WhatsappHistory, {
      props: { conversationId: 31 },
      global: { plugins: [localizedHistory()] },
    });
    await flushPromises();

    const form = wrapper.get('[data-testid="whatsapp-history-reply"]');
    const draft = form.get('textarea');
    expect(draft.attributes('aria-label')).toBe('Responder');
    expect(form.get('[data-testid="whatsapp-history-send"]').text()).toBe(
      'Enviar'
    );
    await draft.setValue('New message');
    await form.trigger('submit');
    await form.trigger('submit');
    expect(ConversationApi.sendWhatsappHistoryReply).toHaveBeenCalledTimes(1);

    rejectSend(new Error('connection lost'));
    await flushPromises();
    expect(draft.attributes('readonly')).toBeDefined();
    await form.trigger('submit');
    await flushPromises();

    const [first, retry] = ConversationApi.sendWhatsappHistoryReply.mock.calls;
    expect(first).toEqual([
      31,
      { request_id: expect.any(String), content: 'New message' },
    ]);
    expect(retry).toEqual(first);
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[1].slice(0, 2)
    ).toEqual([31, { after: 8, reply_ids: [10] }]);
    expect(wrapper.findAll('[data-message-id]')).toHaveLength(3);
    expect(form.get('[role="status"]').text()).toBe(
      'WhatsApp accepted the reply'
    );
    expect(draft.element.value).toBe('');
  });

  it('keeps the conversation visible when the writer is outside the messaging window', async () => {
    ConversationApi.getWhatsappHistory.mockResolvedValueOnce(
      page([message(8)], false, { can_send: false })
    );
    wrapper = mount(WhatsappHistory, {
      props: { conversationId: 31 },
      global: { plugins: [localizedHistory()] },
    });
    await flushPromises();

    expect(wrapper.get('[data-message-id]').text()).toContain('Message 8');
    expect(wrapper.find('textarea').exists()).toBe(false);
    expect(ConversationApi.sendWhatsappHistoryReply).not.toHaveBeenCalled();
  });

  it('restores per-message delivery states after reopening history and refreshes pending replies together', async () => {
    ConversationApi.getWhatsappHistory
      .mockResolvedValueOnce(
        page([
          { ...message(8), reply_state: 'unconfirmed' },
          { ...message(9), reply_state: 'queued' },
          { ...message(10), reply_state: 'queued' },
        ])
      )
      .mockResolvedValueOnce(
        page([], false, null, [
          { id: 9, state: 'failed' },
          { id: 10, state: 'accepted' },
        ])
      );
    wrapper = mount(WhatsappHistory, {
      props: { conversationId: 31 },
      global: { plugins: [localizedHistory()] },
    });
    await flushPromises();
    expect(wrapper.get('[data-message-id="8"]').text()).toContain(
      'WhatsApp has not confirmed the reply'
    );

    await vi.advanceTimersByTimeAsync(5000);
    expect(
      ConversationApi.getWhatsappHistory.mock.calls[1].slice(0, 2)
    ).toEqual([31, { after: 10, reply_ids: [9, 10] }]);
    expect(wrapper.get('[data-message-id="9"]').text()).toContain(
      'WhatsApp could not send the reply'
    );
    expect(wrapper.get('[data-message-id="10"]').text()).not.toContain(
      'Reply queued'
    );
  });
});
