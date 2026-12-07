import { shallowMount, flushPromises } from '@vue/test-utils';
import { ref } from 'vue';
import { createStore } from 'vuex';
import ConversationApi from 'dashboard/api/conversations';
import { CONTACT_CONVERSATION_NAVIGATION } from 'dashboard/composables/useContactConversationNavigation';
import { INBOX_TYPES } from 'dashboard/helper/inbox';
import { BUS_EVENTS } from 'shared/constants/busEvents';
import { emitter } from 'shared/helpers/mitt';
import MessagesView from '../MessagesView.vue';

vi.mock('dashboard/api/conversations', () => ({
  default: { getCampaignHistory: vi.fn() },
}));
vi.mock('dashboard/composables/useConfig', () => ({
  useConfig: () => ({ isEnterprise: true }),
}));
vi.mock('dashboard/composables/useAccount', () => ({
  useAccount: () => ({ isCloudFeatureEnabled: () => true }),
}));

const timeline = {
  props: ['messages', 'campaignHistory'],
  template: `
    <ol>
      <li v-for="message in messages" :key="message.id" :id="'message' + message.id" :data-message-id="message.id" />
      <li v-for="campaign in campaignHistory" :key="'campaign' + campaign.id" :id="'campaign-recipient-' + campaign.id" />
    </ol>
  `,
};

const chat = (id, messageId) => ({
  id,
  inbox_id: 1,
  can_reply: true,
  dataFetched: true,
  meta: { channel: INBOX_TYPES.WHATSAPP, sender: { id } },
  messages: [{ id: messageId, created_at: 100, source_id: 'represented' }],
});

const campaignPage = (payload = []) => ({
  data: { payload, meta: { next_before: null, first_message_id: 10 } },
});

const mountThread = ({
  messageId,
  fetchPreviousMessages = vi.fn(),
  allLoaded = true,
} = {}) => {
  const store = createStore({
    state: { chat: chat(1, 10) },
    getters: {
      getSelectedChat: state => state.chat,
      getCurrentUserID: () => 1,
      getAllMessagesLoaded: () => allLoaded,
      'globalConfig/isMetaMessageSendingDisabled': () => false,
      'inboxes/getInbox': () => () => ({ channel_type: INBOX_TYPES.WHATSAPP }),
      'inboxes/getInstagramInboxByInstagramId': () => () => null,
      'conversationTypingStatus/getUserList': () => () => [],
    },
    actions: { fetchPreviousMessages, markMessagesRead: vi.fn() },
    mutations: {
      selectChat(state, conversation) {
        state.chat = conversation;
      },
    },
  });
  const wrapper = shallowMount(MessagesView, {
    attachTo: document.body,
    global: {
      plugins: [store],
      mocks: { $route: { query: { messageId } }, $t: key => key },
      stubs: { MessageList: timeline },
      provide: {
        [CONTACT_CONVERSATION_NAVIGATION]: {
          olderConversation: ref(null),
          newerConversation: ref(null),
          isReadingHistory: ref(false),
          latestConversation: ref(null),
          leaveReadingMode: vi.fn(),
        },
      },
    },
  });
  return { wrapper, store };
};

describe('MessagesView with WhatsApp campaigns', () => {
  let wrapper;

  afterEach(() => {
    wrapper?.unmount();
    vi.resetAllMocks();
  });

  it('renders the deep-linked message before campaigns and retains its offset when campaigns arrive', async () => {
    let finishCampaigns;
    ConversationApi.getCampaignHistory.mockImplementationOnce(
      () =>
        new Promise(resolve => {
          finishCampaigns = resolve;
        })
    );
    ({ wrapper } = mountThread({ messageId: 10 }));
    const anchor = wrapper.get('#message10').element;
    const panel = wrapper.get('.conversation-panel').element;
    anchor.scrollIntoView = vi.fn();
    vi.spyOn(anchor, 'getBoundingClientRect').mockImplementation(() => ({
      top: panel.querySelector('#campaign-recipient-12') ? 50 : 30,
    }));

    emitter.emit(BUS_EVENTS.SCROLL_TO_MESSAGE, { messageId: 10 });
    await flushPromises();
    expect(anchor.scrollIntoView).toHaveBeenCalledTimes(1);

    panel.scrollTop = 100;
    finishCampaigns(
      campaignPage([
        { id: 11, sent_at: 95, source_id: 'represented' },
        { id: 12, sent_at: 95, source_id: 'campaign' },
      ])
    );
    await flushPromises();

    expect(wrapper.find('#campaign-recipient-11').exists()).toBe(false);
    expect(wrapper.find('#campaign-recipient-12').exists()).toBe(true);
    expect(anchor.scrollIntoView).toHaveBeenCalledTimes(1);
    expect(panel.scrollTop).toBe(120);
  });

  it('does not scroll the new conversation when an earlier page from the previous chat finishes', async () => {
    let finishPage;
    const fetchPreviousMessages = vi.fn(
      () =>
        new Promise(resolve => {
          finishPage = resolve;
        })
    );
    ConversationApi.getCampaignHistory.mockResolvedValue(campaignPage());
    const mounted = mountThread({ fetchPreviousMessages, allLoaded: false });
    ({ wrapper } = mounted);
    await flushPromises();
    const panel = wrapper.get('.conversation-panel').element;
    panel.scrollTop = 55;
    const pending = wrapper.vm.fetchPreviousMessages();

    mounted.store.commit('selectChat', chat(2, 20));
    await flushPromises();
    panel.scrollTop = 100;
    finishPage();
    await pending;

    expect(wrapper.find('#message20').exists()).toBe(true);
    expect(panel.scrollTop).toBe(100);
  });
});
