// الموظف لا يكرر رده ولا يقول «ماكو» لمادة موجودة: بحث تلقائي بكلام الزبون، ونظرة عامة للسؤال العام، ومراجعة الرد.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { reply, groundTurn, replyProblem } from '../src/agent/agent.js';
import { runTool } from '../src/agent/tools.js';
import { freshStore } from './helpers.js';

async function shop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  const products = [...Array(12)].map((_, i) => ({ id: i + 1, name: `مادة البيع ${i + 1}`, retail: 1, qty: 1000, category: 'مواد البيع' }));
  products.push({ id: 14, name: 'مادة أولية أ', retail: 1, qty: 996124, category: 'مواد أولية' }, { id: 15, name: 'مادة أولية ب', retail: 2, qty: 0, category: 'مواد أولية' });
  await store.syncCatalog('S1', { products, full: true });
  return store;
}

async function convWith(store, lines) {
  let convId;
  for (const [role, text] of lines) {
    if (role === 'user') ({ convId } = await store.recordInbound({ shopId: 'S1', platform: 'facebook', channelId: 'P1', userId: 'U1', userName: 'x', text }));
    else await store.addMessage(convId, 'assistant', text);
  }
  return store.getConversation(convId);
}

const fakeLlm = (answers) => {
  const seen = [];
  return {
    seen,
    chat: async ({ messages }) => {
      seen.push(JSON.parse(JSON.stringify(messages)));
      const a = answers[Math.min(seen.length - 1, answers.length - 1)];
      return { model: 'm', message: typeof a === 'string' ? { role: 'assistant', content: a } : a };
    },
  };
};

const NO = 'ماكو «مادة أولية أ» عندنا هسه.';

test('ما في الصورة: «اريد مادة ا» بعد ردود «ماكو» مكررة ← بحث تلقائي ثم مراجعة الرد', async () => {
  const store = await shop();
  const conv = await convWith(store, [['user', 'و ا'], ['assistant', NO], ['user', 'اريد مادة ا']]);
  const llm = fakeLlm([NO, 'تدلل عيوني، «مادة أولية أ» موجودة بـ 1 دينار. كم قطعة تريد؟']);
  const out = await reply({ store, llm, conv, settings: {} });
  assert.match(out.text, /موجودة بـ 1 دينار/);
  const firstUser = llm.seen[0].at(-1).content;
  assert.match(firstUser, /بحث تلقائي/);
  assert.match(firstUser, /مادة أولية أ/);
  assert.equal(llm.seen.length, 2, 'مراجعة واحدة فقط');
  assert.match(llm.seen[1].at(-1).content, /مكرر حرفياً/);
});

test('السؤال العام «شنو المواد الي عدكم» ← نظرة على الأقسام ومواد متوفرة بلا كميات', async () => {
  const store = await shop();
  const conv = await convWith(store, [['user', 'شنو المواد الي عدكم']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: {}, history: await store.recentMessages(conv.id, 8) });
  assert.match(g.note, /سؤالاً عاماً/);
  assert.match(g.note, /مواد أولية/);
  assert.match(g.note, /مادة أولية أ/);
  assert.doesNotMatch(g.note, /مادة أولية ب/, 'غير المتوفرة لا تُعرض');
  assert.doesNotMatch(g.note, /996124|qty/);
  const b = await runTool('browse_products', { category: 'اولية' }, { store, shopId: 'S1', settings: {} });
  assert.deepEqual(b.result.examples.map((p) => p.id), [14]);
});

test('لا بحث تلقائي لرسالة كمية أو موافقة أو بيانات، ولا مراجعة لرد سليم', async () => {
  for (const t of ['10', 'اي', 'تمام']) {
    const store = await shop();
    const conv = await convWith(store, [['user', t]]);
    assert.equal(await groundTurn({ store, shopId: 'S1', settings: {}, history: await store.recentMessages(conv.id, 8) }), null, t);
  }
  const history = [{ role: 'user', content: 'بيش مادة البيع 1' }];
  assert.equal(replyProblem({ text: 'هلا بيك، بـ 1 دينار', history, ground: { anyOk: true }, used: new Set() }), null);
  assert.match(replyProblem({ text: 'ماكو هسه', history, ground: { anyOk: true }, used: new Set() }), /وجد مواد متوفرة/);
  assert.equal(replyProblem({ text: 'ماكو هسه', history, ground: { anyOk: true }, used: new Set(['search_products']) }), null, 'بحث النموذج بنفسه');
});

