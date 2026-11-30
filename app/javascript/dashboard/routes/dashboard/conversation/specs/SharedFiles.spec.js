import { shallowMount, flushPromises } from '@vue/test-utils';
import { ref } from 'vue';
import SharedFiles from '../SharedFiles.vue';

const { dispatch, getters } = vi.hoisted(() => ({
  dispatch: vi.fn(),
  getters: {},
}));

vi.mock('dashboard/composables/store', () => ({
  useMapGetter: name => getters[name],
  useStore: () => ({ dispatch }),
}));

vi.mock('vue-i18n', () => ({
  useI18n: () => ({ t: key => key }),
}));

describe('SharedFiles', () => {
  beforeEach(() => {
    dispatch.mockReset();
    getters.getSelectedChat = ref({});
    getters.getSelectedChatAttachments = ref([]);
    getters.getSelectedChatAttachmentsLoaded = ref(false);
  });

  it('loads files for the selected conversation while the section is mounted', async () => {
    getters.getSelectedChat.value = { id: 12 };
    expect(dispatch).not.toHaveBeenCalled();

    const section = shallowMount(SharedFiles);
    expect(dispatch).toHaveBeenNthCalledWith(1, 'fetchAllAttachments', 12);

    getters.getSelectedChat.value = { id: 15 };
    await flushPromises();
    expect(dispatch).toHaveBeenNthCalledWith(2, 'fetchAllAttachments', 15);

    section.unmount();
    getters.getSelectedChat.value = { id: 16 };
    await flushPromises();
    expect(dispatch).toHaveBeenCalledTimes(2);
  });

  it('waits for a conversation when mounted without a selection', () => {
    const section = shallowMount(SharedFiles);
    expect(dispatch).not.toHaveBeenCalled();
    section.unmount();
  });
});
