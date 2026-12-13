import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { parseWebhook } from '../src/channels/meta.js';
import { linkKey } from '../src/links.js';
import { fakeFetch, freshStore, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const REEL = 'https://www.instagram.com/reel/Cx1Ab/';

async function setup() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', {
    products: [{ id: 1052, name: 'سماعة بلوتوث X9', retail: 15000, qty: 25 }],
    links: [{ key: 'instagram:Cx1Ab', pid: 1052, url: REEL }, { key: 'facebook:123456789', pid: 1052, url: 'https://www.facebook.com/alnasser/videos/123456789/' }],
    full: true,
  });
  await store.putChannel('S1', { platform: 'instagram', externalId: 'IG1', token: 'T' });
  return store;
}
const env = { GRAPH_VERSION: 'v21.0' };

// ريلز شاركه الزبون بزر الإرسال في إنستغرام: payload.url ملف فيديو، والمعرّف في reel_video_id
const sharedReel = (over = {}) =>
  parseWebhook({ object: 'instagram', entry: [{ id: 'IG1', messaging: [{ sender: { id: 'U1' }, recipient: { id: 'IG1' }, message: { mid: 'm' + Math.random(), attachments: [{ type: 'ig_reel', payload: { url: 'https://lookaside.fbsbx.com/ig_messaging_cdn/?asset_id=1795&signature=x', reel_video_id: '17950000000000001', title: 'سماعة' } }], ...over } }] }] })[0];

test('parseWebhook: ريلز مشارك → معرّف الوسائط لا رابط الـCDN، ومقطع مرفوع → media', () => {
  const ev = sharedReel();
  assert.deepEqual(ev.mediaIds, ['17950000000000001']);
  assert.deepEqual(ev.urls, []);
  const vid = parseWebhook({ object: 'page', entry: [{ id: 'P1', messaging: [{ sender: { id: 'U1' }, recipient: { id: 'P1' }, message: { mid: 'v1', attachments: [{ type: 'video', payload: { url: 'https://cdn/v.mp4' } }] } }] }] })[0];
  assert.equal(vid.media, true);
  assert.deepEqual(vid.urls, []);
});

test('رابط فيسبوك الخارجي l.facebook.com يُفك', () => {
  assert.equal(linkKey('https://l.facebook.com/l.php?u=' + encodeURIComponent('https://www.facebook.com/alnasser/videos/123456789/') + '&h=AT0'), 'facebook:123456789');
});

test('ريلز مشارك من التطبيق: يُعرف رابطه من Graph ويطابق مادة المحل', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'هاي «سماعة بلوتوث X9» بـ 15,000. هل هذه هي المادة؟' }]);
  const f = fakeFetch([
    ['17950000000000001', () => ({ permalink: REEL, id: '17950000000000001' })],
    ['generativelanguage', llm],
    ['api.telegram.org', () => ({ ok: true })],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  const r = await handleInbound(sharedReel(), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const last = String(llm.seen[0].messages.at(-1).content);
  assert.match(last, /يطابق مادة المحل/);
  assert.match(last, /سماعة بلوتوث X9/);
  assert.doesNotMatch(last, /lookaside/, 'رابط ملف الفيديو لا يصل للنموذج');
});

test('ريلز مشارك لم نعرف رابطه، أو مقطع فيديو مرفوع: لا تخمين، تحويل لإنسان', async () => {
  for (const ev of [sharedReel(), { ...sharedReel(), mediaIds: [], media: true }]) {
    const store = await setup();
    const llm = llmScript([]);
    const f = fakeFetch([
      ['17950000000000001', () => new Response('{"error":{"message":"no"}}', { status: 400 })],
      ['generativelanguage', llm],
      ['api.telegram.org', () => ({ ok: true })],
      ['graph.facebook.com', () => ({ message_id: 'x' })],
    ]);
    const r = await handleInbound(ev, { store, env, fetchFn: f, debounceMs: 0 });
    assert.equal(r.status, 'media_human');
    assert.equal(f.calls.some((c) => c.url.includes('/me/messages')), false);
    assert.equal(f.calls.some((c) => c.url.includes('generativelanguage')), false);
    assert.ok(f.calls.some((c) => c.url.includes('api.telegram.org')));
    assert.equal((await store.getConversation('S1|instagram|U1')).state, 'human');
  }
});