test('ما في الصورة الثانية: «ماكو» مكررة 4 مرات ← النموذج يرى نسخة واحدة، ومع الإصرار سياق نظيف ثم لا ترسل النسخة أبداً', async () => {
  const lines = [];
  for (const u of ['اريد مادة ا', 'شنو المواد الي عدكم', 'شنو عدكم هيه مواد']) lines.push(['user', u], ['assistant', NO]);
  lines.push(['user', 'عدكم وايرات']);
  const good = 'ماكو وايرات بموادنا حالياً. شنو غيرها تحتاج؟';

  let store = await shop();
  let conv = await convWith(store, lines);
  let llm = fakeLlm([NO, NO, good]);
  let out = await reply({ store, llm, conv, settings: {} });
  assert.equal(out.text, good);
  const seen0 = llm.seen[0].filter((m) => m.role === 'assistant').map((m) => m.content);
  assert.deepEqual(seen0, [NO], 'الرد المكرر يظهر للنموذج مرة واحدة');
  assert.equal(llm.seen.length, 3);
  const third = llm.seen[2];
  assert.equal(third.filter((m) => m.role === 'assistant').length, 0, 'الإعادة الثانية بلا ردود سابقة');
  assert.match(third.at(-2).content, /عدكم وايرات/);
  assert.match(third.at(-1).content, /حُذفت/);

  store = await shop();
  conv = await convWith(store, lines);
  llm = fakeLlm([NO]);
  out = await reply({ store, llm, conv, settings: {} });
  assert.notEqual(out.text, NO, 'لا يُرسل الرد المكرر حرفياً');
  assert.match(out.text, /اسم المادة/);
  const kinds = (await store.db.prepare('SELECT kind FROM agent_errors').all()).results.map((r) => r.kind);
  assert.deepEqual(kinds, ['reply_retry', 'reply_retry', 'reply_blocked']);
});

test('cleanHistory: يحذف تكرار رد المحل ويدمج رسائل الطرف الواحد المتتالية', async () => {
  const { cleanHistory } = await import('../src/agent/agent.js');
  const h = [
    { role: 'user', content: 'a' }, { role: 'assistant', content: NO },
    { role: 'user', content: 'b' }, { role: 'assistant', content: NO },
    { role: 'user', content: 'c' }, { role: 'assistant', content: 'تدلل' },
  ];
  assert.deepEqual(cleanHistory(h), [
    { role: 'user', content: 'a' }, { role: 'assistant', content: NO },
    { role: 'user', content: 'b\nc' }, { role: 'assistant', content: 'تدلل' },
  ]);
});

const INVENTED = 'هلا بيك 🌹 عدنا أقسام: إكسسوارات، أدوات منزلية، أدوات مكتبية، أدوات صحية. شنو تحتاج بالضبط؟';

async function plainShop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'دش اسيا', retail: 15000, qty: 5 },
      { id: 2, name: 'مادة الشاشات 1', retail: 2000, qty: 9 },
    ],
    full: true,
  });
  return store;
}

test('«عدكم دشات» يجد «دش اسيا» (جمع بـ«ات» من 4 حروف)', async () => {
  const { searchTerms } = await import('../src/util.js');
  assert.ok(searchTerms('دشات')[0].some((f) => f.t === 'دش'));
  const store = await plainShop();
  const conv = await convWith(store, [['user', 'عدكم دشات']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: {}, history: await store.recentMessages(conv.id, 8) });
  assert.match(g.note, /دش اسيا/);
  assert.equal(g.anyOk, true);
});

