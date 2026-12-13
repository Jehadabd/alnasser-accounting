import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound, FALLBACK_TEXT } from '../src/pipeline.js';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit, llmScript, toolCall } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }, { provider: 'groq', model: 'q' }], keys: [{ provider: 'gemini', key: 'K1' }, { provider: 'groq', key: 'K2' }] };
const PRODUCTS = [
  { id: 1052, name: 'سماعة بلوتوث X9', unit: 'قطعة', retail: 15000, wholesale: 13000, qty: 25, category: 'سماعات' },
  { id: 7, name: 'شاحن سامسونج 25 واط', unit: 'قطعة', retail: 12000, wholesale: 0, qty: 2 },
  { id: 8, name: 'كيبل تايب سي', retail: 3000, qty: 0 },
];

async function setup({ ai = AI, settings = {} } = {}) {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', ...settings }, secrets: { ai, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', { products: PRODUCTS, links: [{ key: 'tiktok:7310000000000000001', pid: 1052, url: 'u' }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PAGE_TOKEN_123' });
  return store;
}

const ev = (over = {}) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm' + Math.random(), text: 'هلا', urls: [], images: [], ...over });
const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '99' };

test('الكاتالوج: بحث عربي مطبّع، روابط، حذف', async () => {
  const store = await setup();
  assert.equal((await store.searchProducts('S1', 'سماعه'))[0].pid, 1052);
  assert.equal((await store.searchProducts('S1', 'شاحن سامسونغ'))[0].pid, 7, 'أي كلمة عند غياب المطابقة الكاملة');
  assert.equal((await store.productByLink('S1', 'tiktok:7310000000000000001')).pid, 1052);
  assert.deepEqual(await store.searchProducts('S2', 'سماعه'), [], 'معزول عن المحلات الأخرى');
  await store.syncCatalog('S1', { deleted: [1052] });
  assert.deepEqual(await store.searchProducts('S1', 'سماعه'), []);
  assert.equal(await store.productByLink('S1', 'tiktok:7310000000000000001'), null);
  await store.syncCatalog('S1', { products: [{ id: 7, name: 'شاحن شاومي', retail: 1 }] });
  assert.equal((await store.searchProducts('S1', 'شاومي'))[0].pid, 7, 'التحديث يحدّث البحث');
  assert.deepEqual(await store.searchProducts('S1', 'سامسونج'), []);
});

test('سؤال عادي: بحث بأداة ثم رد يُرسل للزبون ويُحفظ', async () => {
  const store = await setup();
  const llm = llmScript([toolCall('search_products', { query: 'سماعة' }), { role: 'assistant', content: 'هلا بيك، السماعة X9 بـ 15,000 🌹' }]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
  const r = await handleInbound(ev({ text: 'عندكم سماعة بلوتوث؟' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const send = f.calls.find((c) => c.url.includes('/me/messages'));
  assert.equal(send.body.recipient.id, 'U1');
  assert.equal(send.headers.authorization, 'Bearer PAGE_TOKEN_123');
  const toolMsg = llm.seen[1].messages.find((m) => m.role === 'tool');
  const shown = JSON.parse(toolMsg.content);
  assert.equal(shown[0].retail, 15000);
  assert.equal(shown[0].qty, undefined, 'الكمية الدقيقة مخفية افتراضياً');
  assert.equal(llm.seen[0].messages[0].content.includes('سماعة بلوتوث X9'), false, 'لا كاتالوج في التعليمات');
  const msgs = await store.recentMessages('S1|facebook|U1', 10);
  assert.deepEqual(msgs.map((m) => m.role), ['user', 'assistant']);
});

test('منع التكرار، وتجميع الرسائل المتتالية في رد واحد', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'تمام' }]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  const deps = { store, env, fetchFn: f, debounceMs: 30 };
  const e1 = ev({ mid: 'same' });
  const [a, b] = await Promise.all([handleInbound(e1, deps), handleInbound({ ...ev({ text: 'عندك شاحن؟' }) }, deps)]);
  assert.equal(a.status, 'superseded');
  assert.equal(b.status, 'replied');
  assert.equal((await handleInbound(e1, deps)).status, 'duplicate');
  // رد واحد فقط (مؤشر «يكتب...» ليس رداً)
  assert.equal(f.calls.filter((c) => c.url.includes('/me/messages') && !c.body?.sender_action).length, 1);
});

test('رابط فيديو مسجّل يُطابق بلا أداة إضافية', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'هذي سماعة X9' }]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  await handleInbound(ev({ text: 'شكد سعر هذا https://www.tiktok.com/@s/video/7310000000000000001' }), { store, env, fetchFn: f, debounceMs: 0 });
  const last = llm.seen[0].messages.at(-1).content;
  assert.match(last, /يطابق مادة المحل/);
  assert.match(last, /"id":1052/);
});

