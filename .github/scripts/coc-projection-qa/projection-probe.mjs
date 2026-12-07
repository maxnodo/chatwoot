import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';

const fixture = JSON.parse(process.env.HIST2_PROJECTION_FIXTURE);
const origin = process.env.HIST2_ORIGIN || 'http://127.0.0.1:3000';
const accountRoute = '/api/v1/accounts/' + fixture.target_account;
const current = accountRoute + '/conversations/' + fixture.target_display_id;
const archive = current + process.env.HIST2_HISTORY_SUFFIX;
const capabilityPath = process.env.HIST2_CAPABILITY_PATH.split('.');
const audioPattern = process.env.HIST2_AUDIO_PATTERN;
const authNames = ['access-token', 'client', 'uid', 'expiry', 'token-type'];
const password = 'LocalFixtures3!';
const pause = delay => new Promise(resolve => setTimeout(resolve, delay));
const statusDenied = response => [401, 403, 404].includes(response.status);
const content = body => body.payload;
const capability = body => capabilityPath.reduce((value, key) => value?.[key], body);

function refreshAuth(headers, response) {
  for (const name of authNames) {
    const value = response.headers.get(name);
    if (value) headers[name] = value;
  }
}

async function signIn(email) {
  const headers = { 'Content-Type': 'application/json', 'Accept': 'application/json' };
  const response = await fetch(origin + '/auth/sign_in', {
    method: 'POST', headers, body: JSON.stringify({ email, password }), signal: AbortSignal.timeout(20000),
  });
  assert.equal(response.status, 200, 'local fixture agent signs in');
  refreshAuth(headers, response);
  assert.ok(headers['access-token'] && headers.client && headers.uid);
  return headers;
}

async function request(headers, path, options = {}) {
  const response = await fetch(origin + path, {
    ...options, headers: { ...headers, ...(options.headers || {}) }, redirect: 'manual', signal: AbortSignal.timeout(24000),
  });
  refreshAuth(headers, response);
  return response;
}

async function get(headers, path) {
  const response = await request(headers, path);
  assert.equal(response.status, 200, 'GET ' + path);
  return response.json();
}

function audioPath({ attachment, message }) {
  return current + audioPattern.replaceAll('{attachment_id}', String(attachment)).replaceAll('{message_id}', String(message));
}

const timeoutSeconds = Number(process.env.CANARY_STAGE_TIMEOUT || 140);
const deadline = Date.now() + (timeoutSeconds - 17) * 1000;
let health = null;
while (Date.now() < deadline) {
  try {
    const response = await fetch(origin + '/api', { signal: AbortSignal.timeout(4000) });
    if (response.ok) {
      const payload = await response.json();
      if (payload.data_services === 'ok' && payload.queue_services === 'ok') { health = payload; break; }
    }
  } catch { /* Wait for the isolated Rails service. */ }
  await pause(1800);
}
assert.ok(health, 'Puma, PostgreSQL and Redis must be healthy');
assert.equal(health.version, process.env.CANARY_EXPECTED_VERSION || '4.20.2');
console.log('Health /api', JSON.stringify({ version: health.version, data_services: health.data_services, queue_services: health.queue_services }));

if (process.env.HIST2_FUTURE_ID) {
  const future = Number(process.env.HIST2_FUTURE_ID);
  const seen = fixture.public_ids.at(-1);
  assert.ok(Number.isInteger(future) && future > seen, 'fixture added a new source ID');
  for (const email of ['hist2.allowed-one@example.test', 'hist2.allowed-two@example.test']) {
    const headers = await signIn(email);
    const afterSeen = content(await get(headers, archive + '?after=' + seen));
    assert.deepEqual(afterSeen.map(row => row.id), [future], 'after the seen cursor returns only the new source message');
    assert.equal(afterSeen[0].content, 'HIST2 Archivo futuro');
    const afterFuture = content(await get(headers, archive + '?after=' + future));
    assert.deepEqual(afterFuture, [], 'the cursor at the new message does not repeat it');
    const latest = content(await get(headers, archive));
    assert.equal(latest.filter(row => row.id === future).length, 1, 'latest archive contains the future message once');
  }
  console.log('Both allowed agents observed the source insertion after their previous cursor with no duplicate');
  process.exit(0);
}