test('ما في الصورة الثالثة: محل بلا أقسام والنموذج يخترع أقساماً ← إعادة، ومع الإصرار رد آمن بلا أقسام', async () => {
  let store = await plainShop();
  let conv = await convWith(store, [['user', 'عدكم وايرات']]);
  const good = 'ماكو وايرات حالياً، بس عدنا «دش اسيا» بـ 15,000. تحتاج شي؟';
  let llm = fakeLlm([INVENTED, good]);
  let out = await reply({ store, llm, conv, settings: {} });
  assert.equal(out.text, good);
  assert.match(llm.seen[0].at(-1).content, /لم يقسّم مواده/, 'البحث التلقائي يقول إن المحل بلا أقسام');
  assert.match(llm.seen[1].at(-1).content, /لم يقسّم مواده إلى أقسام أصلاً/);

  store = await plainShop();
  conv = await convWith(store, [['user', 'عدكم وايرات']]);
  llm = fakeLlm([INVENTED]);
  out = await reply({ store, llm, conv, settings: {} });
  assert.doesNotMatch(out.text, /أقسام|إكسسوارات/);
  const kinds = (await store.db.prepare('SELECT kind FROM agent_errors').all()).results.map((r) => r.kind);
  assert.deepEqual(kinds, ['reply_retry', 'reply_retry', 'reply_blocked']);
});

test('محل له أقسام: رد بأقسام مخترعة يُرفض، والرد الآمن يذكر الأقسام الحقيقية فقط', async () => {
  const store = await shop();
  const conv = await convWith(store, [['user', 'شنو عدكم']]);
  const llm = fakeLlm([INVENTED]);
  const out = await reply({ store, llm, conv, settings: {} });
  assert.match(out.text, /مواد البيع|مواد أولية/);
  assert.doesNotMatch(out.text, /إكسسوارات/);
  assert.equal(replyProblem({ text: 'عدنا أقسام: مواد البيع ومواد أولية', history: [{ role: 'user', content: 'شنو عدكم' }], ground: { cats: ['مواد البيع', 'مواد أولية'] }, used: new Set() }), null);
});

test('ما في الصورة الرابعة: «ومواد اوليه» وعندنا مادتان ← لا طلب بيانات محفوظة، بل قائمة الأسماء', async () => {
  const ASK = 'تبي تسجل طلب؟ انطيني اسمك ورقمك والمنطقة، عيوني.';
  const twoRaw = async () => {
    const { store } = freshStore();
    await store.ensureShop('S1');
    await store.syncCatalog('S1', {
      products: [
        { id: 14, name: 'مادة أولية أ', retail: 1, qty: 996124 },
        { id: 15, name: 'مادة أولية ب', retail: 1, qty: 998062 },
        { id: 1, name: 'مادة البيع 1', retail: 1, qty: 1000 },
      ],
      full: true,
    });
    return store;
  };
  let store = await twoRaw();
  let conv = await convWith(store, [['user', 'ومواد اوليه']]);
  conv = { ...conv, facts: { name: 'جهاد', phone: '07705252906', address: 'القيارة' } };
  const good = 'اكو عدنا «مادة أولية أ» و«مادة أولية ب»، كل وحدة بـ 1 دينار. أي وحدة تريد؟';
  let llm = fakeLlm([ASK, good]);
  let out = await reply({ store, llm, conv, settings: {} });
  assert.equal(out.text, good);
  assert.match(llm.seen[1].at(-1).content, /مادة أولية أ.*مادة أولية ب/);

  store = await twoRaw();
  conv = await convWith(store, [['user', 'ومواد اوليه']]);
  llm = fakeLlm([ASK]);
  out = await reply({ store, llm, conv, settings: {} });
  assert.match(out.text, /- مادة أولية أ\n- مادة أولية ب\nأي وحدة تقصد؟/, 'القائمة بالأسماء فقط بلا أسعار (طلب صاحب المحل)');

  // طلب بيانات محفوظة أصلاً يُعاد توليده
  const facts = { name: 'جهاد', phone: '0770', address: 'القيارة' };
  assert.match(replyProblem({ text: ASK, history: [{ role: 'user', content: 'شكرا' }], ground: null, used: new Set(), facts }), /محفوظة/);
  assert.equal(replyProblem({ text: ASK, history: [{ role: 'user', content: 'شكرا' }], ground: null, used: new Set(), facts: {} }), null);
});

