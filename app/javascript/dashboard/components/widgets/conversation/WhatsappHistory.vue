<script setup>
import { computed, nextTick, ref, watch } from 'vue';
import {
  useDocumentVisibility,
  useEventListener,
  useIntervalFn,
} from '@vueuse/core';
import { useI18n } from 'vue-i18n';
import ConversationApi from 'dashboard/api/inbox/conversation';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';

const props = defineProps({
  conversationId: { type: [Number, String], required: true },
});

const { locale, t } = useI18n();
const { run, isPending } = useAbortableRequest();
const visibility = useDocumentVisibility();
const panel = ref(null);
const messages = ref([]);
const hasOlder = ref(false);
const loaded = ref(false);
const failedMode = ref(null);
const dateFormat = computed(
  () =>
    new Intl.DateTimeFormat(locale.value, {
      dateStyle: 'short',
      timeStyle: 'short',
    })
);
const senderLabels = computed(() => ({
  contact: t('CONVERSATION.SIDEBAR.CONTACT'),
  agent: t('AGENT_MGMT.AGENT_TYPES.AGENT'),
  assistant: t('CAPTAIN.PLAYGROUND.ASSISTANT'),
  business: t('SUMMARY_REPORTS.TEAM'),
}));

const load = async mode => {
  if (visibility.value !== 'visible' || isPending.value) return;

  const before = mode === 'older' ? messages.value[0]?.id : null;
  const after = mode === 'newer' ? messages.value.at(-1)?.id : null;
  const params = {};
  if (before) params.before = before;
  if (after) params.after = after;
  failedMode.value = null;

  try {
    await run(async signal => {
      const { data } = await ConversationApi.getWhatsappHistory(
        props.conversationId,
        params,
        { signal }
      );
      if (signal.aborted) return;

      const element = panel.value;
      const previousHeight = element.scrollHeight;
      const previousTop = element.scrollTop;
      const atEnd = previousHeight - previousTop - element.clientHeight < 24;
      const merged = new Map(
        messages.value.map(message => [message.id, message])
      );
      data.payload.forEach(message => merged.set(message.id, message));
      messages.value = [...merged.values()].sort((a, b) => a.id - b.id);
      if (!after) hasOlder.value = data.meta.has_more;
      loaded.value = true;

      await nextTick();
      if (signal.aborted || element !== panel.value) return;
      if (before) {
        element.scrollTop = previousTop + element.scrollHeight - previousHeight;
      } else if (!after || atEnd) {
        element.scrollTop = element.scrollHeight;
      }
    });
  } catch (error) {
    if ([401, 403, 404].includes(error.response?.status)) {
      messages.value = [];
      hasOlder.value = false;
    }
    failedMode.value = mode;
  }
};

const refresh = () => load(messages.value.length ? 'newer' : 'latest');
const { pause, resume } = useIntervalFn(refresh, 5000, { immediate: false });

watch(
  visibility,
  state => {
    if (state === 'visible') {
      refresh();
      resume();
    } else {
      pause();
    }
  },
  { immediate: true }
);
useEventListener(window, 'focus', refresh);
</script>

<template>
  <section
    ref="panel"
    data-testid="whatsapp-history-panel"
    :aria-label="t('CONVERSATION.WHATSAPP_HISTORY.READ_ONLY')"
    class="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto p-4"
  >
    <p class="text-center text-xs text-n-slate-11">
      {{ t('CONVERSATION.WHATSAPP_HISTORY.READ_ONLY') }}
    </p>
    <button
      v-if="hasOlder"
      type="button"
      class="self-center rounded-md px-3 py-1 text-sm text-n-slate-12 hover:bg-n-alpha-2"
      :disabled="isPending"
      @click="load('older')"
    >
      {{ t('CONTACTS_LAYOUT.LOAD_MORE') }}
    </button>
    <p
      v-if="!loaded && isPending"
      role="status"
      class="text-center text-sm text-n-slate-11"
    >
      {{ t('COMBOBOX.LOADING') }}
    </p>
    <div
      v-if="failedMode"
      role="alert"
      class="flex justify-center gap-2 text-sm text-n-slate-11"
    >
      {{ t('CONVERSATION.WHATSAPP_HISTORY.ERROR') }}
      <button
        type="button"
        class="font-medium underline"
        @click="load(failedMode)"
      >
        {{ t('MONITORS.RETRY') }}
      </button>
    </div>
    <p
      v-else-if="loaded && !messages.length"
      class="text-center text-sm text-n-slate-11"
    >
      {{ t('CHAT_LIST.NO_MESSAGES') }}
    </p>
    <ol class="flex list-none flex-col gap-3">
      <li
        v-for="message in messages"
        :key="message.id"
        :data-message-id="message.id"
        class="w-fit max-w-[85%] rounded-lg px-3 py-2 text-sm text-n-slate-12"
        :class="
          message.direction === 'outgoing'
            ? 'self-end bg-n-brand/10'
            : 'self-start bg-n-alpha-2'
        "
      >
        <div
          class="flex flex-wrap justify-between gap-3 text-xs text-n-slate-11"
        >
          <span>{{ senderLabels[message.sender] }}</span>
          <time :datetime="message.created_at">{{
            dateFormat.format(new Date(message.created_at))
          }}</time>
        </div>
        <p v-if="message.content" class="whitespace-pre-wrap break-words">
          {{ message.content }}
        </p>
        <ul
          v-if="message.attachments.length"
          class="mt-1 flex list-none flex-col gap-1"
        >
          <li v-for="file in message.attachments" :key="file.id">
            <audio
              v-if="file.file_type === 'audio'"
              controls
              preload="none"
              :aria-label="file.filename"
              :src="
                ConversationApi.whatsappHistoryAttachmentUrl(
                  conversationId,
                  file.id
                )
              "
              class="max-w-full"
            />
            <a
              v-else
              :href="
                ConversationApi.whatsappHistoryAttachmentUrl(
                  conversationId,
                  file.id
                )
              "
              :download="file.filename"
              class="break-all underline"
            >
              {{ file.filename }}
            </a>
          </li>
        </ul>
      </li>
    </ol>
  </section>
</template>