test('طلب شراء: يحتاج الاسم والهاتف، يُسجَّل وينبّه تيليجرام', async () => {
  const store = await setup();
  const llm = llmScript([
    toolCall('create_order', { items: [{ id: 1052, qty: 2 }] }, 'a'),
    toolCall('save_customer_info', { name: 'علي', phone: '٠٧٧٠١٢٣٤٥٦٧' }, 'b'),
    toolCall('create_order', { items: [{ id: 1052, qty: 2, price: 'wholesale' }] }, 'c'),
    { role: 'assistant', content: 'تم تسجيل طلبك' },
  ]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})], ['api.telegram.org', () => ({ ok: true })]]);
  const r = await handleInbound(ev({ text: 'اريد ثنين' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'order');
  assert.match(JSON.parse(llm.seen[1].messages.at(-1).content).error, /احفظ اسم/);
  const [o] = await store.listOrders('S1');
  assert.deepEqual([o.customer_name, o.phone, o.items[0].qty, o.items[0].unit_price, o.status], ['علي', '07701234567', 2, 13000, 'new']);
  assert.match(f.calls.find((c) => c.url.includes('telegram')).body.text, /طلب جديد/);
  await store.ackOrders('S1', [o.id]);
  assert.equal((await store.listOrders('S1'))[0].status, 'pulled');
});

test('تحويل لموظف: يسكت البوت حتى تنتهي المهلة أو يعيده المحل', async () => {
  const store = await setup();
  const llm = llmScript([toolCall('handoff_to_human', { reason: 'يريد موظف' }), { role: 'assistant', content: 'هسه يرد عليك موظف' }]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})], ['telegram', () => ({})]]);
  const deps = { store, env, fetchFn: f, debounceMs: 0 };
  assert.equal((await handleInbound(ev({ text: 'اريد احجي ويه شخص' }), deps)).status, 'handoff');
  assert.equal((await handleInbound(ev({ text: 'وينكم' }), deps)).status, 'human_mode');
  await store.setState('S1|facebook|U1', 'bot');
  assert.equal((await handleInbound(ev({ text: 'هلا' }), deps)).status, 'replied');
});

test('رد صاحب المحل من صندوق ميتا يوقف البوت؛ رد تطبيقنا لا', async () => {
  const store = await setup();
  const f = fakeFetch([['generativelanguage', llmScript([{ role: 'assistant', content: 'هلا' }])], ['graph.facebook.com', () => ({})]]);
  const deps = { store, env, fetchFn: f, debounceMs: 0 };
  await handleInbound(ev(), deps);
  assert.equal((await handleInbound(ev({ echo: true, echoAppId: '99', text: 'x' }), deps)).status, 'own_echo');
  assert.equal((await handleInbound(ev({ echo: true, echoAppId: '263902037430900', text: 'انا صاحب المحل' }), deps)).status, 'human_took_over');
  assert.equal((await store.getConversation('S1|facebook|U1')).state, 'human');
});

test('بلا مفتاح أو عند فشل كل النماذج: رد احتياطي مهذب + تنبيه', async () => {
  const s1 = await setup({ ai: { models: [], keys: [] } });
  const f1 = fakeFetch([['graph.facebook.com', () => ({})], ['telegram', () => ({})]]);
  const r1 = await handleInbound(ev(), { store: s1, env, fetchFn: f1, debounceMs: 0 });
  assert.equal(r1.text, FALLBACK_TEXT);
  assert.ok(f1.calls.some((c) => c.url.includes('telegram')));

  const s2 = await setup();
  const f2 = fakeFetch([['generativelanguage', () => new Response('{}', { status: 429 })], ['groq.com', llmScript([{ role: 'assistant', content: 'من Groq' }])], ['graph.facebook.com', () => ({})]]);
  assert.equal((await handleInbound(ev(), { store: s2, env, fetchFn: f2, debounceMs: 0 })).text, 'من Groq', 'ينتقل للنموذج التالي عند 429');
});