test('ما في الصورة الخامسة: النموذج بحث بنفسه وقال «ماكو مواد أولية» وعندنا مادتان ← إعادة، ومع الإصرار قائمة الأسماء', async () => {
  const opts = [{ name: 'مادة أولية أ', retail: 1000 }, { name: 'مادة أولية ب', retail: 2000 }];
  const history = [{ role: 'user', content: 'عدكم مواد اولية' }];
  const NO = 'ماكو «مواد أولية» عندنا هسه.\n\nتقدر تكتبلي اسم المادة أو ترسل لي رابط المنشور؟';
  assert.match(replyProblem({ text: NO, history, ground: { anyOk: true, options: opts }, used: new Set(['search_products']) }), /غير موجودة/);
  assert.match(replyProblem({ text: NO, history, ground: { anyOk: true, options: opts.slice(0, 1) }, used: new Set(['search_products']) }), /غير موجودة/, 'مادة واحدة تكفي');
  assert.equal(replyProblem({ text: 'ماكو مادة أولية أ هسه، بس اكو مادة أولية ب', history, ground: { anyOk: true, options: opts }, used: new Set(['search_products']) }), null, 'ذكر المواد بأسمائها');
  assert.equal(replyProblem({ text: 'اكو مادة أولية أ بـ 1000 ومادة أولية ب بـ 2000، أي وحدة؟', history, ground: { anyOk: true, options: opts }, used: new Set(['search_products']) }), null);
});

test('النموذج استدعى browse_products بنفسه ثم اخترع أقساماً ← يُرفض، والرد الآمن يعرض مواد بأسعارها', async () => {
  const ground = { anyOk: true, cats: [], examples: [{ name: 'مادة البيع 1', retail: 500 }, { name: 'مادة البيع 2', retail: 750 }] };
  const BAD = 'هلا بيك 🌹 عدنا أقسام: إكسسوارات، أدوات منزلية، أدوات مكتبية.\n\nشنو تحتاج بالضبط؟';
  assert.match(replyProblem({ text: BAD, history: [{ role: 'user', content: 'شنو المواد الي عدكم' }], ground, used: new Set(['browse_products']) }), /لم يقسّم/);
});

// الحالة الحقيقية (14 ديسمبر): زبون كتب «عدكم بلك سويچ» بالچ، والمواد كلها كميتها 0 لأن المحل
// يبيع بلا متابعة كمية («السماح ببيع المنتجات النافذة»)، فقال الموظف «ماكو».
async function noStockShop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  const names = ['بلك سويج 13A OTG  ابيض', 'بلك سويج  16A جوكر كورلن', 'بلك سويج 13A أسيا أسود', 'سويج واحد خط فنار ابيض', 'سيمنس 3×2,5 بيرلي'];
  await store.syncCatalog('S1', { products: names.map((name, i) => ({ id: i + 1, name, retail: 1500 + i, qty: 0 })), full: true });
  return store;
}

test('بلا متابعة كمية: «عدكم بلك سويچ» (بالچ) يجد البلكات متوفرة، وبدون الإعداد تبقى «غير متوفر»', async () => {
  const store = await noStockShop();
  const conv = await convWith(store, [['user', 'عدكم بلك سويچ']]);
  const history = await store.recentMessages(conv.id, 8);
  const off = await groundTurn({ store, shopId: 'S1', settings: {}, history });
  assert.equal(off.anyOk, false, 'الكمية 0 في طريقة الكمية = غير متوفر (السلوك القديم)');
  assert.match(off.note, /بلك سويج 13A OTG/, 'البحث وجدها رغم الچ: المشكلة لم تكن في البحث');

  const on = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history });
  assert.equal(on.anyOk, true);
  assert.deepEqual(on.options.map((o) => o.name).sort(), ['بلك سويج  16A جوكر كورلن', 'بلك سويج 13A OTG  ابيض', 'بلك سويج 13A أسيا أسود'].sort());
  assert.doesNotMatch(on.note, /غير متوفر/);

  // والسؤال العام يعرض مواد حقيقية بدل «لا شيء متوفر»
  const conv2 = await convWith(store, [['user', 'شنو المواد الي عدكم']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history: await store.recentMessages(conv2.id, 8) });
  assert.match(g.note, /سيمنس|بلك سويج/);
});

