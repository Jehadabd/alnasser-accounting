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

// ── الحادثة 14 ديسمبر: «6 ملم اردني» من القائمة صار طلب متر واحد، ثم «لا اريد ١٠٠ متر» ضاع ──
async function wires() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', {
    products: [
      { id: 11, name: 'سلك 6 ملم اردني', retail: 400, qty: 5000, unit: 'meter' },
      { id: 12, name: 'سلك 10 ملم اردني', retail: 700, qty: 5000, unit: 'meter' },
      { id: 13, name: 'سلك 6 ملم تركي', retail: 350, qty: 5000, unit: 'meter' },
    ],
    full: true,
  });
  const r0 = await store.recordInbound({ shopId: 'S1', platform: 'messenger', channelId: 'P', userId: 'U1', text: 'عدكم اسلاك' });
  await store.mergeFacts(r0.convId, { name: 'جهاد', phone: '07705252906', address: 'القيارة' });
  await store.addMessage(r0.convId, 'assistant', 'عندنا 3 أنواع:\n- سلك 6 ملم اردني\n- سلك 10 ملم اردني\n- سلك 6 ملم تركي\nشنو القياس أو المنشأ اللي تريده بالضبط؟');
  return { store, convId: r0.convId };
}

test('اختيار «6 ملم اردني» من القائمة ليس كمية: لا يُفترض متر واحد', async () => {
  const { store, convId } = await wires();
  const r = await step(store, convId, '6 ملم اردني', fakeLlm([say('«سلك 6 ملم اردني» سعر المتر 400 دينار. شكد متر تريد؟')], {
    quote_order: { items: [{ id: 11, qty: 1 }] },
  }));
  assert.equal(r.text, '«سلك 6 ملم اردني» سعر المتر 400 دينار. شكد متر تريد؟');
});

test('«لا اريد ١٠٠ متر» بعد التسعير: تعديل للكمية للمادة نفسها حتى لو تاه النموذج', async () => {
  const { store, convId } = await wires();
  await store.addMessage(convId, 'user', '6 ملم اردني');
  await store.addMessage(convId, 'assistant', 'طلبت متر واحد من «سلك 6 ملم اردني» بـ 400، المجموع 400 دينار بدون أجور التوصيل. أثبتلك الطلب؟');
  const llm = fakeLlm([say('ممكن توضحلي شنو تحتاج بالضبط؟')], { quote_order: { items: [{ id: 11, qty: 100 }] } });
  const r = await step(store, convId, 'لا اريد ١٠٠ متر', llm);
  assert.match(r.text, /^طلبت 100 متر من «سلك 6 ملم اردني»، المتر بـ 400، المجموع 40,000 دينار بدون أجور التوصيل\. أثبتلك الطلب؟$/);
  assert.equal(r.orderId, undefined, '«لا» ليست موافقة: لا طلب قبل تأكيده');
});

test('statedQty: القياس واسم المادة ليسا كمية، والأرقام العربية والكلمات كمية', async () => {
  const { statedQty } = await import('../src/agent/agent.js');
  const names = ['سلك 6 ملم اردني', 'قاطع 32 امبير', 'كيبل 4×4 فنار'];
  assert.equal(statedQty('6 ملم اردني', names), false);
  assert.equal(statedQty('سلك 6 ملم', []), false);
  assert.equal(statedQty('قاطع 32', names), false);
  assert.equal(statedQty('كيبل 4×4 فنار', names), false);
  assert.equal(statedQty('لا اريد ١٠٠ متر', names), true);
  assert.equal(statedQty('١٠', names), true);
  assert.equal(statedQty('10 من سلك 6 ملم اردني', names), true);
  assert.equal(statedQty('اريد عشرين متر', names), true);
  assert.equal(statedQty('كيبل 4×4 فنار 10 امتار', names), true);
});

test('التدفق كما يريده صاحب المحل: قائمة ← «6 ملم اردني» ← سؤال الكمية ← «10 متر» ← 4,000 ← «ثبت الطلب» يسجّل', async () => {
  const { store, convId } = await wires();
  // يختار من القائمة: النموذج يحدد المادة ويسأل عن الكمية، والخادم لا يفترض متراً واحداً
  let r = await step(store, convId, '6 ملم اردني', fakeLlm([say('«سلك 6 ملم اردني» المتر بـ 400 دينار. شكد متر تريد؟')], {
    quote_order: { items: [{ id: 11, qty: 1 }] },
  }));
  assert.equal(r.text, '«سلك 6 ملم اردني» المتر بـ 400 دينار. شكد متر تريد؟');
  // يكتب الكمية: النموذج ذكر مجموعاً من عنده، والخادم يحسبه من سعر المحل
  r = await step(store, convId, '10 متر', fakeLlm([say('تمام، 10 متر بـ 4000 دينار. نثبت الطلب؟')], {
    quote_order: { items: [{ id: 11, qty: 10 }] },
  }));
  assert.equal(r.text, 'طلبت 10 أمتار من «سلك 6 ملم اردني»، المتر بـ 400، المجموع 4,000 دينار بدون أجور التوصيل. أثبتلك الطلب؟');
  assert.equal((await store.listOrders('S1')).length, 0, 'لا طلب قبل الموافقة');
  // يوافق: الطلب يُسجَّل فعلاً
  r = await step(store, convId, 'ثبت الطلب', fakeLlm([say('تمام')]));
  assert.ok(r.orderId);
  assert.match(r.text, /^تم تسجيل طلبك يا جهاد\.\nطلبت 10 أمتار من «سلك 6 ملم اردني»، المتر بـ 400، المجموع 4,000 دينار/);
  const [o] = await store.listOrders('S1');
  assert.deepEqual(o.items.map((i) => [i.name, i.qty, i.unit_price]), [['سلك 6 ملم اردني', 10, 400]]);
});
