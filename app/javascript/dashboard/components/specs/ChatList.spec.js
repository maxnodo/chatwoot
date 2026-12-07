import { shallowMount, flushPromises } from '@vue/test-utils';
import { ref } from 'vue';
import { createI18n } from 'vue-i18n';
import { createMemoryHistory, createRouter } from 'vue-router';
import { createStore } from 'vuex';
import ChatList from '../ChatList.vue';
import ConversationApi from 'dashboard/api/inbox/conversation';

vi.mock('dashboard/composables/useUISettings', () => ({
  useUISettings: () => ({ uiSettings: ref({}) }),
}));

vi.mock('dashboard/composables/chatlist/useConversationStatsRefetch', () => ({
  useConversationStatsRefetch: vi.fn(),
}));

const view = (status = 'open') => ({
  id: 91,
  name: 'Saved view',
  query: {
    payload: [
      {
        attribute_key: 'status',
        filter_operator: 'equal_to',
        values: [status],
      },
    ],
  },
});

it('retains the saved list when the folder is refreshed with the same query', async () => {
  const reset = vi.fn();
  const sendFilter = vi.spyOn(ConversationApi, 'filter').mockResolvedValue({});
  const store = createStore({
    state: { folder: view() },
    getters: {
      getCurrentAccountId: () => 7,
      getCurrentUser: () => ({
        id: 1,
        name: 'Agent',
        accounts: [{ id: 7, permissions: ['administrator'] }],
      }),
      getFilteredConversations: () => [],
      getChatListLoadingStatus: () => false,
      getAppliedConversationFiltersV2: () => [],
      getConversationSortOptions: () => [],
      'customViews/getConversationCustomViews': state => [state.folder],
      'accounts/getUIFlags': () => ({}),
      'conversationStats/getStats': () => ({}),
      'inboxes/getInbox': () => () => ({}),
      'conversationPage/getCurrentPageFilter': () => () => 0,
      'conversationPage/getHasEndReached': () => () => false,
      'attributes/getAttributesByModel': () => () => [],
      'bulkActions/getSelectedConversationIds': () => [],
    },
    actions: {
      setChatListFilters: vi.fn(),
      setChatStatusFilter: vi.fn(),
      setChatSortFilter: vi.fn(),
      'bulkActions/clearSelectedConversationIds': vi.fn(),
      'conversationPage/reset': vi.fn(),
      emptyAllConversations: reset,
      clearConversationFilters: vi.fn(),
      'scheduledMessages/fetchSummary': vi.fn(),
      'campaigns/get': vi.fn(),
      'customViews/setActiveConversationFolder': vi.fn(),
      fetchFilteredConversations: (_context, request) =>
        ConversationApi.filter(request),
    },
    mutations: {
      refreshFolder(state, folder) {
        state.folder = folder;
      },
    },
  });
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/app/accounts/:accountId/custom_view/:id', component: ChatList },
    ],
  });
  await router.push('/app/accounts/7/custom_view/91');
  const wrapper = shallowMount(ChatList, {
    props: { foldersId: 91 },
    global: {
      plugins: [
        store,
        router,
        createI18n({ legacy: false, missingWarn: false }),
      ],
    },
  });

  await flushPromises();
  expect(sendFilter).toHaveBeenCalledTimes(1);
  expect(reset).toHaveBeenCalledTimes(1);

  store.commit('refreshFolder', { ...view(), name: 'Updated view' });
  await flushPromises();
  expect(sendFilter).toHaveBeenCalledTimes(1);
  expect(reset).toHaveBeenCalledTimes(1);

  store.commit('refreshFolder', view('pending'));
  await flushPromises();
  expect(sendFilter).toHaveBeenCalledTimes(2);
  expect(sendFilter).toHaveBeenLastCalledWith(
    expect.objectContaining({ queryData: view('pending').query })
  );
  expect(reset).toHaveBeenCalledTimes(2);
  wrapper.unmount();
  sendFilter.mockRestore();
});