for (const email of ['hist2.allowed-one@example.test', 'hist2.allowed-two@example.test']) {
  const headers = await signIn(email);
  const detail = await get(headers, current);
  assert.equal(detail.id, fixture.target_display_id);
  assert.ok(capability(detail), 'eligible conversation declares authenticated archive capability');

  const ordinary = content(await get(headers, current + '/messages'));
  assert.ok(ordinary.length > 0 && ordinary.every(message => fixture.local_ids.includes(message.id)),
    'ordinary history contains destination messages only');
  const recent = content(await get(headers, archive));
  assert.equal(recent.length, 25, 'archive has a bounded first page of 25');
  const pageIds = recent.map(item => item.id);
  assert.deepEqual(pageIds, fixture.public_ids.slice(-25), 'first page contains the most recent eligible IDs in ascending order');
  const older = content(await get(headers, archive + '?before=' + pageIds[0]));
  const olderIds = older.map(item => item.id);
  assert.deepEqual([...olderIds, ...pageIds], fixture.public_ids, 'latest and previous pages reconstruct the exact 46 public historical messages');

  const after = content(await get(headers, archive + '?after=' + fixture.public_ids.at(-5)));
  assert.deepEqual(after.map(item => item.id), fixture.public_ids.slice(-4), 'recent cursor excludes its boundary');

  const last = recent.find(item => item.id === fixture.public_ids.at(-1));
  assert.ok(last.attachments?.some(item => item.id === fixture.audio.allowed), 'latest archived message represents the allowed audio');
  const permittedAudio = audioPath({ attachment: fixture.audio.allowed, message: fixture.public_ids.at(-1) });
  const result = await request(headers, permittedAudio);
  assert.equal(result.status, 200, 'eligible audio is readable by the eligible agent');
  assert.match(result.headers.get('content-type'), /audio\//);
  const audio = Buffer.from(await result.arrayBuffer());
  assert.equal(audio.length, fixture.audio.bytes);
  assert.equal(createHash('sha256').update(audio).digest('hex'), fixture.audio.digest);
  const slice = await request(headers, permittedAudio, { headers: { Range: 'bytes=0-63' } });
  assert.equal(slice.status, 206, 'a byte range is supported for browser audio');
  assert.equal(slice.headers.get('content-range'), 'bytes 0-63/' + fixture.audio.bytes);
  assert.deepEqual(Buffer.from(await slice.arrayBuffer()), audio.subarray(0, 64));
  for (const id of [fixture.audio.private, fixture.audio.wrong_source, fixture.audio.before_cutoff]) {
    const excludedAudio = await request(headers, audioPath({ attachment: id }));
    assert.ok(statusDenied(excludedAudio), 'a source attachment outside eligible history is unavailable');
  }

  const unrelated = await request(headers, '/api/v1/accounts/' + fixture.source_account + '/conversations/' + fixture.source_display_id);
  assert.ok(statusDenied(unrelated), 'historical permission does not allow access to the original account');
}
console.log('Both allowed agents can view the exact archive and audio through the destination; ordinary history remains scoped');

const directAudio = audioPath({ attachment: fixture.audio.allowed, message: fixture.public_ids.at(-1) });
const noSession = await request({}, directAudio, { headers: { Range: 'bytes=0-63' } });
assert.ok(statusDenied(noSession), 'the direct audio URL without a session is unavailable');
console.log('The direct audio URL denied an unauthenticated range request');

const otherHeaders = await signIn('hist2.other-agent@example.test');
const otherDetail = await get(otherHeaders, current);
assert.ok(!capability(otherDetail), 'non-allowlisted agent still sees own authorized detail without archive capability');
assert.ok(statusDenied(await request(otherHeaders, archive)));
const permittedAudio = audioPath({ attachment: fixture.audio.allowed, message: fixture.public_ids.at(-1) });
assert.ok(statusDenied(await request(otherHeaders, permittedAudio)), 'audio requires archive permission');
console.log('Permissions withheld the archive and audio from the third destination user');

const allowedHeaders = await signIn('hist2.allowed-one@example.test');
for (const displayId of [fixture.wrong_thread, fixture.wrong_inbox_thread]) {
  const unrelated = accountRoute + '/conversations/' + displayId;
  assert.ok(!capability(await get(allowedHeaders, unrelated)), 'unrelated destination detail omits the archive');
  assert.ok(statusDenied(await request(allowedHeaders, unrelated + process.env.HIST2_HISTORY_SUFFIX)));
}
