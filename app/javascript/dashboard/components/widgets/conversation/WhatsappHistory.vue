<script setup>
import { computed, nextTick, ref, watch } from 'vue';
import {
  useDocumentVisibility,
  useEventListener,
  useIntervalFn,
} from '@vueuse/core';
import { useI18n } from 'vue-i18n';
import ConversationApi from 'dashboard/api/inbox/conversation';
import Button from 'dashboard/components-next/button/Button.vue';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';

const props = defineProps({
  conversationId: { type: [Number, String], required: true },
});

const MAX_REPLY_STATES = 25;
const { locale, t } = useI18n();
const { run, isPending } = useAbortableRequest();
const visibility = useDocumentVisibility();
const panel = ref(null);
const messages = ref([]);
const hasOlder = ref(false);
const loaded = ref(false);
const failedMode = ref(null);
const reply = ref(null);
const draft = ref('');
const pendingIntent = ref(null);
const sending = ref(false);
const receipt = ref(null);
const replyError = ref(false);
const canSubmit = computed(
  () => (reply.value?.can_send || pendingIntent.value) && draft.value.trim()
);
const sendLabel = computed(() =>
  pendingIntent.value && !sending.value
    ? t('MONITORS.RETRY')
    : t('CONVERSATION.REPLYBOX.SEND')
);
const replyLabels = computed(() => ({
  queued: t('CONVERSATION.WHATSAPP_HISTORY.REPLY_STATE.queued'),
  accepted: t('CONVERSATION.WHATSAPP_HISTORY.REPLY_STATE.accepted'),
  failed: t('CONVERSATION.WHATSAPP_HISTORY.REPLY_STATE.failed'),
  unconfirmed: t('CONVERSATION.WHATSAPP_HISTORY.REPLY_STATE.unconfirmed'),
}));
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
  const pendingIds = messages.value
    .filter(message => message.reply_state === 'queued')
    .map(message => message.id);
  if (receipt.value?.state === 'queued') pendingIds.push(receipt.value.id);
  if (pendingIds.length) {
    params.reply_ids = [...new Set(pendingIds)].slice(-MAX_REPLY_STATES);
  }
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
      data.meta.reply_states?.forEach(({ id, state }) => {
        const row = merged.get(id);
        if (row) merged.set(id, { ...row, reply_state: state });
        if (receipt.value?.id === id) receipt.value = { id, state };
      });
      messages.value = [...merged.values()].sort((a, b) => a.id - b.id);
      if (!after) hasOlder.value = data.meta.has_more;
      reply.value = data.meta.reply ?? null;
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
      reply.value = null;
    }
    failedMode.value = mode;
  }
};

const refresh = () => load(messages.value.length ? 'newer' : 'latest');
const sendReply = async () => {
  if (!canSubmit.value || sending.value) return;

  sending.value = true;
  replyError.value = false;

  try {
    pendingIntent.value ||= {
      request_id: window.crypto.randomUUID(),
      content: draft.value.trim(),
    };
    const { data } = await ConversationApi.sendWhatsappHistoryReply(
      props.conversationId,
      pendingIntent.value
    );
    receipt.value = data;
    pendingIntent.value = null;
    draft.value = '';
    refresh();
  } catch (error) {
    replyError.value = true;
    const status = error.response?.status;
    if ([401, 403, 404, 409, 422].includes(status)) {
      pendingIntent.value = null;
      refresh();
    }
  } finally {
    sending.value = false;
  }
};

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
    :aria-label="t('SIDEBAR.WHATSAPP')"
    class="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto p-4"
  >
    <p v-if="loaded && !reply" class="text-center text-xs text-n-slate-11">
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
        <p
          v-if="message.reply_state && message.reply_state !== 'accepted'"
          class="mt-1 text-xs text-n-slate-11"
        >
          {{ replyLabels[message.reply_state] }}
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
  <form
    v-if="reply"
    class="flex shrink-0 flex-col gap-2 border-t border-n-weak p-3"
    data-testid="whatsapp-history-reply"
    @submit.prevent="sendReply"
  >
    <p v-if="!reply.can_send" class="text-sm text-n-slate-11">
      {{ t('CONVERSATION.WHATSAPP_HISTORY.REPLY_UNAVAILABLE') }}
    </p>
    <div v-if="reply.can_send || pendingIntent" class="flex items-end gap-2">
      <textarea
        v-model="draft"
        rows="2"
        maxlength="4096"
        class="min-w-0 flex-1 resize-none rounded-md border border-n-weak bg-n-surface-1 p-2 text-sm text-n-slate-12"
        :aria-label="t('CONVERSATION.REPLYBOX.REPLY')"
        :placeholder="t('CONVERSATION.REPLYBOX.REPLY')"
        :readonly="sending || !!pendingIntent"
      />
      <Button
        type="submit"
        data-testid="whatsapp-history-send"
        sm
        :disabled="!canSubmit || sending"
        :is-loading="sending"
        :label="sendLabel"
      />
    </div>
    <p v-if="replyError" role="alert" class="text-sm text-n-ruby-11">
      {{ t('CONVERSATION.WHATSAPP_HISTORY.REPLY_ERROR') }}
    </p>
    <p v-else-if="receipt" role="status" class="text-sm text-n-slate-11">
      {{ replyLabels[receipt.state] }}
    </p>
  </form>
</template>
