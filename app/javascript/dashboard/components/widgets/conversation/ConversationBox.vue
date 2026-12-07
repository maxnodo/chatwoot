<script>
import { mapGetters } from 'vuex';
import { BUS_EVENTS } from 'shared/constants/busEvents';
import { emitter } from 'shared/helpers/mitt';
import ConversationHeader from './ConversationHeader.vue';
// NODO PATCH 7: banner de mensajes programados arriba del thread.
import ScheduledMessagesBanner from './ScheduledMessagesBanner.vue';
import DashboardAppFrame from '../DashboardApp/Frame.vue';
import EmptyState from './EmptyState/EmptyState.vue';
import MessagesView from './MessagesView.vue';
import WhatsappHistory from './WhatsappHistory.vue';

export default {
  components: {
    ConversationHeader,
    DashboardAppFrame,
    EmptyState,
    MessagesView,
    WhatsappHistory,
    // NODO PATCH 7
    ScheduledMessagesBanner,
  },
  props: {
    inboxId: {
      type: [Number, String],
      default: '',
      required: false,
    },
    isInboxView: {
      type: Boolean,
      default: false,
    },
    isContactPanelOpen: {
      type: Boolean,
      default: true,
    },
    isOnExpandedLayout: {
      type: Boolean,
      default: true,
    },
  },
  data() {
    return {
      activeIndex: 0,
      showLocalWhatsappHistory: Boolean(this.$route?.query.messageId),
    };
  },
  computed: {
    ...mapGetters({
      currentChat: 'getSelectedChat',
      dashboardApps: 'dashboardApps/getRecords',
    }),
    dashboardAppTabs() {
      return [
        {
          key: 'messages',
          index: 0,
          name: this.$t('CONVERSATION.DASHBOARD_APP_TAB_MESSAGES'),
        },
        ...this.dashboardApps.map((dashboardApp, index) => ({
          key: `dashboard-${dashboardApp.id}`,
          index: index + 1,
          name: dashboardApp.title,
        })),
      ];
    },
    showContactPanel() {
      return this.isContactPanelOpen && this.currentChat.id;
    },
    whatsappHistoryAvailable() {
      return this.currentChat.whatsapp_history_available === true;
    },
    conversationKey() {
      return `${this.currentChat.account_id}:${this.currentChat.id}`;
    },
  },
  watch: {
    'currentChat.inbox_id': {
      immediate: true,
      handler() {
        if (this.currentChat.inbox_id && this.currentChat.id) {
          this.$store.dispatch('inboxAssignableAgents/fetch', {
            inboxIds: [this.currentChat.inbox_id],
            includeAIAssignees: true,
          });
        }
      },
    },
    conversationKey() {
      this.fetchLabels();
      this.activeIndex = 0;
      this.showLocalWhatsappHistory = Boolean(this.$route?.query.messageId);
    },
  },
  mounted() {
    this.fetchLabels();
    this.$store.dispatch('dashboardApps/get');
  },
  methods: {
    async openLocalWhatsappHistory() {
      if (this.showLocalWhatsappHistory) return;

      this.showLocalWhatsappHistory = true;
      const { conversationKey, currentChat } = this;
      const messageId = this.$route?.query.messageId;
      await this.$store.dispatch('setActiveChat', {
        data: currentChat,
        after: messageId,
        loadLocalHistory: true,
      });
      if (
        this.showLocalWhatsappHistory &&
        this.conversationKey === conversationKey
      ) {
        emitter.emit(BUS_EVENTS.SCROLL_TO_MESSAGE, { messageId });
      }
    },
    fetchLabels() {
      if (!this.currentChat.id) {
        return;
      }
      this.$store.dispatch('conversationLabels/get', this.currentChat.id);
    },
    onDashboardAppTabChange(index) {
      this.activeIndex = index;
    },
  },
};
</script>

<template>
  <div
    class="conversation-details-wrap flex flex-col min-w-0 w-full bg-n-surface-1 relative"
    :class="{
      'border-l rtl:border-l-0 rtl:border-r border-n-weak': !isOnExpandedLayout,
    }"
  >
    <ConversationHeader
      v-if="currentChat.id"
      :chat="currentChat"
      :show-back-button="isOnExpandedLayout && !isInboxView"
      :class="{
        'border-b border-b-n-weak !pt-2': !dashboardApps.length,
      }"
    />
    <!-- NODO PATCH 7: banner de mensajes programados (solo se muestra si hay alguno) -->
    <ScheduledMessagesBanner
      v-if="currentChat.id"
      :conversation-id="currentChat.id"
    />
    <woot-tabs
      v-if="dashboardApps.length && currentChat.id"
      :index="activeIndex"
      class="h-10"
      @change="onDashboardAppTabChange"
    >
      <woot-tabs-item
        v-for="tab in dashboardAppTabs"
        :key="tab.key"
        :index="tab.index"
        :name="tab.name"
        :show-badge="false"
        is-compact
      />
    </woot-tabs>
    <div v-show="!activeIndex" class="flex h-full min-h-0 m-0">
      <div
        v-if="whatsappHistoryAvailable"
        class="flex min-h-0 min-w-0 flex-1 flex-col"
      >
        <div class="flex shrink-0 gap-4 border-b border-n-weak px-4 py-2">
          <button
            type="button"
            data-testid="whatsapp-current-history"
            class="rounded-md px-2 py-1 text-sm font-medium text-n-slate-12 hover:bg-n-alpha-2"
            :class="{ 'bg-n-alpha-2': !showLocalWhatsappHistory }"
            :aria-pressed="!showLocalWhatsappHistory"
            @click="showLocalWhatsappHistory = false"
          >
            {{ $t('SIDEBAR.WHATSAPP') }}
          </button>
          <button
            type="button"
            data-testid="whatsapp-local-history"
            class="rounded-md px-2 py-1 text-sm font-medium text-n-slate-12 hover:bg-n-alpha-2"
            :class="{ 'bg-n-alpha-2': showLocalWhatsappHistory }"
            :aria-pressed="showLocalWhatsappHistory"
            @click="openLocalWhatsappHistory"
          >
            {{ $t('CONTACTS_LAYOUT.SIDEBAR.TABS.HISTORY') }}
          </button>
        </div>
        <MessagesView
          v-if="showLocalWhatsappHistory"
          :inbox-id="inboxId"
          :is-inbox-view="isInboxView"
        />
        <WhatsappHistory
          v-else-if="!activeIndex"
          :key="conversationKey"
          :conversation-id="currentChat.id"
        />
      </div>
      <MessagesView
        v-else-if="currentChat.id"
        :inbox-id="inboxId"
        :is-inbox-view="isInboxView"
      />
      <EmptyState
        v-if="!currentChat.id && !isInboxView"
        :is-on-expanded-layout="isOnExpandedLayout"
      />
      <slot />
    </div>
    <DashboardAppFrame
      v-for="(dashboardApp, index) in dashboardApps"
      v-show="activeIndex - 1 === index"
      :key="currentChat.id + '-' + dashboardApp.id"
      :is-visible="activeIndex - 1 === index"
      :config="dashboardApps[index].content"
      :position="index"
      :current-chat="currentChat"
    />
  </div>
</template>
