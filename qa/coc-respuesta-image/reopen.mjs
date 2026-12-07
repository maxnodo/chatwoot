import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { expect } from '@playwright/test';

const originalChat = '/api/v1/accounts/611/conversations/73/messages';
const inbox = '/api/v1/accounts/827/conversations';
const firstBody = 'Synthetic first inbound after deletion';
const secondBody = 'Synthetic second inbound after deletion';
const lateBody = 'Synthetic inbound sent before deletion';

export async function verifyReopening({ origin, writer, reader, outsider, writerHeaders, readerAuth }) {
  const api = writer.request;
  const timed = { timeout: 50000, intervals: [300, 600, 1000] };
  const folder = origin + '/app/accounts/827/custom_view/57';

  async function get(path, headers = writerHeaders) {
    const client = headers === readerAuth ? reader.request : writer.request;
    const response = await client.get(origin + path, { headers });
    assert.equal(response.status(), 200, path);
    return response.json();
  }

  async function rows(headers) {
    const result = await get(inbox + '?inbox_id=921&status=all&assignee_type=all', headers);
    return result.data.payload;
  }

  async function webhook(id, text, epoch) {
    const sender = '15555550123';
    const body = JSON.stringify({
      object: 'whatsapp_business_account', entry: [{ id: '81217', changes: [{ field: 'messages', value: {
        messaging_product: 'whatsapp',
        metadata: { display_phone_number: '15555550115', phone_number_id: '71321' },
        contacts: [{ wa_id: sender, profile: { name: 'Synthetic person' } }],
        messages: [{ id, from: sender, timestamp: String(epoch), type: 'text', text: { body: text } }],
      } }] }],
    });
    const signature = createHmac('sha256', 'canary-incoming-only').update(body).digest('hex');
    const response = await api.post(origin + '/webhooks/whatsapp/+15555550115', {
      headers: { 'Content-Type': 'application/json', 'X-Hub-Signature-256': 'sha256=' + signature }, data: body,
    });
    assert.equal(response.status(), 200, 'Synthetic Meta webhook');
  }

  const [before] = await rows(writerHeaders);
  assert.equal(before.id, 17);
  assert.ok(Number.isInteger(before.meta.sender.id));
  const removed = await api.delete(origin + '/api/v1/accounts/827/contacts/' + before.meta.sender.id, { headers: writerHeaders });
  assert.equal(removed.status(), 200, 'Contact deletion through the CRM');
  const deletionSecond = Math.floor(Date.now() / 1000);
  await expect.poll(async () => (await rows(writerHeaders)).length, timed).toBe(0);
  await writer.bringToFront();
  let subscribed = false;
  writer.on('websocket', socket => {
    socket.on('framereceived', ({ payload }) => {
      if (typeof payload !== 'string' || !payload.startsWith('{')) return;
      if (JSON.parse(payload).type === 'confirm_subscription') subscribed = true;
    });
  });
  await writer.goto(folder, { waitUntil: 'domcontentloaded' });
  const savedLink = writer.getByRole('link', { name: 'Synthetic saved view', exact: true });
  await expect(savedLink).toBeVisible();
  if (new URL(writer.url()).pathname !== new URL(folder).pathname) await savedLink.click();
  await expect(writer).toHaveURL(folder);
  await expect.poll(() => subscribed, { message: 'Open CRM subscribed to conversation events', timeout: 30000 }).toBe(true);
  const liveCard = writer.locator('.conversation').filter({ hasText: 'Synthetic person' });
  await expect(liveCard).toHaveCount(0);

  // This reaches the original conversation after deletion, but was sent before it.
  await webhook('wamid.synthetic.reopen.late', lateBody, Math.floor(Date.now() / 1000) - 300);
  await expect.poll(async () => (await get(originalChat)).payload.some(message => message.content === lateBody), timed).toBe(true);
  assert.equal((await rows(readerAuth)).length, 0, 'An old event did not reopen the destination');

  await expect.poll(() => Math.floor(Date.now() / 1000), { intervals: [150] }).toBeGreaterThan(deletionSecond);
  const sent = Math.floor(Date.now() / 1000);
  await webhook('wamid.synthetic.reopen.first', firstBody, sent);
  await webhook('wamid.synthetic.reopen.second', secondBody, sent);
  await webhook('wamid.synthetic.reopen.first', firstBody, sent);
  await expect.poll(async () => (await rows(readerAuth)).length, timed).toBe(1);
  const [replacement] = await rows(readerAuth);
  assert.notEqual(replacement.id, before.id);
  assert.notEqual(replacement.meta.sender.id, before.meta.sender.id);
  assert.equal(replacement.status, 'open');
  assert.equal(replacement.inbox_id, 921);
  assert.equal(replacement.whatsapp_history_available, true);

  // Leave the saved folder open before both real-type arrivals. The row should appear live.
  await expect(liveCard).toHaveCount(1, { timeout: 50000 });
  await expect(liveCard.getByText('WhatsApp', { exact: true })).toBeVisible();
  await liveCard.click();
  await expect(writer).toHaveURL(folder + '/conversations/' + replacement.id);
  const historyUrl = origin + '/app/accounts/827/inbox/921/conversations/' + replacement.id;
  await reader.bringToFront();
  await reader.goto(historyUrl, { waitUntil: 'domcontentloaded' });
  for (const page of [writer, reader]) {
    const panel = page.getByTestId('whatsapp-history-panel');
    await expect(panel.getByText(firstBody, { exact: true })).toHaveCount(1);
    await expect(panel.getByText(secondBody, { exact: true })).toBeVisible({ timeout: 20000 });
    await expect(panel.getByText(lateBody, { exact: true })).toHaveCount(0);
    await expect(panel.getByText('Synthetic WhatsApp 46', { exact: true })).toHaveCount(0);
    await expect(panel.locator('[data-message-id]')).toHaveCount(2);
  }
  await expect(writer.getByTestId('whatsapp-history-reply')).toBeVisible();
  await expect(reader.getByTestId('whatsapp-history-reply')).toHaveCount(0);
  const oldActivity = (await rows(readerAuth))[0].last_activity_at;
  await expect.poll(() => Math.floor(Date.now() / 1000), { intervals: [150] }).toBeGreaterThan(Math.max(sent, oldActivity));
  const later = 'Synthetic inbound to the current replacement';
  await webhook('wamid.synthetic.reopen.third', later, Math.floor(Date.now() / 1000));
  await expect(reader.getByTestId('whatsapp-history-panel').getByText(later, { exact: true })).toBeVisible({ timeout: 20000 });
  await expect.poll(async () => (await rows(readerAuth))[0].last_activity_at, timed).toBeGreaterThan(oldActivity);
  assert.equal((await rows(readerAuth))[0].id, replacement.id);
  await outsider.bringToFront();
  await outsider.goto(historyUrl, { waitUntil: 'domcontentloaded' });
  await expect(outsider.locator('.conversation-details-wrap')).toBeVisible();
  await expect(outsider.getByTestId('whatsapp-history-panel')).toHaveCount(0);
  await expect(outsider.getByText(firstBody, { exact: true })).toHaveCount(0);
  await expect(outsider.getByText(secondBody, { exact: true })).toHaveCount(0);
  const source = (await get(originalChat)).payload;
  assert.equal(source.filter(message => message.content === firstBody).length, 1);
  assert.equal(source.filter(message => message.content === secondBody).length, 1);
  assert.equal((await rows(writerHeaders)).length, 1);
  console.log(JSON.stringify({ kind: 'inbound-reopen', deletion: 200, signedWebhooks: 5, staleExcluded: true, newConversations: 1,
    visibleIncoming: 3, currentConversationActivityAdvanced: true, duplicateCopies: 0, openSavedFolderUpdated: true, projectedReaders: 2, writers: 1 }));
}
