// تجربة صديق صاحب المحل (14 ديسمبر): 4 رسائل فشلت لأن الخادم قرر قبل أن يفكر النموذج.
// هنا الرسائل نفسها بأسماء مواد المحل الحقيقية، وصيغ عراقية أخرى، وأدوات البحث التي يفكر بها النموذج بنفسه.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { TYPE_PROMPT, JUDGE_PROMPT, findTypes, nearWord, smartSearch } from '../src/agent/smart_search.js';
import { groundTurn, iraqiOpening, replyProblem, reply, PROMISE, LIST } from '../src/agent/agent.js';
import { runTool, TOOL_SPECS } from '../src/agent/tools.js';
import { normalizeArabic, searchTerms } from '../src/util.js';
import { freshStore } from './helpers.js';

/** أسماء حقيقية من محل الكهربائيات: أسلاك بأنواع كثيرة، وملحقات أسلاك ليست أسلاكاً، ومواد أخرى. */
const NAMES = [
  'سيمنس 3×2,5 بيرلي', 'سيمنس 2×4 بيرلي', 'سيمنس 2×1,5 فنار', 'سيمنس 2×2,5 فنار', 'سيمنس 2×1,5 سويدي',
  'فلكس 2×1,5 بيرلي', 'فلكس 2×2,5 TRK', 'سنكل 1,5 ملم فنار احمر', 'سنكل 4 ملم اردني',
  'كيبل 4×10 فنار', 'كيبل 4×16 اردني', 'كيبل 2×4 بيرلي اسود', 'سلك 6 ملم تركي', 'سلك 16 ملم صيني',
  'واير دش فنار', 'واير انترنيت فنار Cat 6',
  'حامل كيبل 6 ملم', 'حامل كيبل 8 ملم', 'تري كيبل 16×16', 'بوتلس 4 ملم', 'بوتلس 1,5', 'ترمنل 10 ملم',
  'بلك سويج 13A فنار', 'سويج 1 خط فنار', 'سوكت 2 خط', 'كلوب 20 واط ليد', 'كلوب 40 واط',
];
const ITEMS = NAMES.map((name, i) => ({ id: i + 1, name, retail: 1000 * (i + 1), qty: 9 }));
const pidOf = (n) => ITEMS.find((x) => x.name === n).id;
/** أسماء مولَّدة خاطئة كما كانت على الخادم: «واير» على الحوامل والبوتلس والترمنل. */
const GEN = { 'حامل كيبل 6 ملم': ['كلبس واير'], 'بوتلس 4 ملم': ['نهايات وايرات'], 'بوتلس 1,5': ['واير'], 'ترمنل 10 ملم': ['كبس واير', 'سيمنس'] };

let n = 0;
async function shop() {
  const { store } = freshStore();
  const id = `F${++n}`;
  await store.ensureShop(id);
  await store.syncCatalog(id, { products: ITEMS, full: true });
  for (const [name, names] of Object.entries(GEN)) {
    await store.db
      .prepare('INSERT INTO product_notes (shop_id, pid, src, gen_desc, gen_names, tried_at, updated_at) VALUES (?, ?, ?, ?, ?, 0, 0)')
      .bind(id, pidOf(name), name, 'وصف', JSON.stringify(names))
      .run();
  }
  await store.reindexProducts(id, Object.keys(GEN).map(pidOf));
  return { store, id };
}

const WIRE = /^(سيمنس|كيبل|سلك|واير|سنكل|فلكس)( |$)/;
/**
 * نموذج حكم مزيف يفهم كما يفهم البائع: «واير» = كل الأسلاك، «كيبل» = الكيبل، «سمنز» = السيمنس.
 * حكم المواد (JUDGE_PROMPT) يختار أول 5 مرشحين: هذا ما كان يحدث للرسائل الثلاث قبل الإصلاح.
 */