test('الذاكرة: تُضغط الرسائل القديمة في ملخص وتبقى الأخيرة', async () => {
  const store = await setup();
  const llm = llmScript([(body) => (body.max_tokens === 200 ? { role: 'assistant', content: 'الزبون يريد سماعة X9' } : { role: 'assistant', content: 'تمام' })]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  for (let i = 0; i < 10; i++) await handleInbound(ev({ text: `رسالة ${i}` }), { store, env, fetchFn: f, debounceMs: 0 });
  const c = await store.getConversation('S1|facebook|U1');
  assert.equal(c.summary, 'الزبون يريد سماعة X9');
  assert.ok((await store.countMessages(c.id)) <= 16);
  const lastReq = llm.seen.filter((b) => b.max_tokens !== 200).at(-1);
  assert.ok(lastReq.messages.some((m) => m.role === 'system' && String(m.content).includes('ملخص ما سبق')));
});

test('الحد اليومي لكل محل', async () => {
  const store = await setup({ settings: { dailyCap: 1 } });
  const f = fakeFetch([['generativelanguage', llmScript([{ role: 'assistant', content: 'هلا' }])], ['graph.facebook.com', () => ({})], ['telegram', () => ({})]]);
  const deps = { store, env, fetchFn: f, debounceMs: 0 };
  assert.equal((await handleInbound(ev({ userId: 'A' }), deps)).status, 'replied');
  assert.equal((await handleInbound(ev({ userId: 'B' }), deps)).text, FALLBACK_TEXT);
});

test('الواجهة: ترخيص، إعدادات، كاتالوج، قناة، تجربة محادثة، وويب هوك موقَّع', async () => {
  const { db } = freshStore();
  const k = await licenseKit();
  const llm = llmScript([{ role: 'assistant', content: 'أهلاً من التجربة' }]);
  // التوكن الملصوق يُفحص عند ميتا: توكن صفحة P999 صادر لتطبيق الخادم (99)
  const pageDbg = { data: { app_id: '99', type: 'PAGE', profile_id: 'P999', is_valid: true, expires_at: 0, scopes: ['pages_messaging', 'pages_manage_metadata'] } };
  const f = fakeFetch([['generativelanguage', llm], ['/debug_token', () => pageDbg], [/\/P999\?fields/, () => ({ id: 'P999', name: 'صفحة' })], ['graph.facebook.com', () => ({})]]);
  const app = makeHandler({ fetchFn: f });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  const envX = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: k.pubHex, META_APP_SECRET: 'sec', META_VERIFY_TOKEN: 'vt', META_APP_ID: '99' };
  const call = async (method, path, body, token) => {
    const r = await app.fetch(new Request(`https://w.dev${path}`, {
      method, headers: { authorization: token ? `License ${token}` : '', 'content-type': 'application/json' },
      body: body ? JSON.stringify(body) : undefined,
    }), envX, ctx);
    return { status: r.status, json: await r.json().catch(() => null) };
  };
  const good = await k.sign({ lic: 'S9', unl: ['ai'] });
  assert.equal((await call('GET', '/api/v1/status')).status, 401);
  assert.equal((await call('GET', '/api/v1/status', null, await k.sign({ lic: 'S9', unl: ['upload'] }))).status, 403);
  assert.equal((await call('PUT', '/api/v1/settings', { settings: { shopName: 'محل' }, ai: AI }, good)).status, 200);
  assert.equal((await call('PUT', '/api/v1/catalog', { products: PRODUCTS, full: true }, good)).json.counts.products, 3);
  assert.equal((await call('PUT', '/api/v1/channels', { platform: 'facebook', externalId: 'P999', token: 'TOKEN_TOKEN_9_PAGE_LONG_ENOUGH' }, good)).status, 200);
  assert.equal((await call('PUT', '/api/v1/channels', { platform: 'facebook', externalId: 'P999', token: 'TOKEN_TOKEN_9_PAGE_LONG_ENOUGH' }, await k.sign({ lic: 'OTHER', own: 1 }))).status, 409, 'قناة محل آخر');
  const st = (await call('GET', '/api/v1/status', null, good)).json;
  assert.deepEqual([st.counts.products, st.ai.keys, st.channels[0].external_id, JSON.stringify(st).includes('TOKEN_TOKEN_9_PAGE_LONG_ENOUGH')], [3, 2, 'P999', false]);
  assert.equal((await call('POST', '/api/v1/test-chat', { text: 'هلا' }, good)).json.reply, 'أهلاً من التجربة');

  // ويب هوك: تحقق ميتا، توقيع خاطئ، توقيع صحيح
  const v = await app.fetch(new Request('https://w.dev/webhooks/meta?hub.mode=subscribe&hub.verify_token=vt&hub.challenge=42'), envX, ctx);
  assert.equal(await v.text(), '42');
  const raw = JSON.stringify({ object: 'page', entry: [{ id: 'P999', messaging: [{ sender: { id: 'U9' }, recipient: { id: 'P999' }, message: { mid: 'z1', text: 'هلا' } }] }] });
  const bad = await app.fetch(new Request('https://w.dev/webhooks/meta', { method: 'POST', body: raw, headers: { 'x-hub-signature-256': 'sha256=00' } }), envX, ctx);
  assert.equal(bad.status, 401);
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode('sec'), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = Buffer.from(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(raw))).toString('hex');
  const okr = await app.fetch(new Request('https://w.dev/webhooks/meta', { method: 'POST', body: raw, headers: { 'x-hub-signature-256': `sha256=${sig}` } }), envX, ctx);
  assert.equal(okr.status, 200);
  await Promise.all(waits);
  assert.ok(f.calls.some((c) => c.url.includes('/me/messages') && c.body.recipient.id === 'U9'));
});
