// 🧠 تعلّم الموظف الذكي من شغل المحل نفسه. ثلاثة مصادر، وقاعدة واحدة:
// لا يدخل ذاكرة الموظف شيء إلا بموافقة صاحب المحل، عدا مرادف أثبته طلب حقيقي بمادة واحدة.
//
//   1) المرادفات: كلمة بحث لم تجد شيئاً (search_misses)، ثم سجّل الزبون نفسه طلباً خلال 24 ساعة:
//        • طلب بمادة واحدة ← الكلمة صارت اسماً آخر لها فوراً (active)
//        • طلب بعدة مواد   ← اقتراح ينتظر أن يختار صاحب المحل المادة (pending)
//      وصاحب المحل يضيف أو يحذف مرادفاً بنفسه. البحث (store.searchProducts) يضع مواد المرادف أولاً.
//   2) أسئلة لم يعرف جوابها: حين يحوّل الموظف الزبون لإنسان لأنه لا يعرف (shop_faq).
//      صاحب المحل يكتب الجواب مرة واحدة ← يصير من «معلومات المحل» في كل محادثة.
//   3) ردود صاحب المحل بنفسه من صندوق ميتا (reply_examples): بعد موافقته تصير أمثلة على أسلوبه
//      تُعطى للموظف حين يأتي سؤال مشابه. الأسعار والأرقام تُحذف منها قبل الحفظ.
//
// كل الدوال هنا تأخذ store وتستعمل store.db مباشرة (لا تستورد store.js، فلا حلقة استيراد).

import { asciiDigits, normalizeArabic, searchTerms } from './util.js';

/** قص صارم بلا «…» (حدود الأعمدة في القاعدة مقيّدة بـ CHECK). */
const clip = (s, n) => [...String(s ?? '')].slice(0, n).join('');

const HOUR = 3600e3;
const DAY = 24 * HOUR;

export const LEARN = Object.freeze({
  MISS_WINDOW_MS: DAY, // كلمة البحث تُربط بطلب سُجّل خلال هذه المدة
  MISS_TTL_MS: 14 * DAY, // ثم تُحذف
  MISSES_PER_ORDER: 3,
  REJECTED_TTL_MS: 90 * DAY, // الأمثلة المرفوضة تُحذف بعدها (المرادف المرفوض يبقى ليمنع تكرار الاقتراح)
  MAX_PENDING_EXAMPLES: 100,
  MAX_OPEN_FAQ: 200,
  FAQ_IN_PROMPT: 15,
  FAQ_PROMPT_CHARS: 1800,
  EXAMPLES_PER_TURN: 2,
  EXAMPLE_MIN_SCORE: 0.34,
});

export const ALIAS_STATUS = ['active', 'pending', 'rejected'];
export const FAQ_STATUS = ['open', 'approved', 'dismissed'];
export const EXAMPLE_STATUS = ['pending', 'approved', 'rejected'];

/** تطبيع موحّد لكل ما يُخزَّن أو يُطابَق هنا. */
export function learnNorm(s) {
  return normalizeArabic(s).replace(/\s+/g, ' ').trim();
}

/** كلمات ذات معنى لمقارنة الأسئلة، كل كلمة بصيغها («السماعات» = «سماعه»)، بلا كلمات السؤال والمجاملة والأرقام. */
function termGroups(s) {
  return searchTerms(s)
    .filter((f) => !f[0].exact)
    .map((forms) => new Set(forms.map((f) => f.t.replace(/^ال(?=..)/, ''))));
}

/** تشابه سؤالين (Jaccard على الكلمات بصيغها): 0..1. */
export function overlap(a, b) {
  const A = termGroups(a);
  const B = termGroups(b);
  if (!A.length || !B.length) return 0;
  const inB = new Set(B.flatMap((g) => [...g]));
  const n = A.filter((g) => [...g].some((t) => inB.has(t))).length;
  return n / (A.length + B.length - n);
}

