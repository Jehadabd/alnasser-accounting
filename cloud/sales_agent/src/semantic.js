// 🧠 البحث بالمعنى: يجد المادة من وصف الزبون وإن لم يكتب اسمها («شي يبرد الغرفة» ← مكيف، «جهاز للقنوات» ← رسيفر).
// يعمل بجانب البحث بالكلمات (store.searchProducts) لا بدلاً منه: الكلمات أدق للأسماء والأرقام،
// والمعنى للوصف والمرادفات. كل شيء هنا اختياري: بلا ربط AI أو عند أي خطأ يبقى البحث بالكلمات وحده.
//
// النموذج: embeddinggemma-300m على Workers AI (متعدد اللغات، 768 بُعداً، ضمن الحصة المجانية).
// المتجهات في D1 (product_vecs) مضغوطة int8 (768 بايت للمادة)، وتُحمّل لكل محل مرة وتبقى في الذاكرة دقيقة.

import { normalizeArabic } from './util.js';
import { readNames } from './product_notes.js';

export const MODEL = '@cf/google/embeddinggemma-300m';
const QUERY_PREFIX = 'task: search result | query: ';
const BATCH = 50;
const CACHE_MS = 60e3;
/** أدنى تشابه لمادة «قريبة بالمعنى»، وكم تبتعد عن متوسط مواد المحل (بالانحراف المعياري). */
export const MIN_SCORE = 0.27;
const MIN_Z = 2.5;

/** نص المادة الذي يُحوَّل إلى متجه: اسمها، ثم قسمها ومرادفاتها إن وجدت. */
export function docText(p) {
  const extra = [p.category, ...String(p.aliases ?? '').split(/[,،\n]/), ...readNames(p.ai_names)].map((s) => String(s ?? '').trim()).filter(Boolean);
  const about = String(p.about ?? '').trim();
  return [String(p.name ?? '').trim(), ...new Set(extra), ...(about ? [about] : [])].join(' - ').slice(0, 300);
}

