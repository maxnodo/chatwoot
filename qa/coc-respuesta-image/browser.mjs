import assert from 'node:assert/strict';
import { chromium, expect } from '@playwright/test';
import { verifyReopening } from './reopen.mjs';

const origin = process.env.R1_CANARY_ORIGIN;
assert.match(origin, /^http:\/\/127[.]0[.]0[.]1:\d+$/);
const archive = '/api/v1/accounts/827/conversations/17/whatsapp_history';
const normalMessages = '/api/v1/accounts/827/conversations/17/messages';
const assets = new Map();
const errors = [];
const posts = [];
const browser = await chromium.launch({ args: ['--autoplay-policy=no-user-gesture-required'] });

async function login(role) {
  const page = await browser.newPage({ locale: 'es-ES', viewport: { width: 1440, height: 980 } });
  page.setDefaultTimeout(30_000);
  await page.route('**/*', route =>
    new URL(route.request().url()).origin === origin ? route.continue() : route.abort()
  );
  page.on('pageerror', error => errors.push(error.message));
  page.on('response', response => {
    const path = new URL(response.url()).pathname;
    if (path.startsWith('/vite/assets/') && response.ok()) assets.set(path, response.headers()['content-type']);
    if ([archive, normalMessages].includes(path) && response.request().method() === 'POST') posts.push({ role, path });
  });
  await page.bringToFront();
  const loginPage = await page.goto(`${origin}/app/login`, { waitUntil: 'domcontentloaded' });
  assert.equal(loginPage.status(), 200);
  assert.equal(new URL(page.url()).pathname, '/app/login', 'Expected the standard login after synthetic installation');
  const loginAssets = await page.locator('script[src]').evaluateAll(scripts => scripts.map(script => new URL(script.src).pathname));
  assert.ok(loginAssets.some(path => path.startsWith('/vite/assets/')), 'Login uses compiled assets');
  await page.getByTestId('email_input').fill(`canary-${role}@example.test`);
  await page.getByTestId('password_input').fill('LocalFixtureReply58!');
  await page.getByTestId('submit_button').click();
  await page.waitForURL(/\/app\/accounts\/\d+/);
  return page;
}

function listenToArchive(page, method) {
  return page.waitForResponse(response => new URL(response.url()).pathname === archive && response.request().method() === method);
}

async function credentials(request) {
  const headers = await request.allHeaders();
  const keys = ['access-token', 'client', 'uid', 'authorization'];
  const safe = Object.fromEntries(keys.filter(key => headers[key]).map(key => [key, headers[key]]));
  assert.ok(safe['access-token'] || safe.authorization);
  return safe;
}

try {
  const writer = await login('writer');
  const reader = await login('reader');
  const outsider = await login('outsider');
  const writerHistory = listenToArchive(writer, 'GET');
  await writer.bringToFront();
  await writer.goto(`${origin}/app/accounts/827/custom_view/57/conversations/17`, { waitUntil: 'domcontentloaded' });
  const readerHistory = listenToArchive(reader, 'GET');
  await reader.bringToFront();
  await reader.goto(`${origin}/app/accounts/827/inbox/921/conversations/17`, { waitUntil: 'domcontentloaded' });
  await outsider.bringToFront();
  await outsider.goto(`${origin}/app/accounts/827/inbox/921/conversations/17`, { waitUntil: 'domcontentloaded' });

  const readerAuth = await credentials((await readerHistory).request());
  assert.equal((await writerHistory).status(), 200);
  for (const page of [writer, reader]) {
    const panel = page.getByTestId('whatsapp-history-panel');
    await expect(panel.getByText('Synthetic WhatsApp 46', { exact: true })).toBeVisible();
    await expect(panel.getByText('Synthetic private exclusion')).toHaveCount(0);
  }
  await expect(reader.getByTestId('whatsapp-history-reply')).toHaveCount(0);
  await expect(outsider.locator('.conversation-details-wrap').getByText('Synthetic local 222', { exact: true })).toBeVisible();
  await expect(outsider.getByTestId('whatsapp-history-panel')).toHaveCount(0);

  const audio = reader.getByTestId('whatsapp-history-panel').locator('audio');
  const audioResponse = reader.waitForResponse(response => new URL(response.url()).pathname.startsWith(`${archive}/attachments/`));
  await audio.evaluate(element => element.play());
  const media = await audioResponse;
  assert.equal(media.status(), 206);
  assert.match(media.headers()['content-range'], /^bytes \d+-\d+\/1644$/);
  await expect.poll(() => audio.evaluate(element => element.duration)).toBeCloseTo(0.1, 2);

  await writer.bringToFront();
  const replyInput = writer.getByRole('textbox', { name: 'Responder', exact: true });
  const send = writer.getByTestId('whatsapp-history-send');
  await expect(send).toHaveText('Enviar');
  await expect(send).toBeDisabled();
  await replyInput.fill('Canary reply from Chromium');
  const submitted = listenToArchive(writer, 'POST');
  await send.click();
  const queued = await submitted;
  assert.equal(queued.status(), 202);
  const body = queued.request().postDataJSON();
  assert.equal(body.content, 'Canary reply from Chromium');
  assert.match(body.request_id, /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i);
  const first = await queued.json();
  assert.ok(Number.isInteger(first.id));
  assert.ok(['queued', 'accepted'].includes(first.state));

  await expect(writer.getByText('WhatsApp accepted the reply', { exact: true })).toBeVisible({ timeout: 45_000 });
  await reader.bringToFront();
  await expect(reader.getByText('Canary reply from Chromium', { exact: true })).toHaveCount(1);
  const writerHeaders = await credentials(queued.request());
  const repeated = await writer.request.post(`${origin}${archive}`, { headers: writerHeaders, data: body });
  assert.equal(repeated.status(), 202);
  assert.deepEqual(await repeated.json(), { id: first.id, state: 'accepted' });
  const denied = await reader.request.post(`${origin}${archive}`, { headers: readerAuth, data: body });
  assert.equal(denied.status(), 403);

  await writer.bringToFront();
  await writer.getByTestId('whatsapp-local-history').click();
  await expect(writer.locator('.conversation-details-wrap').getByText('Synthetic local 222', { exact: true })).toBeVisible();
  await expect(writer.getByText('Canary reply from Chromium', { exact: true })).toHaveCount(0);
  assert.deepEqual(posts, [{ role: 'writer', path: archive }]);
  assert.deepEqual(errors, []);
  const dashboardJs = [...assets].filter(([path, mime]) => /\/dashboard-[^/]+\.js$/.test(path) && /javascript/.test(mime));
  const stylesheet = [...assets].filter(([path, mime]) => /\.css$/.test(path) && /text\/css/.test(mime));
  assert.ok(dashboardJs.length && stylesheet.length, `Missing production assets (${assets.size})`);
  console.log(JSON.stringify({ kind: 'browser', roles: 3, projectedPost: 202, readerPost: 403, repeatedIntent: 'same row',
    assetJs: dashboardJs.map(([path]) => path), assetCss: stylesheet.map(([path]) => path), audio: 206,
    acceptedProjection: true, localHistory: true, browserErrors: errors.length }));
  await verifyReopening({ origin, writer, reader, outsider, writerHeaders, readerAuth });
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
