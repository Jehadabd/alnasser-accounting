import { test } from 'node:test';
import assert from 'node:assert/strict';
import { InboxHub, hubNotifier, openLive } from '../src/hub.js';

test('الغرفة ترسل الحدث لكل اتصال مفتوح', async () => {
  const sent = [];
  const socks = [{ send: (m) => sent.push(['a', m]) }, { send: (m) => sent.push(['b', m]) }];
  const hub = new InboxHub({ getWebSockets: () => socks });
  const r = await hub.fetch(new Request('https://hub/notify', { method: 'POST', body: '{"kind":"order"}' }));
  assert.equal(await r.text(), '2');
  assert.deepEqual(sent, [['a', '{"kind":"order"}'], ['b', '{"kind":"order"}']]);
  assert.equal((await hub.fetch(new Request('https://hub/x'))).status, 426, 'غير WebSocket مرفوض');
});

test('المُرسل يختار غرفة المحل، وبلا ربط HUB لا شيء', async () => {
  assert.equal(hubNotifier({}), null);
  const seen = [];
  const env = {
    HUB: {
      idFromName: (n) => `id:${n}`,
      get: (id) => ({ fetch: async (url, init) => (seen.push([id, url, JSON.parse(init.body).kind]), new Response('1')) }),
    },
  };
  await hubNotifier(env)('S1', 'comment');
  assert.deepEqual(seen, [['id:S1', 'https://hub/notify', 'comment']]);
  assert.equal(openLive(new Request('https://x/api/v1/live'), {}, 'S1').status, 501);
  assert.equal(openLive(new Request('https://x/api/v1/live'), env, 'S1').status, 426);
});