test('بلا متابعة كمية: الرد «ماكو» لمادة وجدها البحث يُرفض ويُعاد', async () => {
  const store = await noStockShop();
  const conv = await convWith(store, [['user', 'عدكم بلك سويچ']]);
  const llm = fakeLlm(['ماكو «بلك سويچ» عندنا حالياً.', 'اكو عدنا بلك سويج 13A OTG ابيض بـ 1,500 دينار، وغيره. أي نوع تريد؟']);
  const out = await reply({ store, llm, conv, settings: { sellOutOfStock: true } });
  assert.match(out.text, /اكو عدنا بلك سويج/);
  assert.equal(llm.seen.length, 2);
});

// الحالة الحقيقية (14 ديسمبر، 11:01): «عدكم بلك سويج» والمحل فيه أكثر من 40 نوعاً، فعرض الموظف 5 فقط كأنها كل ما عنده.
import { LIST, expandList, listLines } from '../src/agent/agent.js';
import { splitMessage } from '../src/util.js';

const BRANDS = ['فنار رصاصي', 'فنار ابيض', 'أسيا رصاصي', 'أسيا أسود', 'كورلن', 'جسور اسود', 'BLT اسود', 'OTG ابيض', 'OTG ذهبي', 'GOLD', 'ريفال', 'عماني ابيض'];
async function manySwitches() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  const products = [];
  let id = 1;
  for (const b of BRANDS) for (const amp of ['13A', '16A جوكر', 'طابقين']) products.push({ id: id++, name: `بلك سويج ${amp} ${b}`, retail: 1433.36 + id * 100, qty: 0 });
  products.push({ id: id++, name: 'راس بلك كوانتا', retail: 6000, qty: 0 }, { id: id++, name: 'سويج واحد خط فنار ابيض', retail: 900, qty: 0 });
  await store.syncCatalog('S1', { products, full: true });
  return store;
}

