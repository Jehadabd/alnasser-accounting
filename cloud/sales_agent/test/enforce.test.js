import { test } from 'node:test';
import assert from 'node:assert/strict';
import { reply } from '../src/agent/agent.js';
import { freshStore } from './helpers.js';

async function shop() {
  const { store } = freshStore();
  const events = [];
  store.onChange = async (shopId, kind) => events.push([shopId, kind]);
  await store.ensureShop('S1');
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'مادة أولية أ', retail: 1, qty: 50, unit: 'piece' },
      { id: 2, name: 'مادة أولية ب', retail: 1000, qty: 50, unit: 'piece' },
    ],
    full: true,
  });
  return { store, events };
}

/** نموذج مزيف: [script] ردود متتالية للأدوار العادية، و[forced] لما يُطلب بأداة مُلزَمة. */
function fakeLlm(script, forced = {}) {
  const calls = [];
  return {
    calls,
    async chat(req) {
      calls.push(req);
      if (req.toolChoice) {
        const name = req.toolChoice.function.name;
        const args = forced[name];
        return { model: 'fake', message: { content: '', tool_calls: args ? [{ id: 'f1', function: { name, arguments: JSON.stringify(args) } }] : [] } };
      }
      return { model: 'fake', message: script.shift() ?? { content: '...' } };
    },
  };
}

const say = (content) => ({ content });
const tool = (name, args) => ({ content: '', tool_calls: [{ id: 't' + Math.random(), function: { name, arguments: JSON.stringify(args) } }] });

async function step(store, convId, userText, llm) {
  const r0 = await store.recordInbound({ shopId: 'S1', platform: 'messenger', channelId: 'P', userId: 'U1', text: userText });
  const conv = await store.getConversation(convId ?? r0.convId);
  const out = await reply({ store, llm, conv, settings: {} });
  await store.addMessage(conv.id, 'assistant', out.text);
  return { ...out, convId: conv.id };
}

test('الحادثة: النموذج نسي quote_order ثم create_order ← الخادم يحسب ويسجّل الطلب بنفسه', async () => {
  const { store, events } = await shop();
  let r = await step(store, null, 'اريد مادة اولية ب', fakeLlm([say('تمام، «مادة أولية ب» سعرها 1,000 وموجودة. شكد تريد؟')]));
  // الزبون كتب «١٠»؛ النموذج ردّ بمجموع من عنده بلا أداة
  r = await step(store, r.convId, '١٠', fakeLlm([say('تمام، 10 قطع من «مادة أولية ب» بـ 10 دينار. اكتبلي اسمك ورقمك وعنوانك حتى نثبت الطلب.')], {
    quote_order: { items: [{ name: 'مادة أولية ب', qty: 10 }] },
  }));
  assert.equal(r.text, 'طلبت 10 قطع من «مادة أولية ب»، القطعة بـ 1,000، المجموع 10,000 دينار بدون أجور التوصيل. انطيني اسمك ورقمك ومنطقتك حتى نثبت الطلب.');
  assert.ok((await store.getConversation(r.convId)).facts.cart, 'السلة محفوظة في الخادم');

  // الزبون يرسل بياناته مجردة؛ النموذج يحفظها ويقول «تمام» بلا create_order
  r = await step(store, r.convId, 'جهاد القيارة 07705252906', fakeLlm([tool('save_customer_info', { name: 'جهاد', address: 'القيارة' }), say('تمام، جهاد القيارة 07705252906.')]));
  assert.ok(r.orderId, 'الطلب سُجّل');
  assert.match(r.text, /^تم تسجيل طلبك يا جهاد\./);
  assert.match(r.text, /المجموع 10,000 دينار بدون أجور التوصيل/);
  const [o] = await store.listOrders('S1');
  assert.equal(o.phone, '07705252906');
  assert.equal(o.address, 'القيارة');
  assert.deepEqual(o.items.map((i) => [i.name, i.qty, i.unit_price]), [['مادة أولية ب', 10, 1000]]);
  assert.deepEqual(events, [['S1', 'order']], 'حدث فوري للبرنامج');
  assert.equal((await store.getConversation(r.convId)).facts.cart, undefined, 'السلة تُفرغ بعد الطلب');

  // رسالة لاحقة لا تكرر الطلب
  r = await step(store, r.convId, 'شكرا', fakeLlm([say('تدلل عيوني')]));
  assert.equal(r.orderId, undefined);
  assert.equal((await store.listOrders('S1')).length, 1);
});

test('بلا سلة: سؤال «نثبت الطلب» ثم البيانات ← استخراج مُلزَم للمواد ثم تسجيل', async () => {
  const { store } = await shop();
  let r = await step(store, null, 'اريد 3 من مادة أولية ب', fakeLlm([say('تدلل، انطيني اسمك ورقمك ومنطقتك حتى نثبت الطلب.')]));
  r = await step(store, r.convId, 'علي\n07701234567\nالكرادة', fakeLlm([tool('save_customer_info', { name: 'علي', address: 'الكرادة' }), say('تمام')], {
    create_order: { items: [{ name: '«مادة أولية ب»', qty: 3 }] },
  }));
  assert.ok(r.orderId);
  assert.match(r.text, /3 قطع من «مادة أولية ب»، القطعة بـ 1,000، المجموع 3,000/);
});

test('«تمام» بعد سؤال عن مادة أخرى لا تسجّل طلباً من سلة قديمة', async () => {
  const { store } = await shop();
  let r = await step(store, null, 'علي 07701234567 الكرادة', fakeLlm([tool('save_customer_info', { name: 'علي', address: 'الكرادة' }), say('هلا علي')]));
  r = await step(store, r.convId, 'اريد 2 مادة أولية أ', fakeLlm([tool('quote_order', { items: [{ id: 1, qty: 2 }] }), say('طلبت قطعتين… أثبتلك الطلب؟')]));
  r = await step(store, r.convId, 'وبيش مادة أولية ب؟', fakeLlm([say('سعرها 1,000 وموجودة.')]));
  r = await step(store, r.convId, 'تمام', fakeLlm([say('تدلل')]));
  assert.equal(r.orderId, undefined);
  assert.equal((await store.listOrders('S1')).length, 0);
  // أما «اي» رداً على «أثبتلك الطلب؟» فتسجّل
  await store.addMessage(r.convId, 'assistant', 'أثبتلك طلب القطعتين؟');
  r = await step(store, r.convId, 'اي', fakeLlm([say('تمام')]));
  assert.ok(r.orderId);
});

test('اسم مادة يطابق مادتين لا يُخمَّن', async () => {
  const { store } = await shop();
  let r = await step(store, null, 'اريد مادة', fakeLlm([say('عدنا مادة أولية أ وب. شكد تريد وأي وحدة؟')]));
  r = await step(store, r.convId, '5', fakeLlm([say('5 بـ 5 دينار')], { quote_order: { items: [{ name: 'مادة أولية', qty: 5 }] } }));
  assert.equal(r.text, '5 بـ 5 دينار', 'لا استبدال حين لا تتحدد المادة');
});