/** بصمة قصيرة: تتغير حين يتغير نص المادة أو النموذج، فيُعاد حساب متجهها. */
export function textHash(s) {
  let h = 0x811c9dc5;
  for (const ch of `${MODEL}\u0000${s}`) {
    h ^= ch.codePointAt(0);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(36);
}

/** متجه → نص base64 لبايتات int8 بعد التطبيع (الطول 1). */
export function packVec(v) {
  const n = Math.hypot(...v) || 1;
  const max = Math.max(...v.map((x) => Math.abs(x / n))) || 1;
  const q = new Int8Array(v.length);
  for (let i = 0; i < v.length; i++) q[i] = Math.round((v[i] / n / max) * 127);
  let s = '';
  for (const b of new Uint8Array(q.buffer)) s += String.fromCharCode(b);
  return btoa(s);
}

export function unpackVec(s) {
  const bin = atob(s);
  const q = new Int8Array(bin.length);
  for (let i = 0; i < bin.length; i++) q[i] = (bin.charCodeAt(i) << 24) >> 24;
  const v = new Float32Array(q.length);
  let n = 0;
  for (let i = 0; i < q.length; i++) n += q[i] * q[i];
  n = Math.sqrt(n) || 1;
  for (let i = 0; i < q.length; i++) v[i] = q[i] / n;
  return v;
}

function dot(a, b) {
  let s = 0;
  for (let i = 0; i < a.length; i++) s += a[i] * b[i];
  return s;
}

function unit(v) {
  const n = Math.hypot(...v) || 1;
  return Float32Array.from(v, (x) => x / n);
}

async function embed(ai, texts) {
  const r = await ai.run(MODEL, { text: texts });
  const data = r?.data ?? r?.response;
  if (!Array.isArray(data) || data.length !== texts.length) throw new Error('embed: bad response');
  return data;
}

// ذاكرة المحل: shopId → {at, items:[{pid, v}]}، وآخر متجهات الأسئلة
const shopCache = new Map();
const queryCache = new Map();

export function forgetShop(shopId) {
  shopCache.delete(shopId);
}

/**
 * يحسب متجهات المواد الجديدة أو التي تغيّر نصها، ويحذف متجهات المواد المحذوفة.
 * [max] حد المواد في المرة الواحدة (الباقي في المرة القادمة).
 * @returns {Promise<{done: number, left: number}>}
 */
export async function syncVectors(store, ai, shopId, max = 300) {
  if (!ai) return { done: 0, left: 0 };
  const db = store.db;
  const { results: prods } = await db
    .prepare(
      `SELECT p.pid, p.name, p.category, p.aliases, COALESCE(n.owner_desc, n.gen_desc) AS about, COALESCE(n.owner_names, n.gen_names) AS ai_names
       FROM products p LEFT JOIN product_notes n ON n.shop_id = p.shop_id AND n.pid = p.pid WHERE p.shop_id = ?`,
    )
    .bind(shopId)
    .all();
  const { results: vecs } = await db.prepare('SELECT pid, h FROM product_vecs WHERE shop_id = ?').bind(shopId).all();
  const have = new Map((vecs ?? []).map((r) => [Number(r.pid), r.h]));
  const live = new Set();
  const todo = [];
  for (const p of prods ?? []) {
    const pid = Number(p.pid);
    live.add(pid);
    const text = docText(p);
    const h = textHash(text);
    if (have.get(pid) !== h) todo.push({ pid, text, h });
  }
  const gone = [...have.keys()].filter((pid) => !live.has(pid));
  const stmts = gone.map((pid) => db.prepare('DELETE FROM product_vecs WHERE shop_id = ? AND pid = ?').bind(shopId, pid));
  const now = todo.slice(0, max);
  for (let i = 0; i < now.length; i += BATCH) {
    const part = now.slice(i, i + BATCH);
    const out = await embed(ai, part.map((x) => x.text));
    part.forEach((x, j) =>
      stmts.push(
        db
          .prepare(
            `INSERT INTO product_vecs (shop_id, pid, h, v) VALUES (?, ?, ?, ?)
             ON CONFLICT(shop_id, pid) DO UPDATE SET h = excluded.h, v = excluded.v`,
          )
          .bind(shopId, x.pid, x.h, packVec(out[j])),
      ),
    );
  }
  if (stmts.length) {
    for (let i = 0; i < stmts.length; i += 100) await db.batch(stmts.slice(i, i + 100));
    forgetShop(shopId);
  }
  return { done: now.length, left: todo.length - now.length };
}

async function shopVectors(store, shopId) {
  const c = shopCache.get(shopId);
  if (c && Date.now() - c.at < CACHE_MS) return c.items;
  const { results } = await store.db.prepare('SELECT pid, v FROM product_vecs WHERE shop_id = ?').bind(shopId).all();
  const items = (results ?? []).map((r) => ({ pid: Number(r.pid), v: unpackVec(r.v) }));
  shopCache.set(shopId, { at: Date.now(), items });
  if (shopCache.size > 50) shopCache.delete(shopCache.keys().next().value);
  return items;
}

async function queryVector(ai, text) {
  const k = normalizeArabic(text).trim();
  if (queryCache.has(k)) return queryCache.get(k);
  const [v] = await embed(ai, [QUERY_PREFIX + text]);
  const u = unit(v);
  queryCache.set(k, u);
  if (queryCache.size > 200) queryCache.delete(queryCache.keys().next().value);
  return u;
}

/**
 * مواد المحل الأقرب بالمعنى لكلام الزبون، الأقرب أولاً. فارغة إن لم تبرز مادة فوق البقية
 * (سؤال عام مثل «شنو عدكم» لا يرجّح مادة بعينها). [loose] بلا حد: أقرب [limit] مادة مهما كانت.
 * @returns {Promise<{pid: number, score: number}[]>}
 */
export async function semanticSearch(store, ai, shopId, text, limit = 6, { loose = false } = {}) {
  if (!ai || !String(text ?? '').trim()) return [];
  const items = await shopVectors(store, shopId);
  if (items.length < 2) return [];
  const q = await queryVector(ai, String(text).slice(0, 300));
  const scored = items.map((it) => ({ pid: it.pid, score: dot(q, it.v) }));
  const mean = scored.reduce((s, x) => s + x.score, 0) / scored.length;
  const sd = Math.sqrt(scored.reduce((s, x) => s + (x.score - mean) ** 2, 0) / scored.length) || 1e-6;
  return scored
    // loose: مرشحون لنموذج يختار بنفسه، فلا حد أدنى
    .filter((x) => loose || (x.score >= MIN_SCORE && (x.score - mean) / sd >= MIN_Z))
    .sort((a, b) => b.score - a.score)
    .slice(0, limit);
}

const lastSync = new Map();

/** يحدّث متجهات المحل في الخلفية مرة كل 10 دقائق على الأكثر (بعد رفع الكاتالوج أو لمحل لم يُفهرس بعد). */
export function ensureVectors(store, shopId, { force = false } = {}) {
  if (!store?.ai || !store?.bg) return;
  const t = lastSync.get(shopId) ?? 0;
  if (!force && Date.now() - t < 10 * 60e3) return;
  lastSync.set(shopId, Date.now());
  store.bg(syncVectors(store, store.ai, shopId).catch((e) => console.error('vectors', e?.message || e)));
}