/**
 * يحذف الأسعار والأرقام الطويلة (هواتف، حسابات) من رد صاحب المحل قبل أن يصير مثالاً:
 * السعر يتغير، والموظف يأخذه من الأدوات دائماً.
 */
export function stripNumbers(text) {
  return asciiDigits(String(text ?? ''))
    .replace(/\d[\d,.،٬]*\s*(?:الف|ألف|آلاف|الاف|دينار|د\.ع|دولار|\$|IQD)/gi, '[رقم]')
    .replace(/\+?\d[\d\s,.،٬-]{2,}\d/g, (m) => (m.replace(/\D/g, '').length >= 3 ? '[رقم]' : m))
    .replace(/(?:\[رقم\]\s*){2,}/g, '[رقم] ')
    .replace(/\s+\n/g, '\n')
    .trim();
}

// ───────────────────────── 1) المرادفات ─────────────────────────

/** كلمة بحث لم تجد شيئاً. لا ترمي أبداً. */
export async function noteMiss(store, { shopId, convId, query, now = Date.now() }) {
  const q = clip(String(query ?? '').trim(), 80);
  const norm = learnNorm(q);
  if (norm.length < 2 || norm.length > 80 || /^[\d ]+$/.test(norm)) return false;
  try {
    await store.db
      .prepare('INSERT OR IGNORE INTO search_misses (shop_id, conv_id, query_norm, query, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(shopId, convId, norm, q, now)
      .run();
    return true;
  } catch {
    return false;
  }
}

/**
 * طلب سُجّل بنجاح: كلمات البحث الفاشلة في المحادثة نفسها خلال آخر 24 ساعة صارت تعني مواده.
 * @returns {Promise<{active: number, pending: number}>}
 */
export async function learnFromOrder(store, { shopId, convId, pids, now = Date.now() }) {
  const ids = [...new Set((pids ?? []).map(Number).filter(Number.isInteger))].slice(0, 10);
  const out = { active: 0, pending: 0 };
  if (!ids.length) return out;
  const { results: misses } = await store.db
    .prepare('SELECT id, query_norm, query FROM search_misses WHERE conv_id = ? AND created_at >= ? ORDER BY created_at DESC LIMIT ?')
    .bind(convId, now - LEARN.MISS_WINDOW_MS, LEARN.MISSES_PER_ORDER)
    .all();
  if (!misses?.length) return out;
  const names = await productNames(store, shopId, ids);
  const stmts = [];
  for (const m of misses) {
    // الكلمة جزء من اسم المادة أصلاً: لا جديد فيها (فشلت لسبب آخر، كخطأ إملائي في غيرها)
    if (ids.some((id) => ` ${learnNorm(names.get(id) ?? '')} `.includes(` ${m.query_norm} `))) continue;
    const single = ids.length === 1;
    stmts.push(
      store.db
        .prepare(
          `INSERT INTO learned_aliases (shop_id, alias_norm, alias, pid, candidates, status, source, conv_id, created_at)
           VALUES (?, ?, ?, ?, ?, ?, 'order', ?, ?) ON CONFLICT(shop_id, alias_norm) DO NOTHING`,
        )
        .bind(shopId, m.query_norm, m.query, single ? ids[0] : null, single ? null : ids.join(','), single ? 'active' : 'pending', convId, now),
    );
    if (single) out.active++;
    else out.pending++;
  }
  stmts.push(store.db.prepare('DELETE FROM search_misses WHERE conv_id = ?').bind(convId));
  await store.db.batch(stmts);
  return out;
}

/**
 * مواد المرادفات الفعّالة التي تظهر كلماتها كاملةً في نص البحث (الأطول أولاً). يزيد عدّاد استعمالها.
 * @returns {Promise<number[]>}
 */
export async function aliasPids(db, shopId, text, limit = 6) {
  const norm = learnNorm(text);
  if (norm.length < 2) return [];
  const { results } = await db
    .prepare(
      `SELECT id, pid FROM learned_aliases
       WHERE shop_id = ? AND status = 'active' AND instr(?, ' ' || alias_norm || ' ') > 0
       ORDER BY length(alias_norm) DESC, hits DESC LIMIT ?`,
    )
    .bind(shopId, ` ${norm} `, limit)
    .all();
  if (!results?.length) return [];
  await db
    .prepare(`UPDATE learned_aliases SET hits = hits + 1 WHERE id IN (${results.map(() => '?').join(',')})`)
    .bind(...results.map((r) => r.id))
    .run()
    .catch(() => {});
  return [...new Set(results.map((r) => Number(r.pid)))];
}

async function productNames(store, shopId, pids) {
  const rows = await store.getProducts(shopId, pids).catch(() => []);
  return new Map(rows.map((p) => [Number(p.pid), String(p.name ?? '')]));
}

// ───────────────────────── 2) أسئلة لم يعرف جوابها ─────────────────────────

/** سؤال لم يعرف الموظف جوابه. السؤال نفسه مرة ثانية يزيد عدّاده فقط. */
export async function addOpenQuestion(store, { shopId, convId, question, now = Date.now() }) {
  const q = clip(String(question ?? '').replace(/\s+/g, ' ').trim(), 300);
  const norm = learnNorm(q);
  if (norm.length < 2) return false;
  const open = await store.db.prepare("SELECT COUNT(*) n FROM shop_faq WHERE shop_id = ? AND status = 'open'").bind(shopId).first();
  const exists = await store.db.prepare('SELECT id FROM shop_faq WHERE shop_id = ? AND question_norm = ?').bind(shopId, norm).first();
  if (!exists && Number(open?.n ?? 0) >= LEARN.MAX_OPEN_FAQ) return false;
  await store.db
    .prepare(
      `INSERT INTO shop_faq (shop_id, question, question_norm, status, source, conv_id, asked, created_at, updated_at)
       VALUES (?, ?, ?, 'open', 'handoff', ?, 1, ?, ?)
       ON CONFLICT(shop_id, question_norm) DO UPDATE SET asked = asked + 1, updated_at = excluded.updated_at`,
    )
    .bind(shopId, q, norm, convId ?? null, now, now)
    .run();
  return true;
}

/** الأجوبة المعتمدة التي تدخل «معلومات المحل»: الأكثر سؤالاً أولاً، ضمن حد للحجم. */
export async function approvedFaq(store, shopId) {
  const { results } = await store.db
    .prepare("SELECT question, answer FROM shop_faq WHERE shop_id = ? AND status = 'approved' ORDER BY asked DESC, updated_at DESC LIMIT ?")
    .bind(shopId, LEARN.FAQ_IN_PROMPT)
    .all();
  const out = [];
  let size = 0;
  for (const r of results ?? []) {
    size += r.question.length + r.answer.length;
    if (size > LEARN.FAQ_PROMPT_CHARS) break;
    out.push({ question: r.question, answer: r.answer });
  }
  return out;
}

// ───────────────────────── 3) ردود صاحب المحل ─────────────────────────

/** رد كتبه صاحب المحل لزبون: يُحفظ مقترحاً (بلا أرقام) ينتظر موافقته. */
export async function addReplyExample(store, { shopId, convId, question, answer, now = Date.now() }) {
  const q = clip(String(question ?? '').trim(), 500);
  const a = clip(stripNumbers(answer), 700);
  const qn = learnNorm(q);
  if (qn.length < 2 || learnNorm(a).length < 4) return false;
  await store.db.batch([
    store.db
      .prepare("INSERT INTO reply_examples (shop_id, conv_id, question, question_norm, answer, status, created_at) VALUES (?, ?, ?, ?, ?, 'pending', ?)")
      .bind(shopId, convId ?? null, q, qn, a, now),
    // سقف للمقترحات: الأقدم يُحذف
    store.db
      .prepare(
        `DELETE FROM reply_examples WHERE shop_id = ? AND status = 'pending' AND id NOT IN
         (SELECT id FROM reply_examples WHERE shop_id = ? AND status = 'pending' ORDER BY created_at DESC, id DESC LIMIT ?)`,
      )
      .bind(shopId, shopId, LEARN.MAX_PENDING_EXAMPLES),
  ]);
  return true;
}

/** أقرب الأمثلة المعتمدة لسؤال الزبون (بتشابه الكلمات). يزيد عدّاد استعمالها. */
export async function examplesFor(store, shopId, turn) {
  if (!termGroups(turn).length) return [];
  const { results } = await store.db
    .prepare("SELECT id, question, answer FROM reply_examples WHERE shop_id = ? AND status = 'approved' ORDER BY decided_at DESC LIMIT 300")
    .bind(shopId)
    .all();
  const scored = (results ?? [])
    .map((r) => ({ ...r, score: overlap(turn, r.question) }))
    .filter((r) => r.score >= LEARN.EXAMPLE_MIN_SCORE)
    .sort((a, b) => b.score - a.score)
    .slice(0, LEARN.EXAMPLES_PER_TURN);
  if (scored.length) {
    await store.db
      .prepare(`UPDATE reply_examples SET used = used + 1 WHERE id IN (${scored.map(() => '?').join(',')})`)
      .bind(...scored.map((r) => r.id))
      .run()
      .catch(() => {});
  }
  return scored.map(({ question, answer }) => ({ question, answer }));
}

// ───────────────────────── شاشة «التعلّم» في برنامج المحل ─────────────────────────

/** كل ما تعلّمه الموظف أو ينتظر موافقة صاحب المحل. */
export async function listLearning(store, shopId) {
  const all = (sql) => store.db.prepare(sql).bind(shopId).all().then((r) => r.results ?? []);
  const aliases = await all(
    `SELECT id, alias, pid, candidates, status, source, hits, created_at, decided_at FROM learned_aliases
     WHERE shop_id = ? ORDER BY CASE status WHEN 'pending' THEN 0 WHEN 'active' THEN 1 ELSE 2 END, created_at DESC LIMIT 500`,
  );
  const faq = await all(
    `SELECT id, question, answer, status, source, asked, created_at, updated_at FROM shop_faq
     WHERE shop_id = ? AND status <> 'dismissed' ORDER BY CASE status WHEN 'open' THEN 0 ELSE 1 END, asked DESC, updated_at DESC LIMIT 300`,
  );
  const examples = await all(
    `SELECT id, question, answer, status, used, created_at, decided_at FROM reply_examples
     WHERE shop_id = ? AND status <> 'rejected' ORDER BY CASE status WHEN 'pending' THEN 0 ELSE 1 END, created_at DESC LIMIT 300`,
  );
  const ids = new Set();
  for (const a of aliases) {
    if (a.pid != null) ids.add(Number(a.pid));
    for (const c of splitIds(a.candidates)) ids.add(c);
  }
  const names = await bulkNames(store, shopId, [...ids]);
  const prod = (id) => (id == null ? null : { id: Number(id), name: names.get(Number(id)) ?? null });
  return {
    aliases: aliases.map((a) => ({
      id: a.id, alias: a.alias, status: a.status, source: a.source, hits: a.hits,
      product: prod(a.pid), candidates: splitIds(a.candidates).map(prod), createdAt: a.created_at, decidedAt: a.decided_at,
    })),
    faq: faq.map((f) => ({ id: f.id, question: f.question, answer: f.answer, status: f.status, source: f.source, asked: f.asked, createdAt: f.created_at, updatedAt: f.updated_at })),
    examples: examples.map((e) => ({ id: e.id, question: e.question, answer: e.answer, status: e.status, used: e.used, createdAt: e.created_at, decidedAt: e.decided_at })),
    counts: {
      pendingAliases: aliases.filter((a) => a.status === 'pending').length,
      openQuestions: faq.filter((f) => f.status === 'open').length,
      pendingExamples: examples.filter((e) => e.status === 'pending').length,
    },
  };
}

async function bulkNames(store, shopId, ids) {
  const m = new Map();
  for (let i = 0; i < ids.length; i += 30) for (const [k, v] of await productNames(store, shopId, ids.slice(i, i + 30))) m.set(k, v);
  return m;
}

function splitIds(s) {
  return String(s ?? '').split(',').map(Number).filter((n) => Number.isInteger(n) && n > 0);
}

/** خطأ إدخال يُعرض لصاحب المحل كما هو. */
export class LearnError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

const need = (cond, msg, status = 400) => {
  if (!cond) throw new LearnError(msg, status);
};

/** صاحب المحل يضيف بنفسه: مرادف لمادة، أو سؤالاً بجوابه. يدخل فعّالاً مباشرة. */
export async function addByOwner(store, shopId, b, now = Date.now()) {
  if (b?.kind === 'alias') {
    const alias = clip(String(b.alias ?? '').trim(), 80);
    const norm = learnNorm(alias);
    need(norm.length >= 2, 'اكتب الكلمة التي يستعملها الزبائن (حرفان على الأقل)');
    const pid = Number(b.pid);
    need(Number.isInteger(pid) && (await store.getProduct(shopId, pid)), 'اختر مادة موجودة');
    await store.db
      .prepare(
        `INSERT INTO learned_aliases (shop_id, alias_norm, alias, pid, status, source, created_at, decided_at)
         VALUES (?, ?, ?, ?, 'active', 'owner', ?, ?)
         ON CONFLICT(shop_id, alias_norm) DO UPDATE SET alias = excluded.alias, pid = excluded.pid, candidates = NULL,
           status = 'active', source = 'owner', decided_at = excluded.decided_at`,
      )
      .bind(shopId, norm, alias, pid, now, now)
      .run();
    return { ok: true };
  }
  if (b?.kind === 'faq') {
    const question = clip(String(b.question ?? '').replace(/\s+/g, ' ').trim(), 300);
    const answer = clip(String(b.answer ?? '').trim(), 600);
    const norm = learnNorm(question);
    need(norm.length >= 2, 'اكتب السؤال');
    need(answer.length >= 1, 'اكتب الجواب');
    await store.db
      .prepare(
        `INSERT INTO shop_faq (shop_id, question, question_norm, answer, status, source, asked, created_at, updated_at)
         VALUES (?, ?, ?, ?, 'approved', 'owner', 1, ?, ?)
         ON CONFLICT(shop_id, question_norm) DO UPDATE SET question = excluded.question, answer = excluded.answer,
           status = 'approved', updated_at = excluded.updated_at`,
      )
      .bind(shopId, question, norm, answer, now, now)
      .run();
    return { ok: true };
  }
  throw new LearnError('نوع غير معروف');
}

/**
 * قرار صاحب المحل على عنصر واحد. لا يمس إلا عناصر محله (shop_id في كل شرط).
 *   alias:   approve (مع pid) | reject | delete
 *   faq:     answer (مع answer، ويجوز تعديل question) | dismiss | delete
 *   example: approve (ويجوز تعديل النصين) | reject | delete
 */
export async function decide(store, shopId, b, now = Date.now()) {
  const id = Number(b?.id);
  need(Number.isInteger(id) && id > 0, 'رقم غير صالح');
  const kind = String(b?.kind ?? '');
  const action = String(b?.action ?? '');
  const one = (table) => store.db.prepare(`SELECT * FROM ${table} WHERE id = ? AND shop_id = ?`).bind(id, shopId).first();
  const del = (table) => store.db.prepare(`DELETE FROM ${table} WHERE id = ? AND shop_id = ?`).bind(id, shopId).run();

  if (kind === 'alias') {
    const row = await one('learned_aliases');
    need(row, 'العنصر غير موجود', 404);
    if (action === 'delete') return del('learned_aliases').then(() => ({ ok: true }));
    if (action === 'reject') {
      await store.db.prepare("UPDATE learned_aliases SET status = 'rejected', decided_at = ? WHERE id = ? AND shop_id = ?").bind(now, id, shopId).run();
      return { ok: true };
    }
    if (action === 'approve') {
      const pid = Number(b.pid ?? row.pid);
      need(Number.isInteger(pid) && (await store.getProduct(shopId, pid)), 'اختر المادة التي يقصدها الزبون');
      await store.db
        .prepare("UPDATE learned_aliases SET pid = ?, candidates = NULL, status = 'active', decided_at = ? WHERE id = ? AND shop_id = ?")
        .bind(pid, now, id, shopId)
        .run();
      return { ok: true };
    }
  }

  if (kind === 'faq') {
    const row = await one('shop_faq');
    need(row, 'العنصر غير موجود', 404);
    if (action === 'delete') return del('shop_faq').then(() => ({ ok: true }));
    if (action === 'dismiss') {
      await store.db.prepare("UPDATE shop_faq SET status = 'dismissed', updated_at = ? WHERE id = ? AND shop_id = ?").bind(now, id, shopId).run();
      return { ok: true };
    }
    if (action === 'answer') {
      const answer = clip(String(b.answer ?? '').trim(), 600);
      need(answer.length >= 1, 'اكتب الجواب');
      const question = b.question == null ? row.question : clip(String(b.question).replace(/\s+/g, ' ').trim(), 300);
      const norm = learnNorm(question);
      need(norm.length >= 2, 'اكتب السؤال');
      const clash = norm === row.question_norm ? null : await store.db.prepare('SELECT id FROM shop_faq WHERE shop_id = ? AND question_norm = ?').bind(shopId, norm).first();
      need(!clash, 'هذا السؤال موجود مسبقاً في القائمة', 409);
      await store.db
        .prepare("UPDATE shop_faq SET question = ?, question_norm = ?, answer = ?, status = 'approved', updated_at = ? WHERE id = ? AND shop_id = ?")
        .bind(question, norm, answer, now, id, shopId)
        .run();
      return { ok: true };
    }
  }

  if (kind === 'example') {
    const row = await one('reply_examples');
    need(row, 'العنصر غير موجود', 404);
    if (action === 'delete') return del('reply_examples').then(() => ({ ok: true }));
    if (action === 'reject') {
      await store.db.prepare("UPDATE reply_examples SET status = 'rejected', decided_at = ? WHERE id = ? AND shop_id = ?").bind(now, id, shopId).run();
      return { ok: true };
    }
    if (action === 'approve') {
      const question = b.question == null ? row.question : clip(String(b.question).trim(), 500);
      const answer = b.answer == null ? row.answer : clip(stripNumbers(b.answer), 700);
      need(learnNorm(question).length >= 2, 'اكتب سؤال الزبون');
      need(learnNorm(answer).length >= 2, 'اكتب الرد');
      await store.db
        .prepare("UPDATE reply_examples SET question = ?, question_norm = ?, answer = ?, status = 'approved', decided_at = ? WHERE id = ? AND shop_id = ?")
        .bind(question, learnNorm(question), answer, now, id, shopId)
        .run();
      return { ok: true };
    }
  }
  throw new LearnError('طلب غير صالح');
}

// ───────────────────────── الصيانة ─────────────────────────

/** حذف دوري: كلمات البحث القديمة، والأمثلة المرفوضة القديمة. */
export async function pruneLearning(store, now = Date.now()) {
  await store.db.batch([
    store.db.prepare('DELETE FROM search_misses WHERE created_at < ?').bind(now - LEARN.MISS_TTL_MS),
    store.db.prepare("DELETE FROM reply_examples WHERE status = 'rejected' AND decided_at < ?").bind(now - LEARN.REJECTED_TTL_MS),
  ]);
}

/** جداول التعلّم كلها، لحذف بيانات محل. */
export const LEARNING_TABLES = ['search_misses', 'learned_aliases', 'shop_faq', 'reply_examples'];