test('«عدكم بلك سويج» و36 نوعاً: البحث يعطي كل الأنواع لا أول 5، والرمز يصير القائمة الكاملة بالأسماء', async () => {
  const store = await manySwitches();
  const conv = await convWith(store, [['user', 'عدكم بلك سويچ']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history: await store.recentMessages(conv.id, 8) });
  assert.equal(g.list.length, 36, 'كل البلك سويجات، لا راس البلك ولا السويج وحده');
  assert.ok(g.list.every((o) => o.name.startsWith('بلك سويج')));
  assert.deepEqual(g.list.map((o) => o.pid), [...g.list.map((o) => o.pid)].sort((a, b) => a - b), 'بترتيب صاحب المحل');
  assert.match(g.note, /36/);
  assert.ok(g.note.includes(LIST.MARK));

  const llm = fakeLlm([`أكو عيوني، عدنا 36 نوع بلك سويج:\n${LIST.MARK}\nأي نوع تريده؟`]);
  const out = await reply({ store, llm, conv, settings: { sellOutOfStock: true } });
  assert.equal(out.text.split('\n').filter((l) => l.startsWith('- بلك سويج')).length, 36);
  assert.doesNotMatch(out.text, /\d,\d{3}|دينار/, 'القائمة بالأسماء فقط؛ السعر حين يختار نوعاً');
  assert.doesNotMatch(out.text, /\{\{/);
});

test('النموذج اختار 5 أنواع من 36 كأنها كل ما عندنا ← يُعاد، وإن أصر فالقائمة الكاملة', async () => {
  const store = await manySwitches();
  const conv = await convWith(store, [['user', 'عدكم بلك سويچ']]);
  const five = `أكو عيوني، عدنا أكثر من نوع:\n${['13A فنار رصاصي', '13A فنار ابيض', '13A كورلن', '13A GOLD', '13A ريفال'].map((n) => `- بلك سويج ${n}`).join('\n')}\nأي نوع تقصده؟`;
  const llm = fakeLlm([five, five, five]);
  const out = await reply({ store, llm, conv, settings: { sellOutOfStock: true } });
  assert.equal(llm.seen.length, 3, 'إعادتان ثم الرد الآمن');
  assert.match(JSON.stringify(llm.seen[1]), /عرضت 5 منها فقط/);
  assert.equal(out.text.split('\n').filter((l) => l.startsWith('- بلك سويج')).length, 36);
});

test('سؤال عن نوع محدد: لا قائمة طويلة، والرمز بلا قائمة يُحذف', async () => {
  const store = await manySwitches();
  const conv = await convWith(store, [['user', 'بلك سويج 16A جوكر كورلن شكد']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history: await store.recentMessages(conv.id, 8) });
  assert.equal(g.list, undefined, 'نوع واحد يطابق: يجاوبه النموذج مباشرة');
  assert.equal(expandList(`سعره 2,000\n${LIST.MARK}`, g), 'سعره 2,000');
  // بدون متابعة كمية مفعلة والكمية 0: لا قائمة «متوفرة»
  const g2 = await groundTurn({ store, shopId: 'S1', settings: {}, history: await store.recentMessages((await convWith(store, [['user', 'عدكم بلك سويج']])).id, 8) });
  assert.equal(g2.list, undefined);
});

test('رد أطول من حد ماسنجر يُقسم على رسائل عند نهايات الأسطر بلا فقد', () => {
  const lines = [...Array(80)].map((_, i) => `- بلك سويج 13A نوع رقم ${i} — ${1000 + i}`);
  const text = `عدنا 80 نوع:\n${lines.join('\n')}\nأي نوع تريده؟`;
  const parts = splitMessage(text, 1900);
  assert.ok(parts.length >= 2);
  assert.ok(parts.every((p) => p.length <= 1900));
  assert.equal(parts.join('\n'), text);
  assert.deepEqual(splitMessage('قصير'), ['قصير']);
  const long = 'كلمة '.repeat(600).trim();
  assert.ok(splitMessage(long, 1900).every((p) => p.length <= 1900));
  assert.equal(listLines([{ name: 'بلك  سويج  A', retail: 1433.36 }, { name: 'ب', retail: 0 }], true), '- بلك سويج A\n- ب\n- وأنواع ثانية بعد، اكتبلي الماركة أو الأمبير وأدزلك أسعارها');
});

// الحالة الحقيقية (14 ديسمبر، 11:04): بعد قائمة البلك سويجات كتب الزبون «فنار رصاصي»، فبحث الموظف في كل المحل
// وعرض سوكت دش وسويجات فنار رصاصي مع «عذراً». الصحيح: «فنار رصاصي» اختيار من القائمة نفسها.
import { listedNames, matchListed } from '../src/agent/agent.js';

const SHOWN = 'أكو عيوني، عدنا أكثر من نوع:\n\n- بلك سويج 13A فنار رصاصي — 3,100\n- بلك سويج 13A ريفال — 1,433\n- بلك سويج 13A كورلن — 1,550\n- بلك سويج GOLD 13A — 5,000\n- بلك سويج حماية BG — 13,000\n\nأي نوع تقصده؟';

test('أسماء قائمة الرد السابق بلا أسعار، ومطابقة جواب الزبون عليها', () => {
  assert.deepEqual(listedNames(SHOWN), ['بلك سويج 13A فنار رصاصي', 'بلك سويج 13A ريفال', 'بلك سويج 13A كورلن', 'بلك سويج GOLD 13A', 'بلك سويج حماية BG']);
  const names = listedNames(SHOWN);
  assert.deepEqual(matchListed(names, 'فنار رصاصي'), ['بلك سويج 13A فنار رصاصي']);
  assert.deepEqual(matchListed(names, 'اريد الفنار الرصاصي'), ['بلك سويج 13A فنار رصاصي'], '«الـ» والحشو لا يمنعان');
  assert.deepEqual(matchListed(names, 'gold'), ['بلك سويج GOLD 13A']);
  assert.deepEqual(matchListed(names, 'عدكم بلك سويج'), [], 'إعادة سؤاله العام ليست اختياراً');
  assert.deepEqual(matchListed(names, 'عدكم كيبل'), []);
  assert.deepEqual(matchListed(['بلك سويج 13Aفنار رصاصي', 'بلك سويج 16A جوكر فنار رصاصي', 'بلك سويج 13A كورلن'], 'فنار رصاصي').length, 2, 'بلا مسافة بعد 13A');
});

async function fanarShop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  const names = ['بلك سويج 13Aفنار رصاصي', 'بلك سويج 13A ريفال', 'بلك سويج  13A كورلن', 'بلك سويج GOLD 13A', 'بلك سويج حماية BG',
    'سوكت دش فنار رصاصي', 'سويج واحد خط فنار رصاصي', 'سويج اثنين خط فنار رصاصي', 'بلك سويج 16A جوكر فنار رصاصي'];
  await store.syncCatalog('S1', { products: names.map((name, i) => ({ id: i + 1, name, retail: 3100 + i * 100, qty: 0 })), full: true });
  return store;
}

test('«فنار رصاصي» بعد القائمة ← المادة الوحيدة المطابقة من القائمة نفسها، يؤكدها ثم يسأل كم قطعة', async () => {
  const store = await fanarShop();
  const conv = await convWith(store, [['user', 'عدكم بلك سويج'], ['assistant', SHOWN], ['user', 'فنار رصاصي']]);
  const history = await store.recentMessages(conv.id, 8);
  const g = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history });
  assert.deepEqual(g.picked.map((o) => o.name), ['بلك سويج 13Aفنار رصاصي'], 'لا سوكت الدش ولا السويجات ولا جوكر 16A (لم يكن في القائمة)');
  assert.match(g.note, /يختار من القائمة التي في ردك السابق/);
  assert.match(g.note, /كم قطعة/);
  assert.doesNotMatch(g.note, /سوكت دش/);

  // النموذج أصر على قائمة أخرى ← الرد الآمن: سؤال التأكيد بالاسم والسعر
  const llm = fakeLlm(['عذراً، بالنسبة لـ «فنار رصاصي» المتوفر عندنا هو هاي الأنواع:\n- سوكت دش فنار رصاصي\n- سويج واحد خط فنار رصاصي\nأي نوع تقصده؟']);
  const out = await reply({ store, llm, conv, settings: { sellOutOfStock: true } });
  assert.equal(out.text, 'تقصد «بلك سويج 13Aفنار رصاصي»؟ سعرها 3,100 دينار.');
});

test('جواب يطابق نوعين من القائمة ← الاثنين بالأسماء فقط', async () => {
  const store = await fanarShop();
  const shown = '- بلك سويج 13A فنار رصاصي\n- بلك سويج 16A جوكر فنار رصاصي\n- بلك سويج 13A كورلن\nأي نوع تريده؟';
  const conv = await convWith(store, [['user', 'عدكم بلك سويج'], ['assistant', shown], ['user', 'الفنار']]);
  const g = await groundTurn({ store, shopId: 'S1', settings: { sellOutOfStock: true }, history: await store.recentMessages(conv.id, 8) });
  assert.deepEqual(g.picked.map((o) => o.name).sort(), ['بلك سويج 13Aفنار رصاصي', 'بلك سويج 16A جوكر فنار رصاصي'].sort());
  assert.match(g.note, /أسماءها فقط/);
});
