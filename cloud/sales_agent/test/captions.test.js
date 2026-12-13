import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { matchCaption, refreshCaptions } from '../src/captions.js';
import { productView } from '../src/agent/tools.js';
import { systemPrompt } from '../src/agent/agent.js';
import { fakeFetch, freshStore, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const CAP_DRILL = 'دريل شحن بطاريتين 21 فولت مع شنطة وملحقات كاملة، عزم قوي للخشب والحديد والجدران، ضمان سنة كاملة 🔥 للطلب خاص';
const CAP_SAW = 'منشار كهربائي صغير لقص الخشب والبلاستك، شفرة احتياط، خفيف وسهل الاستعمال، ضمان ستة اشهر';

async function setup() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'دريل شحن 21V', retail: 45000, qty: 7 },
      { id: 2, name: 'منشار كهربائي صغير', retail: 30000, qty: 3 },
    ],
    links: [
      { key: 'instagram:DrL1x', pid: 1, url: 'https://www.instagram.com/reel/DrL1x/' },
      { key: 'facebook:111222333', pid: 2, url: 'https://www.facebook.com/alnasser/videos/111222333/' },
    ],
    full: true,
  });
  await store.putChannel('S1', { platform: 'instagram', externalId: 'IG1', token: 'TI' });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'TF' });
  return store;
}

function graphRoutes(extra = []) {
  return [
    ['IG1/media', () => ({ data: [{ id: '9', caption: CAP_DRILL, permalink: 'https://www.instagram.com/reel/DrL1x/' }] })],
    ['/111222333?fields=description', () => ({ description: CAP_SAW, id: '111222333' })],
    ...extra,
  ];
}

test('matchCaption: نص منسوخ يطابق، والكلام العام أو القصير لا يطابق', () => {
  const rows = [{ link_key: 'a', caption: CAP_DRILL, pid: 1 }, { link_key: 'b', caption: CAP_SAW, pid: 2 }];
  assert.equal(matchCaption('دريل شحن بطاريتين 21 فولت مع شنطة وملحقات كاملة عزم قوي', rows).pid, 1);
  assert.equal(matchCaption('هلو شلونكم اريد اسأل عن شي', rows), null);
  assert.equal(matchCaption('دريل شحن', rows), null);
});

test('رفع المواد يجلب نص منشورات إنستغرام وفيسبوك المربوطة ولا يعيد جلبها', async () => {
  const store = await setup();
  const f = fakeFetch(graphRoutes());
  assert.equal(await refreshCaptions({ store, shopId: 'S1', fetchFn: f }), 2);
  const rows = await store.linkedCaptions('S1');
  assert.equal(rows.length, 2);
  const n = f.calls.length;
  assert.equal(await refreshCaptions({ store, shopId: 'S1', fetchFn: f }), 0);
  assert.equal(f.calls.length, n, 'لا طلبات جديدة قبل انتهاء المدة');
});

test('زبون ينسخ شرح المنشور: الموظف يعرف المادة ويسأل «هل هذه هي المادة؟»', async () => {
  const store = await setup();
  await refreshCaptions({ store, shopId: 'S1', fetchFn: fakeFetch(graphRoutes()) });
  const llm = llmScript([{ role: 'assistant', content: 'هاي «دريل شحن 21V» بـ 45,000. هل هذه هي المادة؟' }]);
  const f = fakeFetch([['generativelanguage', llm], ['api.telegram.org', () => ({ ok: true })], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
  const ev = { platform: 'instagram', channelId: 'IG1', userId: 'U1', mid: 'c1', text: 'دريل شحن بطاريتين 21 فولت مع شنطة وملحقات كاملة، عزم قوي للخشب والحديد', urls: [], images: [] };
  const r = await handleInbound(ev, { store, env: { GRAPH_VERSION: 'v21.0' }, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const last = String(llm.seen[0].messages.at(-1).content);
  assert.match(last, /منسوخ من منشور مادة المحل/);
  assert.match(last, /دريل شحن 21V/);
});

test('الكمية والكلفة لا تصل للنموذج حتى لو فُعّل الإعداد القديم', () => {
  const v = productView({ pid: 1, name: 'x', retail: 1000, qty: 50, cost: 700, cost_price: 700 }, { showQty: true });
  assert.equal(v.qty, undefined);
  assert.equal(JSON.stringify(v).includes('700'), false);
  assert.equal(v.stock, 'متوفر');
  assert.match(systemPrompt({}), /لا تذكر أبداً سعر الكلفة/);
});