function brain() {
  const calls = { type: 0, judge: 0 };
  return {
    calls,
    available: true,
    async chat({ messages }) {
      const user = String(messages[1]?.content ?? '');
      const said = normalizeArabic(user.match(/«([^»]*)»/)?.[1] ?? '');
      if (messages[0].content === TYPE_PROMPT) {
        calls.type++;
        const want = (k) =>
          (/واير/.test(said) && WIRE.test(k)) || (/كيبل|كابل/.test(said) && /^كيبل/.test(k)) || (/سمنز|سيمنس|سمنس|سيمنز/.test(said) && /^سيمنس/.test(k));
        const types = [...user.matchAll(/^(\d+): ([^(]+?) \(/gm)].filter((m) => want(m[2])).map((m) => Number(m[1]));
        return { model: 'm', message: { role: 'assistant', content: JSON.stringify({ types }) } };
      }
      if (messages[0].content === JUDGE_PROMPT) {
        calls.judge++;
        const ids = [...user.matchAll(/^(\d+): /gm)].map((m) => Number(m[1])).slice(0, 5);
        return { model: 'm', message: { role: 'assistant', content: JSON.stringify({ match: ids, close: [] }) } };
      }
      throw new Error('غير متوقع');
    },
  };
}

async function ground(store, id, text, llm = brain()) {
  const { convId } = await store.recordInbound({ shopId: id, platform: 'messenger', channelId: 'P', userId: `U${++n}`, text });
  return groundTurn({ store, llm, budget: { left: 2 }, shopId: id, settings: {}, history: await store.recentMessages(convId, 8) });
}

const names = (g) => (g?.list ?? []).map((o) => o.name);
const kinds = (g) => [...new Set(names(g).map((x) => x.split(' ')[0]))].sort();
const NOT_WIRES = /حامل|بوتلس|تري|ترمنل|بلك|سويج|سوكت|كلوب/;

test('nearWord: إملاء آخر وجمع بلا خلط الكلمات القصيرة', () => {
  assert.ok(nearWord('سمنز', 'سيمنس'));
  assert.ok(nearWord('سيمنز', 'سيمنس'));
  assert.ok(nearWord('كابل', 'كيبل'));
  assert.ok(nearWord('وايره', 'واير'));
  assert.ok(!nearWord('بلك', 'سلك'), 'الكلمات القصيرة بالتطابق فقط');
  assert.ok(!nearWord('سويج', 'سوكت'));
  assert.ok(!nearWord('سنكل', 'سركت'));
});

test('searchTerms: «الي/اللي» و«الموجود» ليست كلمات مادة، و«و» بعد كلمة مادة عطف', () => {
  const t = (s) => searchTerms(s).map((g) => g.map((f) => f.t));
  assert.deepEqual(t('شنو الوايرات الي عدكم').length, 1);
  assert.deepEqual(t('كيبلات شنو الموجود').length, 1);
  assert.ok(t('وايرات وسمنزات موجود عدكم؟')[1].includes('سمنز'));
  assert.ok(t('وايرات وسمنزات')[0].includes('واير'), '«وايرات» في أول الكلام تبقى كما هي');
  assert.ok(t('شكد مادت البيع واحد')[2].includes('1'), '«واحد» رقم لا «و» + «احد»');
});

test('رسالة صديقك 1 «كيبلات شنو الموجود»: قائمة الكيبلات، لا عينة عشوائية من المحل', async () => {
  const { store, id } = await shop();
  const g = await ground(store, id, 'كيبلات شنو الموجود');
  assert.equal(g.cats, undefined, 'لم تعد نظرة عامة على المحل');
  assert.deepEqual(kinds(g), ['كيبل']);
  assert.equal(names(g).length, 3);
  assert.ok(!names(g).some((x) => NOT_WIRES.test(x)));
});

test('رسالة صديقك 2 «وايرات وسمنزات موجود عدكم؟»: كل الأسلاك والسيمنس، بلا حدّ 5 وبلا ملحقات', async () => {
  const { store, id } = await shop();
  const llm = brain();
  const g = await ground(store, id, 'وايرات وسمنزات موجود عدكم؟', llm);
  assert.equal(llm.calls.judge, 0, 'لم يُختر أول 5 مرشحين');
  assert.deepEqual(kinds(g), ['سلك', 'سنكل', 'سيمنس', 'فلكس', 'كيبل', 'واير']);
  assert.equal(names(g).length, 16);
  assert.ok(!names(g).some((x) => NOT_WIRES.test(x)), 'لا حامل ولا بوتلس ولا ترمنل');
});

test('رسالة صديقك 3 «شنو الوايرات الي عدكم»: كل الأسلاك', async () => {
  const { store, id } = await shop();
  const g = await ground(store, id, 'شنو الوايرات الي عدكم');
  assert.equal(names(g).length, 16);
  assert.ok(!names(g).some((x) => NOT_WIRES.test(x)));
});

test('رسالة صديقك 4 «سيمنزات» (والأسماء «سيمنس»): كل السيمنس', async () => {
  const { store, id } = await shop();
  const g = await ground(store, id, 'سيمنزات');
  assert.deepEqual(kinds(g), ['سيمنس']);
  assert.equal(names(g).length, 5);
});

test('صيغ أخرى: «عدكم كابلات؟»، «والسمنز؟»، «اللي عدكم من السيمنس»، «شنو الموجود وايرات»', async () => {
  const { store, id } = await shop();
  assert.deepEqual(kinds(await ground(store, id, 'عدكم كابلات؟')), ['كيبل']);
  assert.deepEqual(kinds(await ground(store, id, 'والسمنز؟')), ['سيمنس']);
  assert.deepEqual(kinds(await ground(store, id, 'اللي عدكم من السيمنس')), ['سيمنس']);
  const w = await ground(store, id, 'شنو الموجود وايرات');
  assert.equal(names(w).length, 16);
});

test('«شنو عدكم» بلا اسم مادة: ما زالت نظرة عامة على المحل', async () => {
  const { store, id } = await shop();
  const g = await ground(store, id, 'شنو عدكم');
  assert.ok(g.examples.length > 0);
  assert.equal(g.list, undefined);
});

test('مادة محددة («سماعة بلوتوث اكس ناين»، «ضمان الكلوب») لا تستدعي حكم الأنواع: نموذج واحد أقل', async () => {
  const { store, id } = await shop();
  const llm = brain();
  await smartSearch({ store, llm, shopId: id, text: 'ضمان على الكلوب شكد' });
  await smartSearch({ store, llm, shopId: id, text: 'كلوب ليد بيرلي اخضر' });
  assert.equal(llm.calls.type, 0);
});

test('find_types يجد «سيمنس» من «سمنزات» ويقول كيف وجده؛ الأسماء المولَّدة تلميح فقط', async () => {
  const { store, id } = await shop();
  const r = await findTypes({ store, shopId: id, text: 'سمنزات' });
  assert.equal(r[0].type, 'سيمنس');
  assert.equal(r[0].by, 'name');
  assert.equal(r[0].count, 5);
  const w = await findTypes({ store, shopId: id, text: 'وايرات' });
  assert.equal(w.find((t) => t.type === 'حامل كيبل')?.by, 'search', 'الحامل وصل من الاسم المولَّد فقط');
});

test('أداتا النموذج: find_types ثم list_type_items تبني القائمة في الخادم، والأنواع الغريبة تُرفض', async () => {
  const { store, id } = await shop();
  assert.ok(TOOL_SPECS.some((t) => t.function.name === 'find_types'));
  assert.ok(TOOL_SPECS.some((t) => t.function.name === 'list_type_items'));
  const ctx = { store, shopId: id, settings: {}, conv: { id: 1, platform: 'test' } };
  const f = await runTool('find_types', { words: 'سمنزات' }, ctx);
  assert.equal(f.result.types[0].type, 'سيمنس');
  const l = await runTool('list_type_items', { types: ['سيمنس', 'كيبل', 'شي غريب'] }, ctx);
  assert.equal(l.result.count, 8);
  assert.deepEqual(l.result.unknown, ['شي غريب']);
  assert.match(l.result.hint, /\{\{القائمة\}\}/);
  assert.equal(ctx.list.list.length, 8);
  assert.ok(ctx.list.list[0].name.startsWith('سيمنس'), 'مرتبة بالنوع');
  assert.equal(JSON.stringify(l.result).includes('retail'), false, 'لا أسعار في قائمة الأنواع');
});

/** نموذج رد مزيف بالتسلسل: كل عنصر رسالة assistant (أو دالة على الرسائل). أحكام البحث بالدماغ المزيف. */
function chatScript(steps) {
  const b = brain();
  let i = 0;
  const seen = [];
  return {
    seen,
    available: true,
    async chat(req) {
      if (req.messages[0].content === TYPE_PROMPT || req.messages[0].content === JUDGE_PROMPT) return b.chat(req);
      seen.push(req.messages);
      const s = steps[Math.min(i++, steps.length - 1)];
      return { model: 'm', message: typeof s === 'function' ? s(req.messages) : s };
    },
  };
}
const call = (name, args) => ({ role: 'assistant', content: '', tool_calls: [{ id: `c${name}`, type: 'function', function: { name, arguments: JSON.stringify(args) } }] });

async function convOf(store, id, text) {
  const { convId } = await store.recordInbound({ shopId: id, platform: 'messenger', channelId: 'P', userId: `R${++n}`, text });
  return store.getConversation(convId);
}

test('النموذج يفكر بنفسه: التخمين الأولي ناقص، فيصححه بـ find_types و list_type_items، والخادم يكتب القائمة', async () => {
  const { store, id } = await shop();
  const llm = chatScript([
    call('find_types', { words: 'سمنزات' }),
    call('list_type_items', { types: ['سيمنس'] }),
    { role: 'assistant', content: `اكو عيوني، عدنا 5 أنواع سيمنس:\n${LIST.MARK}\nيا مقاس تريد؟` },
  ]);
  // «سويدي» وحدها لا تطابق نوعاً: التخمين الأولي ليس قائمة السيمنس
  const conv = await convOf(store, id, 'السويدي والبيرلي');
  const r = await reply({ store, llm, conv, settings: {} });
  assert.match(r.text, /- سيمنس 2×1,5 سويدي/);
  assert.equal((r.text.match(/^- سيمنس/gm) ?? []).length, 5);
  assert.ok(!r.text.includes(LIST.MARK));
  // التعليمات: أنواع المحل وتلميح التفكير والتخمين الأولي
  const sys = llm.seen[0][0].content;
  assert.match(sys, /أنواع مواد المحل/);
  assert.match(sys, /سيمنس \(5\)/);
  assert.match(sys, /سمنز\/سيمنز/);
  const userNote = llm.seen[0].filter((m) => m.role === 'user').map((m) => String(m.content)).join('\n');
  assert.match(userNote, /تخمين أولي/);
});

test('لا وعد كاذب: «راح أتأكد وأرجعلك» بلا تحويل يُعاد، ولا يصل للزبون', async () => {
  const { store, id } = await shop();
  const llm = chatScript([
    { role: 'assistant', content: 'راح أتأكد لك من المحل وأرد عليك 🌹' },
    { role: 'assistant', content: 'لحظة، خلي أتأكد وأرجعلك' },
    { role: 'assistant', content: 'أتأكد وأرجعلك' },
  ]);
  const conv = await convOf(store, id, 'عدكم شي للحمام؟');
  const r = await reply({ store, llm, conv, settings: {} });
  assert.ok(!PROMISE.test(normalizeArabic(r.text)), r.text);
  assert.match(String(llm.seen[1].at(-1).content), /وعدت الزبون/);
});

test('replyProblem: الوعد بالرجوع مشكلة، والجواب العادي لا', () => {
  const history = [{ role: 'user', content: 'يوصل للبصرة؟' }];
  assert.match(replyProblem({ text: 'راح أتأكد لك من المحل وأرد عليك', history, ground: null, used: new Set() }), /^وعدت الزبون/);
  assert.equal(replyProblem({ text: 'اكو عيوني، كم قطعة؟', history, ground: null, used: new Set() }), null);
  assert.equal(replyProblem({ text: 'تأكد من المقاس عيوني', history, ground: null, used: new Set() }), null);
});

test('«يا أستاذ جهاد» في وسط الرد تُحذف', () => {
  assert.equal(iraqiOpening('تدلل يا أستاذ جهاد، كم قطعة؟'), 'تدلل، كم قطعة؟');
  assert.equal(iraqiOpening('اكو يا أستاذ عدنا هواية'), 'اكو عدنا هواية');
  assert.equal(iraqiOpening('أهلاً بك يا أستاذ جهاد. عدنا'), 'هلا بيك، عدنا');
});

test('find_types يعطي النموذج أوصاف الأمثلة وأسماءها الشائعة، مع تنبيه أنها مولَّدة وقد تخطئ', async () => {
  const { store, id } = await shop();
  const ctx = { store, shopId: id, settings: {}, conv: { id: 1, platform: 'test' } };
  const f = await runTool('find_types', { words: 'وايرات' }, ctx);
  const holder = f.result.types.find((t) => t.type === 'حامل كيبل');
  assert.equal(holder.examples[0].name, 'حامل كيبل 6 ملم');
  assert.match(holder.examples[0].also_called, /كلبس واير/);
  assert.equal(holder.examples[0].about, 'وصف');
  assert.match(f.result.hint, /مولَّدة وقد تخطئ/);
  assert.equal(JSON.stringify(f.result).includes('examplePids'), false);
});

test('list_type_items: النموذج يرى الأسماء بلا أسعار ويحذف ما ليس مطلوباً بـ exclude', async () => {
  const { store, id } = await shop();
  const ctx = { store, shopId: id, settings: {}, conv: { id: 1, platform: 'test' } };
  const a = await runTool('list_type_items', { types: ['كيبل', 'حامل كيبل'] }, ctx);
  assert.equal(a.result.count, 5);
  const holders = a.result.items.filter((x) => x.name.startsWith('حامل')).map((x) => x.id);
  const b = await runTool('list_type_items', { types: ['كيبل', 'حامل كيبل'], exclude: holders }, ctx);
  assert.equal(b.result.count, 3);
  assert.ok(ctx.list.list.every((o) => o.name.startsWith('كيبل')));
  assert.equal(JSON.stringify(b.result).includes('1000'), false, 'لا أسعار');
});

test('«يكتب...» يتجدد بين جولات الأدوات (onRound قبل كل جولة بعد الأولى)', async () => {
  const { store, id } = await shop();
  const llm = chatScript([
    call('find_types', { words: 'سمنزات' }),
    call('list_type_items', { types: ['سيمنس'] }),
    { role: 'assistant', content: `اكو:\n${LIST.MARK}\nيا مقاس؟` },
  ]);
  let rounds = 0;
  const conv = await convOf(store, id, 'السويدي والبيرلي');
  await reply({ store, llm, conv, settings: {}, onRound: () => rounds++ });
  assert.equal(rounds, 2);
});
