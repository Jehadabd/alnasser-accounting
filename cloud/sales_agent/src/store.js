// 🗄️ الوصول إلى قاعدة D1 — كل SQL في مكان واحد، وكل استعلام مقيّد بـ shop_id.

import { decryptJson, decryptText, encryptJson, encryptText } from './secrets.js';
import { indexText, nowIso, searchQueryLevels } from './util.js';
import { LEARNING_TABLES, aliasPids } from './learning.js';

/** معرّف عشوائي آمن (base64url). */
export function randomId(bytes) {
  const b = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

const MAX_BATCH = 90; // D1: أقل من 100 عبارة في الدفعة الواحدة
/** نسخة طريقة الفهرسة: ارفعها عند تغيير indexText فيُعاد فهرسة كل محل عند أول بحث. */
export const FTS_V = 2;

// المادة مع وصفها وأسمائها الشائعة (product_notes.js): تعديل صاحب المحل يغلب المولَّد
const P_NOTES = `p.*, COALESCE(n.owner_desc, n.gen_desc) AS about, COALESCE(n.owner_names, n.gen_names) AS ai_names, n.owner_names AS owner_names`;
const J_NOTES = 'LEFT JOIN product_notes n ON n.shop_id = p.shop_id AND n.pid = p.pid';

/** أسماء JSON مخزّنة ← نص للفهرس. */
function namesText(json) {
  try {
    const v = JSON.parse(json ?? 'null');
    return Array.isArray(v) ? v.join(' ') : '';
  } catch {
    return '';
  }
}

export class Store {
  /** @param {any} db D1Database  @param {string} encKey */
  constructor(db, encKey) {
    this.db = db;
    this.encKey = encKey;
    /** يُستدعى عند وصول طلب أو تعليق ينتظر: (shopId, kind) ← يدفع حدثاً فورياً للبرنامج المتصل. */
    this.onChange = null;
  }

  async _changed(shopId, kind) {
    try {
      await this.onChange?.(shopId, kind);
    } catch {}
  }

  async _batch(stmts) {
    for (let i = 0; i < stmts.length; i += MAX_BATCH) await this.db.batch(stmts.slice(i, i + MAX_BATCH));
  }

  // ───────────────────────── المحل ─────────────────────────

  async ensureShop(shopId) {
    const t = nowIso();
    await this.db
      .prepare('INSERT INTO shops (id, created_at, updated_at) VALUES (?, ?, ?) ON CONFLICT(id) DO NOTHING')
      .bind(shopId, t, t)
      .run();
  }

  async getShop(shopId) {
    const r = await this.db.prepare('SELECT * FROM shops WHERE id = ?').bind(shopId).first();
    if (!r) return null;
    return {
      id: r.id,
      settings: safeJson(r.settings_json),
      catalogSyncedAt: r.catalog_synced_at,
      licenseUntil: r.license_until ?? null,
      plan: r.plan_json ? safeJson(r.plan_json) : null,
      hasSecrets: !!r.secrets_enc,
      _secretsEnc: r.secrets_enc,
    };
  }

  async shopSecrets(shop) {
    return shop?._secretsEnc ? decryptJson(shop._secretsEnc, this.encKey) : {};
  }

  /** يدمج الإعدادات (بلا أسرار) و/أو الأسرار. الأسرار غير المذكورة تبقى كما هي. */
  async updateShop(shopId, { settings, secrets }) {
    const shop = await this.getShop(shopId);
    const s = { ...(shop?.settings ?? {}), ...(settings ?? {}) };
    let enc = shop?._secretsEnc ?? null;
    if (secrets) enc = await encryptJson({ ...(await this.shopSecrets(shop)), ...secrets }, this.encKey);
    await this.db
      .prepare('UPDATE shops SET settings_json = ?, secrets_enc = ?, updated_at = ? WHERE id = ?')
      .bind(JSON.stringify(s), enc, nowIso(), shopId)
      .run();
  }

  /** عدّاد يومي لاستدعاءات النموذج. يعيد false إن تجاوز المحل حدّه اليوم. */
  async takeLlmQuota(shopId, cap) {
    const day = nowIso().slice(0, 10);
    const r = await this.db
      .prepare(
        `UPDATE shops SET llm_calls = CASE WHEN llm_day = ?1 THEN llm_calls + 1 ELSE 1 END, llm_day = ?1
         WHERE id = ?2 AND (llm_day IS NOT ?1 OR llm_calls < ?3) RETURNING llm_calls`,
      )
      .bind(day, shopId, cap)
      .first();
    return !!r;
  }

  /**
   * يحفظ نهاية ترخيص المحل وآخر ظهور له (مرة في الساعة على الأكثر، أو فوراً إن تغيّر الترخيص).
   * until = 0 ترخيص بلا انتهاء.
   */
  async noteLicense(shopId, until, now = Date.now()) {
    await this.db
      .prepare(
        `UPDATE shops SET license_until = ?1, seen_at = ?2
         WHERE id = ?3 AND (license_until IS NOT ?1 OR seen_at IS NULL OR seen_at < ?2 - 3600000)`,
      )
      .bind(until, now, shopId)
      .run();
  }

  // ───────────────────────── الباقة والعدّادات والمصروف (billing.js) ─────────────────────────

  /** باقة المحل المحفوظة كما هي (أو null). التنظيف والتحقق في billing.js. */
  async getPlan(shopId) {
    const r = await this.db.prepare('SELECT plan_json FROM shops WHERE id = ?').bind(shopId).first();
    return r?.plan_json ? safeJson(r.plan_json) : null;
  }

  async setPlan(shopId, plan) {
    await this.ensureShop(shopId);
    await this.db.prepare('UPDATE shops SET plan_json = ?, updated_at = ? WHERE id = ?')
      .bind(plan ? JSON.stringify(plan) : null, nowIso(), shopId).run();
  }

  /** +1 للعدّاد إن لم يبلغ الحد. يعيد العدد بعد الزيادة، أو null إن كان ممتلئاً. */
  async meterTake(shopId, period, kind, limit) {
    if (!(limit > 0)) return null;
    const r = await this.db
      .prepare(
        `INSERT INTO meter (shop_id, period, kind, n) VALUES (?1, ?2, ?3, 1)
         ON CONFLICT(shop_id, period, kind) DO UPDATE SET n = n + 1 WHERE n < ?4 RETURNING n`,
      )
      .bind(shopId, period, kind, limit)
      .first();
    return r ? Number(r.n) : null;
  }

  /** إرجاع وحدة (عملية فشلت قبل أن تكلّف شيئاً). */
  async meterGiveBack(shopId, period, kind) {
    await this.db.prepare('UPDATE meter SET n = n - 1 WHERE shop_id = ? AND period = ? AND kind = ? AND n > 0')
      .bind(shopId, period, kind).run();
  }

  /** عدّادات فترات معيّنة: {period: {kind: n}} */
  async meterRead(shopId, periods) {
    const out = {};
    if (!periods.length) return out;
    const { results } = await this.db
      .prepare(`SELECT period, kind, n FROM meter WHERE shop_id = ? AND period IN (${periods.map(() => '?').join(',')})`)
      .bind(shopId, ...periods)
      .all();
    for (const r of results ?? []) (out[r.period] ??= {})[r.kind] = Number(r.n);
    return out;
  }

  /** يسجّل مصروفاً حقيقياً (لا يرمي: العدّ لا يوقف رداً). */
  async addSpend(shopId, provider, { units = 0, units2 = 0, usd = 0 } = {}, now = Date.now()) {
    try {
      await this.db
        .prepare(
          `INSERT INTO spend (day, shop_id, provider, units, units2, usd) VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(day, shop_id, provider) DO UPDATE SET units = units + excluded.units, units2 = units2 + excluded.units2, usd = usd + excluded.usd`,
        )
        .bind(new Date(now).toISOString().slice(0, 10), shopId, provider, Math.round(units), Math.round(units2), Number(usd) || 0)
        .run();
    } catch {}
  }

  /**
   * 📏 قياس النماذج (usage_meter.js): rows = [[model, {calls, prompt, cached, completion, cacheKnown}]]،
   * reply = مجاميع الردود المكتملة أو null. كتابة واحدة مجمّعة.
   */
  async addLlmUsage(shopId, day, item, rows, reply) {
    const stmts = rows.map(([model, r]) =>
      this.db
        .prepare(
          `INSERT INTO llm_usage (day, shop_id, item, model, calls, prompt, cached, completion, cache_known) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(day, shop_id, item, model) DO UPDATE SET calls = calls + excluded.calls, prompt = prompt + excluded.prompt,
             cached = cached + excluded.cached, completion = completion + excluded.completion, cache_known = cache_known + excluded.cache_known`,
        )
        .bind(day, shopId, item, model, r.calls, r.prompt, r.cached, r.completion, r.cacheKnown),
    );
    if (reply) {
      stmts.push(
        this.db
          .prepare(
            `INSERT INTO reply_usage (day, shop_id, replies, calls, prompt, cached, completion, max_calls, max_prompt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(day, shop_id) DO UPDATE SET replies = replies + excluded.replies, calls = calls + excluded.calls,
               prompt = prompt + excluded.prompt, cached = cached + excluded.cached, completion = completion + excluded.completion,
               max_calls = MAX(max_calls, excluded.max_calls), max_prompt = MAX(max_prompt, excluded.max_prompt)`,
          )
          .bind(day, shopId, reply.replies, reply.calls, reply.prompt, reply.cached, reply.completion, reply.maxCalls, reply.maxPrompt),
      );
    }
    if (stmts.length) await this._batch(stmts);
  }

  /** قياس فترة [from, to]: {models: لكل محل وبند ونموذج، replies: لكل محل}. shopId اختياري. */
  async llmUsageBetween(from, to, shopId = null) {
    const where = `day >= ? AND day <= ?${shopId ? ' AND shop_id = ?' : ''}`;
    const args = shopId ? [from, to, shopId] : [from, to];
    const [m, r] = await Promise.all([
      this.db
        .prepare(`SELECT shop_id, item, model, SUM(calls) calls, SUM(prompt) prompt, SUM(cached) cached, SUM(completion) completion, SUM(cache_known) cache_known
                  FROM llm_usage WHERE ${where} GROUP BY shop_id, item, model`)
        .bind(...args)
        .all(),
      this.db
        .prepare(`SELECT shop_id, SUM(replies) replies, SUM(calls) calls, SUM(prompt) prompt, SUM(cached) cached, SUM(completion) completion,
                    MAX(max_calls) max_calls, MAX(max_prompt) max_prompt FROM reply_usage WHERE ${where} GROUP BY shop_id`)
        .bind(...args)
        .all(),
    ]);
    return { models: m.results ?? [], replies: r.results ?? [] };
  }

  /** مصروف فترة [from, to] (YYYY-MM-DD) لكل محل ومنصة. */
  async spendBetween(from, to) {
    const { results } = await this.db
      .prepare('SELECT shop_id, provider, SUM(units) units, SUM(units2) units2, SUM(usd) usd FROM spend WHERE day >= ? AND day <= ? GROUP BY shop_id, provider')
      .bind(from, to)
      .all();
    return results ?? [];
  }

  /** مصروف محل واحد يوماً بيوم لكل بند (لصفحة تفاصيل الحساب). */
  async spendDaily(shopId, from, to) {
    const { results } = await this.db
      .prepare('SELECT day, provider, units, units2, usd FROM spend WHERE shop_id = ? AND day >= ? AND day <= ? ORDER BY day')
      .bind(shopId, from, to)
      .all();
    return results ?? [];
  }

  /** إيراد دورة اشتراك: صف واحد لكل (محل، بداية دورة)؛ تغيير الباقة في الدورة نفسها يحدّث الباقة والسعر. */
  async noteRevenue(shopId, { cycle, month, planId, price, now = Date.now() }) {
    await this.db
      .prepare(
        `INSERT INTO revenue (shop_id, cycle, month, plan_id, price, created_at) VALUES (?, ?, ?, ?, ?, ?)
         ON CONFLICT(shop_id, cycle) DO UPDATE SET plan_id = excluded.plan_id, price = excluded.price`,
      )
      .bind(shopId, cycle, month, planId, Math.round(price), now)
      .run();
  }

  /** إيراد شهر YYYY-MM: صفوف {shop_id, cycle, plan_id, price}. shopId اختياري. */
  async revenueIn(month, shopId = null) {
    const q = shopId
      ? this.db.prepare('SELECT shop_id, cycle, plan_id, price FROM revenue WHERE month = ? AND shop_id = ?').bind(month, shopId)
      : this.db.prepare('SELECT shop_id, cycle, plan_id, price FROM revenue WHERE month = ?').bind(month);
    return (await q.all()).results ?? [];
  }

  /** يسجّل مبلغاً مدفوعاً فعلاً ويعيد الدفعة بمعرّفها. */
  async addPayment(shopId, { amount, planId = '', from, until, note = '', now = Date.now() }) {
    const r = await this.db
      .prepare('INSERT INTO payments (shop_id, amount, plan_id, from_ms, until_ms, note, paid_at) VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING id')
      .bind(shopId, Math.round(amount), planId, from, until, note, now)
      .first();
    return { id: Number(r.id), shop_id: shopId, amount: Math.round(amount), plan_id: planId, from_ms: from, until_ms: until, note, paid_at: now };
  }

  /** الدفعات التي تمتد مدتها على [from, to) — لكل المحلات أو لمحل واحد. */
  async paymentsBetween(from, to, shopId = null) {
    const sql = `SELECT id, shop_id, amount, plan_id, from_ms, until_ms, note, paid_at FROM payments
                 WHERE until_ms > ? AND from_ms < ?${shopId ? ' AND shop_id = ?' : ''} ORDER BY from_ms`;
    const q = this.db.prepare(sql);
    return ((await (shopId ? q.bind(from, to, shopId) : q.bind(from, to)).all()).results ?? []);
  }

  /** آخر دفعات محل (الأحدث أولاً). */
  async listPayments(shopId, limit = 30) {
    const r = await this.db
      .prepare('SELECT id, shop_id, amount, plan_id, from_ms, until_ms, note, paid_at FROM payments WHERE shop_id = ? ORDER BY paid_at DESC, id DESC LIMIT ?')
      .bind(shopId, limit)
      .all();
    return r.results ?? [];
  }

  /** يحذف دفعة سُجّلت خطأً (أو رُدّت للعميل). true إن وُجدت. */
  async deletePayment(shopId, id) {
    const r = await this.db.prepare('DELETE FROM payments WHERE shop_id = ? AND id = ?').bind(shopId, id).run();
    return (r.meta?.changes ?? 0) > 0;
  }

  /** يحذف إيراد دورات سُجّلت بعد [since] (إلغاء باقة اختيرت خطأً). */
  async undoRevenueSince(shopId, since) {
    await this.db.prepare('DELETE FROM revenue WHERE shop_id = ? AND created_at >= ?').bind(shopId, since).run();
  }

  /** عدد رسائل واتساب الصادرة لهذا الرقم هذا الشهر (حد ميتا المجاني 1000 لكل رقم). */
  async waOutThisMonth(shopId, now = Date.now()) {
    const month = new Date(now).toISOString().slice(0, 7);
    const r = await this.db
      .prepare("SELECT SUM(units2) n FROM spend WHERE shop_id = ? AND provider = 'gupshup' AND day >= ? AND day <= ?")
      .bind(shopId, `${month}-01`, `${month}-31`)
      .first();
    return Number(r?.n ?? 0);
  }

  /** true أول مرة فقط لكل (محل، مفتاح): تنبيه لا يتكرر. */
  async alertOnce(shopId, key, now = Date.now()) {
    const r = await this.db
      .prepare('INSERT INTO alerts_sent (shop_id, key, at) VALUES (?, ?, ?) ON CONFLICT(shop_id, key) DO NOTHING RETURNING at')
      .bind(shopId, key, now)
      .first();
    return !!r;
  }

  async pruneAlerts(olderThanMs, now = Date.now()) {
    await this.db.prepare('DELETE FROM alerts_sent WHERE at < ?').bind(now - olderThanMs).run();
  }

  /** كل المحلات للوحة الأدمن (بلا أسرار). */
  async allShops() {
    const { results } = await this.db
      .prepare('SELECT id, settings_json, plan_json, license_until, seen_at, created_at, secrets_enc FROM shops ORDER BY seen_at DESC')
      .all();
    return (results ?? []).map((r) => ({
      id: r.id,
      name: safeJson(r.settings_json).shopName || '',
      settings: safeJson(r.settings_json),
      plan: r.plan_json ? safeJson(r.plan_json) : null,
      licenseUntil: r.license_until ?? null,
      seenAt: r.seen_at ?? null,
      createdAt: r.created_at,
      _secretsEnc: r.secrets_enc,
    }));
  }

  /** عدّادات كل المحلات لفترات معيّنة: Map(shopId → {period: {kind: n}}) */
  async meterAll(fromDay) {
    const out = new Map();
    const { results } = await this.db.prepare('SELECT shop_id, period, kind, n FROM meter WHERE substr(period, 3) >= ?').bind(fromDay).all();
    for (const r of results ?? []) {
      const m = out.get(r.shop_id) ?? {};
      (m[r.period] ??= {})[r.kind] = Number(r.n);
      out.set(r.shop_id, m);
    }
    return out;
  }

  async pruneMeter(beforeDay) {
    await this.db.prepare("DELETE FROM meter WHERE substr(period, 3) < ?").bind(beforeDay).run();
  }

  // ───────────────────────── طلبات ربط واتساب ─────────────────────────

  async addWaRequest(shopId, { phone, name }, now = Date.now()) {
    const open = await this.db.prepare("SELECT id FROM wa_requests WHERE shop_id = ? AND status = 'new'").bind(shopId).first();
    if (open) {
      await this.db.prepare('UPDATE wa_requests SET phone = ?, name = ?, created_at = ? WHERE id = ?').bind(phone, name ?? null, now, open.id).run();
      return { id: open.id, updated: true };
    }
    const r = await this.db
      .prepare('INSERT INTO wa_requests (shop_id, phone, name, status, created_at) VALUES (?, ?, ?, ?, ?) RETURNING id')
      .bind(shopId, phone, name ?? null, 'new', now)
      .first();
    return { id: r.id, updated: false };
  }

  async listWaRequests({ shopId, status } = {}) {
    const where = [];
    const args = [];
    if (shopId) where.push('shop_id = ?'), args.push(shopId);
    if (status) where.push('status = ?'), args.push(status);
    const { results } = await this.db
      .prepare(`SELECT * FROM wa_requests ${where.length ? `WHERE ${where.join(' AND ')}` : ''} ORDER BY id DESC LIMIT 200`)
      .bind(...args)
      .all();
    return results ?? [];
  }

  async closeWaRequests(shopId, status, note = null, now = Date.now()) {
    await this.db.prepare("UPDATE wa_requests SET status = ?, note = ?, done_at = ? WHERE shop_id = ? AND status = 'new'")
      .bind(status, note, now, shopId).run();
  }

  // ───────────────────────── تيليغرام (بوت البرنامج) ─────────────────────────

  async createTgLink(shopId, ttlMs = 30 * 60e3, now = Date.now()) {
    const code = randomId(12);
    await this.db.prepare('DELETE FROM tg_links WHERE expires < ?').bind(now).run();
    await this.db.prepare('INSERT INTO tg_links (code, shop_id, expires) VALUES (?, ?, ?)').bind(code, shopId, now + ttlMs).run();
    return code;
  }

  /** يستهلك الرمز مرة واحدة. يعيد shopId أو null. */
  async takeTgLink(code, now = Date.now()) {
    const r = await this.db.prepare('DELETE FROM tg_links WHERE code = ? AND expires >= ? RETURNING shop_id').bind(String(code), now).first();
    return r?.shop_id ?? null;
  }

  // ───────────────────────── وسائط مؤقتة (بصمة الرد) ─────────────────────────

  async putMedia(type, b64, ttlMs = 3600e3, now = Date.now()) {
    const id = randomId(18);
    if (Math.random() < 0.2) await this.db.prepare('DELETE FROM media_tmp WHERE expires < ?').bind(now).run();
    await this.db.prepare('INSERT INTO media_tmp (id, type, b64, expires) VALUES (?, ?, ?, ?)').bind(id, type, b64, now + ttlMs).run();
    return id;
  }

  async getMedia(id, now = Date.now()) {
    return this.db.prepare('SELECT type, b64 FROM media_tmp WHERE id = ? AND expires >= ?').bind(String(id), now).first();
  }

  // ───────────────────────── تذاكر الذكاء (فاتورة مورد) ─────────────────────────

  async createTicket(shopId, kind, ttlMs = 30 * 60e3, now = Date.now()) {
    const id = randomId(18);
    if (Math.random() < 0.1) await this.db.prepare('DELETE FROM ai_tickets WHERE expires < ?').bind(now).run();
    await this.db.prepare('INSERT INTO ai_tickets (id, shop_id, kind, calls, expires) VALUES (?, ?, ?, 0, ?)').bind(id, shopId, kind, now + ttlMs).run();
    return id;
  }

  /** +1 استدعاء على التذكرة إن كانت سارية ولم تبلغ maxCalls. */
  async useTicket(shopId, id, maxCalls, now = Date.now()) {
    const r = await this.db
      .prepare('UPDATE ai_tickets SET calls = calls + 1 WHERE id = ? AND shop_id = ? AND expires >= ? AND calls < ? RETURNING kind, calls')
      .bind(String(id), shopId, now, maxCalls)
      .first();
    return r ?? null;
  }

  // ───────────────────────── المشتركون (شاشة المالك) ─────────────────────────

  /** كل المحلات مع حالة الترخيص وتقدير حجم بياناتها بالبايت. */
  async ownerShops() {
    const shops = (await this.db
      .prepare('SELECT id, settings_json, license_until, seen_at, created_at FROM shops ORDER BY seen_at DESC')
      .all()).results ?? [];
    const per = async (sql) => {
      const m = new Map();
      for (const r of (await this.db.prepare(sql).all()).results ?? []) m.set(r.shop_id, r);
      return m;
    };
    const B = (x) => `IFNULL(LENGTH(CAST(${x} AS BLOB)), 0)`;
    const products = await per(
      `SELECT shop_id, COUNT(*) n, SUM(${B('name')} + ${B('aliases')} + ${B('category')} + ${B('barcode')} + ${B('unit')}) b
       FROM products GROUP BY shop_id`,
    );
    const convs = await per(
      `SELECT shop_id, COUNT(*) n, SUM(${B('summary')} + ${B('facts_json')}) b, MAX(last_in_at) last FROM conversations GROUP BY shop_id`,
    );
    const msgs = await per(
      `SELECT c.shop_id, COUNT(*) n, SUM(${B('m.content')}) b FROM messages m JOIN conversations c ON c.id = m.conv_id GROUP BY c.shop_id`,
    );
    const orders = await per(`SELECT shop_id, COUNT(*) n, SUM(${B('items_json')} + ${B('address')} + ${B('note')}) b FROM orders GROUP BY shop_id`);
    const comments = await per(
      `SELECT shop_id, COUNT(*) n, SUM(${B('text')} + ${B('reply_public')} + ${B('reply_private')}) b FROM comment_replies GROUP BY shop_id`,
    );
    const links = await per(`SELECT shop_id, COUNT(*) n, SUM(${B('url')} + ${B('link_key')}) b FROM product_links GROUP BY shop_id`);
    const caps = await per(`SELECT shop_id, COUNT(*) n, SUM(${B('caption')}) b FROM post_captions GROUP BY shop_id`);
    const learned = await per(
      `SELECT shop_id, SUM(n) n, SUM(b) b FROM (
         SELECT shop_id, COUNT(*) n, SUM(${B('alias')} + ${B('candidates')}) b FROM learned_aliases GROUP BY shop_id
         UNION ALL SELECT shop_id, COUNT(*), SUM(${B('question')} + ${B('answer')}) FROM shop_faq GROUP BY shop_id
         UNION ALL SELECT shop_id, COUNT(*), SUM(${B('question')} + ${B('answer')}) FROM reply_examples GROUP BY shop_id
         UNION ALL SELECT shop_id, COUNT(*), SUM(${B('query')}) FROM search_misses GROUP BY shop_id
       ) GROUP BY shop_id`,
    );
    // تقريب: كل صف يكلّف ~100 بايت فوق نصوصه، والمواد تُفهرس مرة ثانية للبحث
    const est = (r, row, mult = 1) => (r ? Math.round((Number(r.b ?? 0) + Number(r.n ?? 0) * row) * mult) : 0);
    return shops.map((s) => {
      const p = products.get(s.id), c = convs.get(s.id), m = msgs.get(s.id), o = orders.get(s.id), k = comments.get(s.id);
      return {
        id: s.id,
        name: safeJson(s.settings_json).shopName || '',
        licenseUntil: s.license_until ?? null,
        seenAt: s.seen_at ?? null,
        createdAt: s.created_at,
        lastMessageAt: c?.last ?? null,
        counts: { products: p?.n ?? 0, conversations: c?.n ?? 0, messages: m?.n ?? 0, orders: o?.n ?? 0, comments: k?.n ?? 0 },
        bytes: est(p, 100, 2) + est(c, 150) + est(m, 80) + est(o, 120) + est(k, 150) + est(links.get(s.id), 60) + est(caps.get(s.id), 60) + est(learned.get(s.id), 80),
      };
    });
  }

  /** حجم القاعدة كلها كما تعيده D1 (إن توفر). */
  async dbSize() {
    const r = await this.db.prepare('SELECT 1').run();
    const n = Number(r?.meta?.size_after);
    return Number.isFinite(n) && n > 0 ? n : null;
  }

  /** يحذف كل بيانات المحل من الخادم. يعيد عدد الأوامر المنفّذة. */
  async purgeShop(shopId) {
    const q = (sql) => this.db.prepare(sql).bind(shopId);
    const stmts = [
      q('DELETE FROM messages WHERE conv_id IN (SELECT id FROM conversations WHERE shop_id = ?)'),
      q('DELETE FROM conversations WHERE shop_id = ?'),
      q('DELETE FROM products_fts WHERE shop_id = ?'),
      q('DELETE FROM products WHERE shop_id = ?'),
      q('DELETE FROM product_links WHERE shop_id = ?'),
      q('DELETE FROM post_captions WHERE shop_id = ?'),
      q('DELETE FROM orders WHERE shop_id = ?'),
      q('DELETE FROM comment_replies WHERE shop_id = ?'),
      q('DELETE FROM channels WHERE shop_id = ?'),
      q('DELETE FROM meta_apps WHERE shop_id = ?'),
      q('DELETE FROM fb_logins WHERE shop_id = ?'),
      ...[...LEARNING_TABLES, 'agent_errors'].map((t) => q(`DELETE FROM ${t} WHERE shop_id = ?`)),
      q('DELETE FROM shops WHERE id = ?'),
    ];
    await this._batch(stmts);
    return stmts.length;
  }

  // ───────────────────────── القنوات ─────────────────────────

  /** appId = تطبيق ميتا الذي صدر منه التوكن، linkedBy = مستخدم فيسبوك الذي ربط (للطريقة الثالثة). */
  async putChannel(shopId, { platform, externalId, token, label, appId = null, linkedBy = null, provider = null, hookId = null }) {
    const owner = await this.db
      .prepare('SELECT shop_id FROM channels WHERE platform = ? AND external_id = ?')
      .bind(platform, externalId)
      .first();
    if (owner && owner.shop_id !== shopId) return { ok: false, why: 'هذه القناة مربوطة بمحل آخر' };
    await this.db
      .prepare(
        `INSERT INTO channels (platform, external_id, shop_id, token_enc, label, created_at, app_id, linked_by, provider, hook_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(platform, external_id) DO UPDATE SET token_enc = excluded.token_enc, label = excluded.label,
           app_id = excluded.app_id, linked_by = excluded.linked_by, provider = excluded.provider,
           hook_id = COALESCE(excluded.hook_id, channels.hook_id)`,
      )
      .bind(platform, externalId, shopId, await encryptText(token, this.encKey), label ?? null, nowIso(),
        appId == null ? null : String(appId), linkedBy == null ? null : String(linkedBy), provider, hookId)
      .run();
    return { ok: true };
  }

  async deleteChannel(shopId, platform, externalId) {
    await this.db
      .prepare('DELETE FROM channels WHERE shop_id = ? AND platform = ? AND external_id = ?')
      .bind(shopId, platform, externalId)
      .run();
  }

  async listChannels(shopId) {
    const { results } = await this.db
      .prepare('SELECT platform, external_id, label, created_at, provider FROM channels WHERE shop_id = ? ORDER BY platform')
      .bind(shopId)
      .all();
    return results;
  }

  // ───────────────────────── إعداد الخادم (المالك) والاستهلاك ─────────────────────────

  /** قيمة مشفّرة من server_config، أو null. */
  async getServerConfig(k) {
    const r = await this.db.prepare('SELECT v_enc FROM server_config WHERE k = ?').bind(k).first();
    return r ? decryptJson(r.v_enc, this.encKey) : null;
  }

  async putServerConfig(k, value) {
    const t = nowIso();
    await this.db
      .prepare('INSERT INTO server_config (k, v_enc, updated_at) VALUES (?, ?, ?) ON CONFLICT(k) DO UPDATE SET v_enc = excluded.v_enc, updated_at = excluded.updated_at')
      .bind(k, await encryptJson(value, this.encKey), t)
      .run();
  }

  /** +1 لعدّاد اليوم (UTC). لا يرمي أبداً: العدّ لا يجوز أن يوقف طلباً. */
  async bumpUsage(k) {
    try {
      await this.db
        .prepare('INSERT INTO usage_daily (day, k, n) VALUES (?, ?, 1) ON CONFLICT(day, k) DO UPDATE SET n = n + 1')
        .bind(nowIso().slice(0, 10), k)
        .run();
    } catch {}
  }

  /** استهلاك آخر [days] أيام: [{day, webhook, api, oauth, total}] الأحدث أولاً، ومجموع استدعاءات النموذج اليوم. */
  async usageSummary(days = 7) {
    const since = new Date(Date.now() - (days - 1) * 864e5).toISOString().slice(0, 10);
    const { results } = await this.db.prepare('SELECT day, k, n FROM usage_daily WHERE day >= ? ORDER BY day DESC').bind(since).all();
    const byDay = new Map();
    for (const r of results) {
      const d = byDay.get(r.day) ?? { day: r.day, webhook: 0, api: 0, oauth: 0, total: 0 };
      if (r.k in d) d[r.k] = Number(r.n);
      d.total += Number(r.n);
      byDay.set(r.day, d);
    }
    const today = nowIso().slice(0, 10);
    const llm = await this.db.prepare('SELECT COALESCE(SUM(llm_calls), 0) AS n FROM shops WHERE llm_day = ?').bind(today).first();
    const counts = await this.db
      .prepare('SELECT (SELECT COUNT(*) FROM shops) AS shops, (SELECT COUNT(*) FROM channels) AS channels')
      .first();
    return { today, days: [...byDay.values()], llmCallsToday: Number(llm?.n ?? 0), shops: Number(counts?.shops ?? 0), channels: Number(counts?.channels ?? 0) };
  }

  // ───────────────────────── تطبيق ميتا الخاص بالمحل ─────────────────────────

  /** يحفظ App ID و App Secret. رابط الويب هوك ورمز التحقق يبقيان كما هما عند التحديث. */
  async putMetaApp(shopId, { appId, appSecret, name }) {
    const old = await this.getMetaApp(shopId);
    const hookId = old?.hookId ?? randomId(18);
    const verifyToken = old?.verifyToken ?? randomId(24);
    const t = nowIso();
    await this.db
      .prepare(
        `INSERT INTO meta_apps (shop_id, hook_id, app_id, secrets_enc, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(shop_id) DO UPDATE SET app_id = excluded.app_id, secrets_enc = excluded.secrets_enc, name = excluded.name, updated_at = excluded.updated_at`,
      )
      .bind(shopId, hookId, String(appId), await encryptJson({ appSecret, verifyToken }, this.encKey), name ?? null, t, t)
      .run();
    return { hookId, verifyToken };
  }

  async getMetaApp(shopId) {
    const r = await this.db.prepare('SELECT * FROM meta_apps WHERE shop_id = ?').bind(shopId).first();
    return r ? this._metaApp(r) : null;
  }

  /** الويب هوك الخاص: /webhooks/meta/s/<hookId> → المحل وسرّ تطبيقه. */
  async metaAppByHook(hookId) {
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(String(hookId ?? ''))) return null;
    const r = await this.db.prepare('SELECT * FROM meta_apps WHERE hook_id = ?').bind(hookId).first();
    return r ? this._metaApp(r) : null;
  }

  async _metaApp(r) {
    const s = await decryptJson(r.secrets_enc, this.encKey);
    return { shopId: r.shop_id, hookId: r.hook_id, appId: r.app_id, name: r.name, appSecret: s.appSecret, verifyToken: s.verifyToken };
  }

  /** القناة التي وصلت إليها الرسالة → المحل ورمزها. */
  async channelFor(platform, externalId) {
    const r = await this.db
      .prepare('SELECT * FROM channels WHERE platform = ? AND external_id = ?')
      .bind(platform, String(externalId))
      .first();
    if (!r) return null;
    return channelView(r, platform, await decryptText(r.token_enc, this.encKey));
  }

  /** قناة واتساب عبر مزوّد برابط ويب هوكها السري. */
  async channelByHook(hookId) {
    const r = await this.db.prepare('SELECT * FROM channels WHERE hook_id = ?').bind(String(hookId)).first();
    if (!r) return null;
    return channelView(r, r.platform, await decryptText(r.token_enc, this.encKey));
  }

  // ───────────────────────── جلسات «تسجيل الدخول بفيسبوك» ─────────────────────────

  async createFbLogin(shopId, ttlMs = 15 * 60e3) {
    const id = randomId(24);
    await this.db
      .prepare('INSERT INTO fb_logins (id, shop_id, stage, expires_at, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(id, shopId, 'new', Date.now() + ttlMs, nowIso())
      .run();
    return id;
  }

  /** الجلسة إن كانت صالحة ولم تنتهِ مدتها، مع بياناتها مفكوكة التشفير. */
  async getFbLogin(id) {
    if (!/^[A-Za-z0-9_-]{16,64}$/.test(String(id ?? ''))) return null;
    const r = await this.db.prepare('SELECT * FROM fb_logins WHERE id = ?').bind(id).first();
    if (!r || Number(r.expires_at) < Date.now()) return null;
    return {
      id: r.id,
      shopId: r.shop_id,
      stage: r.stage,
      cookieHash: r.cookie_hash,
      csrfHash: r.csrf_hash,
      data: r.data_enc ? await decryptJson(r.data_enc, this.encKey) : null,
    };
  }

  /** ينقل الجلسة من مرحلة إلى أخرى مرة واحدة فقط (يعيد false إن سبقه طلب آخر). data=null يمسح البيانات. */
  async moveFbLogin(id, fromStage, { stage, cookieHash, csrfHash, data }) {
    const sets = ['stage = ?'];
    const args = [stage];
    const add = (col, v) => {
      sets.push(`${col} = ?`);
      args.push(v);
    };
    if (cookieHash !== undefined) add('cookie_hash', cookieHash);
    if (csrfHash !== undefined) add('csrf_hash', csrfHash);
    if (data !== undefined) add('data_enc', data === null ? null : await encryptJson(data, this.encKey));
    const r = await this.db
      .prepare(`UPDATE fb_logins SET ${sets.join(', ')} WHERE id = ? AND stage = ? AND expires_at >= ? RETURNING id`)
      .bind(...args, id, fromStage, Date.now())
      .first();
    return !!r;
  }

  async pruneFbLogins() {
    await this.db.prepare('DELETE FROM fb_logins WHERE expires_at < ?').bind(Date.now() - 3600e3).run();
  }

  // ───────────────────────── حذف البيانات بطلب من ميتا ─────────────────────────

  /** يحذف القنوات التي ربطها مستخدم فيسبوك معيّن عبر تطبيق معيّن، ويسجّل رمز تأكيد. */
  async deleteLinkedBy(appId, userId, code) {
    const { results } = await this.db
      .prepare('SELECT platform, external_id FROM channels WHERE app_id = ? AND linked_by = ?')
      .bind(String(appId), String(userId))
      .all();
    await this.db.prepare('DELETE FROM channels WHERE app_id = ? AND linked_by = ?').bind(String(appId), String(userId)).run();
    await this.db
      .prepare('INSERT INTO data_deletions (code, removed, created_at) VALUES (?, ?, ?) ON CONFLICT(code) DO NOTHING')
      .bind(code, results.length, nowIso())
      .run();
    return results.length;
  }

  async getDeletion(code) {
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(String(code ?? ''))) return null;
    return this.db.prepare('SELECT code, removed, created_at FROM data_deletions WHERE code = ?').bind(code).first();
  }

  // ───────────────────────── الكاتالوج ─────────────────────────

  /**
   * يحدّث المواد والروابط. [full] = هذه كل المواد: ما ليس فيها يُحذف (مزامنة أولى/إصلاح).
   * @param {{products?: any[], deleted?: number[], links?: any[], full?: boolean}} p
   */
  async syncCatalog(shopId, { products = [], deleted = [], links = [], full = false }) {
    const t = nowIso();
    const stmts = [];
    const names = products.length ? await this.noteNames(shopId) : new Map();
    if (full) {
      stmts.push(this.db.prepare('DELETE FROM products_fts WHERE shop_id = ?').bind(shopId));
      stmts.push(this.db.prepare('DELETE FROM products WHERE shop_id = ?').bind(shopId));
      stmts.push(this.db.prepare('DELETE FROM product_links WHERE shop_id = ?').bind(shopId));
    }
    for (const pid of deleted) {
      stmts.push(
        this.db
          .prepare('DELETE FROM products_fts WHERE rowid = (SELECT rowid FROM products WHERE shop_id = ? AND pid = ?)')
          .bind(shopId, pid),
      );
      stmts.push(this.db.prepare('DELETE FROM products WHERE shop_id = ? AND pid = ?').bind(shopId, pid));
      stmts.push(this.db.prepare('DELETE FROM product_links WHERE shop_id = ? AND pid = ?').bind(shopId, pid));
      stmts.push(this.db.prepare('DELETE FROM product_notes WHERE shop_id = ? AND pid = ?').bind(shopId, pid));
    }
    for (const p of products) {
      const pid = Number(p.id);
      if (!Number.isInteger(pid) || !String(p.name ?? '').trim()) continue;
      const aliases = cleanAliases(p.aliases);
      stmts.push(
        this.db
          .prepare(
            `INSERT INTO products (shop_id, pid, name, unit, retail, wholesale, qty, category, barcode, aliases, added_at, avail_until, related, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(shop_id, pid) DO UPDATE SET name = excluded.name, unit = excluded.unit,
               retail = excluded.retail, wholesale = excluded.wholesale, qty = excluded.qty,
               category = excluded.category, barcode = excluded.barcode, aliases = excluded.aliases,
               added_at = excluded.added_at, avail_until = excluded.avail_until, related = excluded.related,
               updated_at = excluded.updated_at`,
          )
          .bind(shopId, pid, String(p.name).trim(), p.unit ?? null, num(p.retail), num(p.wholesale), num(p.qty),
            p.category ?? null, p.barcode ?? null, aliases, msTime(p.addedAt), msTime(p.availUntil), relatedIds(p.related, pid), t),
      );
      stmts.push(
        this.db
          .prepare('DELETE FROM products_fts WHERE rowid = (SELECT rowid FROM products WHERE shop_id = ? AND pid = ?)')
          .bind(shopId, pid),
      );
      stmts.push(
        this.db
          .prepare(
            'INSERT INTO products_fts (rowid, norm, shop_id, pid) SELECT rowid, ?, ?, ? FROM products WHERE shop_id = ? AND pid = ?',
          )
          .bind(indexText(p.name, p.category, p.barcode, aliases, names.get(pid)), shopId, pid, shopId, pid),
      );
    }
    for (const l of links) {
      if (!l.key || !Number.isInteger(Number(l.pid))) continue;
      stmts.push(
        l.remove
          ? this.db.prepare('DELETE FROM product_links WHERE shop_id = ? AND link_key = ?').bind(shopId, l.key)
          : this.db
              .prepare(
                `INSERT INTO product_links (shop_id, link_key, pid, url) VALUES (?, ?, ?, ?)
                 ON CONFLICT(shop_id, link_key) DO UPDATE SET pid = excluded.pid, url = excluded.url`,
              )
              .bind(shopId, l.key, Number(l.pid), l.url ?? null),
      );
    }
    stmts.push(
      full
        ? this.db.prepare('UPDATE shops SET catalog_synced_at = ?, fts_v = ? WHERE id = ?').bind(t, FTS_V, shopId)
        : this.db.prepare('UPDATE shops SET catalog_synced_at = ? WHERE id = ?').bind(t, shopId),
    );
    await this._batch(stmts);
  }

  async catalogCounts(shopId) {
    const a = await this.db
      .prepare(`SELECT COUNT(*) AS n, SUM(CASE WHEN TRIM(IFNULL(category, '')) = '' THEN 1 ELSE 0 END) AS nocat FROM products WHERE shop_id = ?`)
      .bind(shopId)
      .first();
    const b = await this.db.prepare('SELECT COUNT(*) AS n FROM product_links WHERE shop_id = ?').bind(shopId).first();
    // uncategorized: كم مادة وصلت بلا قسم (القسم يُرفع من بطاقة المادة في البرنامج)
    return { products: a?.n ?? 0, links: b?.n ?? 0, uncategorized: a?.nocat ?? 0 };
  }

  /** يعيد فهرسة مواد المحل إن كانت مفهرسة بطريقة أقدم (مرة واحدة بعد كل تحديث للتطبيع). */
  async ensureIndex(shopId) {
    const s = await this.db.prepare('SELECT fts_v FROM shops WHERE id = ?').bind(shopId).first();
    if (!s || Number(s.fts_v) >= FTS_V) return;
    const { results } = await this.db
      .prepare(`SELECT p.rowid, p.pid, p.name, p.category, p.barcode, p.aliases, COALESCE(n.owner_names, n.gen_names) AS ai_names
                FROM products p ${J_NOTES} WHERE p.shop_id = ?`)
      .bind(shopId)
      .all();
    const stmts = [this.db.prepare('DELETE FROM products_fts WHERE shop_id = ?').bind(shopId)];
    for (const p of results) {
      stmts.push(
        this.db
          .prepare('INSERT INTO products_fts (rowid, norm, shop_id, pid) VALUES (?, ?, ?, ?)')
          .bind(p.rowid, indexText(p.name, p.category, p.barcode, p.aliases, namesText(p.ai_names)), shopId, p.pid),
      );
    }
    stmts.push(this.db.prepare('UPDATE shops SET fts_v = ? WHERE id = ?').bind(FTS_V, shopId));
    await this._batch(stmts);
  }

  /** الأسماء الشائعة الفعّالة لمواد المحل: Map pid → نص للفهرس. */
  async noteNames(shopId) {
    const { results } = await this.db
      .prepare('SELECT pid, COALESCE(owner_names, gen_names) AS names FROM product_notes WHERE shop_id = ?')
      .bind(shopId)
      .all();
    return new Map((results ?? []).map((r) => [Number(r.pid), namesText(r.names)]));
  }

  /** يعيد فهرسة مواد محددة (بعد توليد وصفها أو تعديله). */
  async reindexProducts(shopId, pids) {
    const ids = [...new Set(pids.map(Number).filter(Number.isInteger))];
    for (let i = 0; i < ids.length; i += 50) {
      const part = ids.slice(i, i + 50);
      const { results } = await this.db
        .prepare(
          `SELECT p.rowid, p.pid, p.name, p.category, p.barcode, p.aliases, COALESCE(n.owner_names, n.gen_names) AS ai_names
           FROM products p ${J_NOTES} WHERE p.shop_id = ? AND p.pid IN (${part.map(() => '?').join(',')})`,
        )
        .bind(shopId, ...part)
        .all();
      const stmts = [];
      for (const p of results ?? []) {
        stmts.push(this.db.prepare('DELETE FROM products_fts WHERE rowid = ?').bind(p.rowid));
        stmts.push(
          this.db
            .prepare('INSERT INTO products_fts (rowid, norm, shop_id, pid) VALUES (?, ?, ?, ?)')
            .bind(p.rowid, indexText(p.name, p.category, p.barcode, p.aliases, namesText(p.ai_names)), shopId, p.pid),
        );
      }
      if (stmts.length) await this._batch(stmts);
    }
  }

  /**
   * بحث يفهم اللهجة والأخطاء: كل الكلمات (بصيغها البديلة) أولاً، ثم أيٌّ منها، ثم بدايات الكلمات.
   * كلمات السؤال («بيش، شكد، اكو، عندكم...») لا تدخل البحث.
   */
  async searchProducts(shopId, text, limit = 6) {
    return (await this.searchLevels(shopId, text, limit)).rows;
  }

  /**
   * مثل searchProducts ومعه درجة الثقة: alias (مرادف متعلَّم) أو all (كل كلمات الزبون في اسم المادة) دقيقة،
   * و any (بعض الكلمات) أو fuzzy (بدايات الكلمات) تقريبية، و none لا شيء.
   * @returns {Promise<{rows: any[], level: 'alias'|'all'|'any'|'fuzzy'|'none'}>}
   */
  async searchLevels(shopId, text, limit = 6) {
    // مرادفات تعلّمها الموظف من طلبات الزبائن أو كتبها صاحب المحل: موادها أولاً
    const learned = await aliasPids(this.db, shopId, text, limit).catch(() => []);
    const first = learned.length ? await this.getProducts(shopId, learned) : [];
    first.sort((a, b) => learned.indexOf(Number(a.pid)) - learned.indexOf(Number(b.pid)));
    const base = first.length ? 'alias' : 'none';
    const queries = searchQueryLevels(text);
    if (!queries.length) return { rows: first, level: base };
    await this.ensureIndex(shopId);
    for (const { q, level } of queries) {
      const { results } = await this.db
        .prepare(
          `SELECT ${P_NOTES} FROM products_fts f JOIN products p ON p.rowid = f.rowid ${J_NOTES}
           WHERE products_fts MATCH ? AND f.shop_id = ? ORDER BY bm25(products_fts) LIMIT ?`,
        )
        .bind(q, shopId, limit)
        .all();
      if (results.length) {
        const seen = new Set(first.map((p) => Number(p.pid)));
        return { rows: [...first, ...results.filter((p) => !seen.has(Number(p.pid)))].slice(0, limit), level: first.length ? 'alias' : level };
      }
    }
    return { rows: first, level: base };
  }

  /** كل مواد المحل باختصار (رقم، اسم، قسم) حتى [limit]: للبحث الذكي في المحل الصغير. */
  async productNames(shopId, limit = 120) {
    const { results } = await this.db
      .prepare(`SELECT p.pid, p.name, p.category, p.aliases, COALESCE(n.owner_desc, n.gen_desc) AS about, COALESCE(n.owner_names, n.gen_names) AS ai_names
                FROM products p ${J_NOTES} WHERE p.shop_id = ? ORDER BY p.pid LIMIT ?`)
      .bind(shopId, limit + 1)
      .all();
    return results ?? [];
  }

  /** رقم واسم كل مواد المحل (لتجميعها بأنواعها في البحث الذكي). */
  async allNames(shopId) {
    const { results } = await this.db.prepare('SELECT pid, name FROM products WHERE shop_id = ?').bind(shopId).all();
    return results ?? [];
  }

  /** عينة من المواد (الأحدث تعديلاً أولاً) لنظرة عامة على ما يبيعه المحل. */
  async catalogSample(shopId, limit = 300) {
    const { results } = await this.db
      .prepare('SELECT pid, name, unit, retail, wholesale, qty, category, added_at, avail_until FROM products WHERE shop_id = ? ORDER BY updated_at DESC, pid LIMIT ?')
      .bind(shopId, limit)
      .all();
    return results ?? [];
  }

  /** عدة مواد بأرقامها (للمواد المرتبطة). */
  async getProducts(shopId, pids, max = 30) {
    const ids = [...new Set(pids.map(Number).filter(Number.isInteger))].slice(0, max);
    const out = [];
    // D1 يقبل حتى 100 قيمة في الطلب الواحد
    for (let i = 0; i < ids.length; i += 90) {
      const part = ids.slice(i, i + 90);
      const { results } = await this.db
        .prepare(`SELECT ${P_NOTES} FROM products p ${J_NOTES} WHERE p.shop_id = ? AND p.pid IN (${part.map(() => '?').join(',')})`)
        .bind(shopId, ...part)
        .all();
      out.push(...(results ?? []));
    }
    return out;
  }


  async getProduct(shopId, pid) {
    return this.db.prepare(`SELECT ${P_NOTES} FROM products p ${J_NOTES} WHERE p.shop_id = ? AND p.pid = ?`).bind(shopId, Number(pid)).first();
  }

  /** رابط منشور واحد (https) لكل مادة لها منشور مسجّل: Map pid → url. */
  async postLinks(shopId, pids) {
    const out = new Map();
    const list = [...new Set(pids.map(Number).filter(Number.isInteger))].slice(0, 90);
    if (!list.length) return out;
    const { results } = await this.db
      .prepare(`SELECT pid, url FROM product_links WHERE shop_id = ? AND pid IN (${list.map(() => '?').join(',')}) AND url LIKE 'https://%' ORDER BY link_key`)
      .bind(shopId, ...list)
      .all();
    for (const r of results) if (!out.has(Number(r.pid))) out.set(Number(r.pid), r.url);
    return out;
  }

  /** مفاتيح منشورات مربوطة نحتاج نصها: لم نحاول بعد، أو لم نجد نصاً قبل [retryBefore]، أو قديمة قبل [staleBefore]. */
  async captionsToFetch(shopId, retryBefore, staleBefore, limit = 60) {
    const { results } = await this.db
      .prepare(
        `SELECT l.link_key FROM product_links l
         LEFT JOIN post_captions c ON c.shop_id = l.shop_id AND c.link_key = l.link_key
         WHERE l.shop_id = ? AND (l.link_key LIKE 'facebook:%' OR l.link_key LIKE 'instagram:%')
           AND (c.link_key IS NULL OR (c.caption = '' AND c.fetched_at < ?) OR c.fetched_at < ?)
         ORDER BY c.fetched_at IS NOT NULL, c.fetched_at LIMIT ?`,
      )
      .bind(shopId, retryBefore, staleBefore, limit)
      .all();
    return results.map((r) => r.link_key);
  }

  async putCaptions(shopId, rows, now = Date.now()) {
    if (!rows.length) return;
    await this._batch(
      rows.map((r) =>
        this.db
          .prepare(
            `INSERT INTO post_captions (shop_id, link_key, caption, fetched_at) VALUES (?, ?, ?, ?)
             ON CONFLICT(shop_id, link_key) DO UPDATE SET caption = excluded.caption, fetched_at = excluded.fetched_at`,
          )
          .bind(shopId, r.key, String(r.caption ?? '').slice(0, 2200), now),
      ),
    );
  }

  /** نص منشور محفوظ (مربوط أو لا)، أو null إن لم نحاول بعد. */
  async captionOf(shopId, key) {
    return this.db.prepare('SELECT caption, fetched_at FROM post_captions WHERE shop_id = ? AND link_key = ?').bind(shopId, key).first();
  }

  /** نصوص المنشورات المربوطة بمواد موجودة. */
  async linkedCaptions(shopId) {
    const { results } = await this.db
      .prepare(
        `SELECT c.link_key, c.caption, l.pid FROM post_captions c
         JOIN product_links l ON l.shop_id = c.shop_id AND l.link_key = c.link_key
         WHERE c.shop_id = ? AND c.caption <> '' LIMIT 800`,
      )
      .bind(shopId)
      .all();
    return results;
  }

  async productByLink(shopId, key) {
    return this.db
      .prepare(`SELECT ${P_NOTES} FROM product_links l JOIN products p ON p.shop_id = l.shop_id AND p.pid = l.pid ${J_NOTES} WHERE l.shop_id = ? AND l.link_key = ?`)
      .bind(shopId, key)
      .first();
  }

  // ───────────────────────── المحادثات والذاكرة ─────────────────────────

  /** أول مرة: تُنشأ. يعيد المحادثة بعد تسجيل الرسالة الواردة. */
  async recordInbound({ shopId, platform, channelId, userId, userName, text }) {
    const id = `${shopId}|${platform}|${userId}`;
    const t = nowIso();
    await this.db
      .prepare(
        `INSERT INTO conversations (id, shop_id, platform, channel_id, user_id, user_name, created_at, last_in_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(id) DO UPDATE SET last_in_at = excluded.last_in_at, channel_id = excluded.channel_id,
           user_name = COALESCE(excluded.user_name, conversations.user_name)`,
      )
      .bind(id, shopId, platform, String(channelId), String(userId), userName ?? null, t, t)
      .run();
    const m = await this.db
      .prepare('INSERT INTO messages (conv_id, role, content, created_at) VALUES (?, ?, ?, ?) RETURNING id')
      .bind(id, 'user', text, t)
      .first();
    await this.db.prepare('UPDATE conversations SET latest_in = ? WHERE id = ?').bind(m.id, id).run();
    return { convId: id, messageId: m.id };
  }

  async getConversation(convId) {
    const r = await this.db.prepare('SELECT * FROM conversations WHERE id = ?').bind(convId).first();
    if (!r) return null;
    return { ...r, facts: safeJson(r.facts_json) };
  }

  /** يغيّر نص رسالة واردة (بعد تحويل البصمة الصوتية إلى نص). */
  async setMessageText(messageId, content) {
    await this.db.prepare('UPDATE messages SET content = ? WHERE id = ?').bind(content, messageId).run();
  }

  async addMessage(convId, role, content) {
    await this.db
      .prepare('INSERT INTO messages (conv_id, role, content, created_at) VALUES (?, ?, ?, ?)')
      .bind(convId, role, content, nowIso())
      .run();
    if (role !== 'user') await this.db.prepare('UPDATE conversations SET last_out_at = ? WHERE id = ?').bind(nowIso(), convId).run();
  }

  /** آخر [n] رسالة بترتيب زمني. */
  async recentMessages(convId, n) {
    const { results } = await this.db
      .prepare('SELECT id, role, content, created_at FROM messages WHERE conv_id = ? ORDER BY id DESC LIMIT ?')
      .bind(convId, n)
      .all();
    return results.reverse();
  }

  async countMessages(convId) {
    const r = await this.db.prepare('SELECT COUNT(*) AS n FROM messages WHERE conv_id = ?').bind(convId).first();
    return r?.n ?? 0;
  }

  /** يضع الملخص الجديد ويحذف الرسائل التي دخلت فيه (حتى [uptoId]). */
  async compact(convId, summary, uptoId) {
    await this._batch([
      this.db.prepare('UPDATE conversations SET summary = ? WHERE id = ?').bind(summary, convId),
      this.db.prepare('DELETE FROM messages WHERE conv_id = ? AND id <= ?').bind(convId, uptoId),
    ]);
  }

  async mergeFacts(convId, facts) {
    const c = await this.getConversation(convId);
    const merged = { ...(c?.facts ?? {}) };
    for (const [k, v] of Object.entries(facts ?? {})) if (v != null && String(v).trim()) merged[k] = String(v).trim().slice(0, 200);
    await this.db.prepare('UPDATE conversations SET facts_json = ? WHERE id = ?').bind(JSON.stringify(merged), convId).run();
    return merged;
  }

  async setState(convId, state, untilIso = null) {
    await this.db.prepare('UPDATE conversations SET state = ?, state_until = ? WHERE id = ?').bind(state, untilIso, convId).run();
  }

  async listConversations(shopId, { state, limit = 50 } = {}) {
    const { results } = await this.db
      .prepare(
        `SELECT id, platform, user_name, state, state_until, last_in_at, last_out_at, summary FROM conversations
         WHERE shop_id = ? ${state ? 'AND state = ?' : ''} ORDER BY last_in_at DESC LIMIT ?`,
      )
      .bind(...(state ? [shopId, state, limit] : [shopId, limit]))
      .all();
    return results;
  }

  // ───────────────────────── منع التكرار ─────────────────────────

  /** true أول مرة فقط لهذا المفتاح. */
  async claimMessage(key) {
    const r = await this.db
      .prepare('INSERT INTO processed (msg_key, at) VALUES (?, ?) ON CONFLICT(msg_key) DO NOTHING RETURNING msg_key')
      .bind(key, Date.now())
      .first();
    return !!r;
  }

  async pruneProcessed(olderThanMs) {
    await this.db.prepare('DELETE FROM processed WHERE at < ?').bind(Date.now() - olderThanMs).run();
  }

  // ───────────────────────── الطلبات ─────────────────────────

  async createOrder({ shopId, convId, platform, customerName, phone, address, items, note }) {
    const r = await this.db
      .prepare(
        `INSERT INTO orders (shop_id, conv_id, platform, customer_name, phone, address, items_json, note, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING id`,
      )
      .bind(shopId, convId, platform, customerName ?? null, phone ?? null, address ?? null, JSON.stringify(items), note ?? null, nowIso())
      .first();
    await this._changed(shopId, 'order');
    return r.id;
  }

  /** طلبات المحادثة المفتوحة (تحجز كمية) خلال مدة الحجز. */
  async openOrdersOf(convId, days = RESERVE_DAYS) {
    const since = new Date(Date.now() - days * 86400e3).toISOString();
    const r = await this.db
      .prepare("SELECT COUNT(*) AS n FROM orders WHERE conv_id = ? AND status IN ('new', 'pulled') AND created_at > ?")
      .bind(convId, since)
      .first();
    return Number(r?.n ?? 0);
  }

  /** وقت آخر طلب في المحادثة (لمنع تسجيل الطلب نفسه مرتين). */
  async lastOrderAt(convId) {
    const r = await this.db.prepare('SELECT MAX(created_at) AS t FROM orders WHERE conv_id = ?').bind(convId).first();
    return r?.t ?? null;
  }

  /** سلة المحادثة: آخر ما سعّره الخادم للزبون (quote_order)، أو null بعد تسجيل الطلب. */
  async setCart(convId, cart) {
    const c = await this.getConversation(convId);
    const facts = { ...(c?.facts ?? {}) };
    if (cart) facts.cart = cart;
    else delete facts.cart;
    await this.db.prepare('UPDATE conversations SET facts_json = ? WHERE id = ?').bind(JSON.stringify(facts), convId).run();
    return facts;
  }

  async listOrders(shopId, afterId = 0, limit = 100) {
    const { results } = await this.db
      .prepare('SELECT * FROM orders WHERE shop_id = ? AND id > ? ORDER BY id LIMIT ?')
      .bind(shopId, afterId, limit)
      .all();
    return results.map((o) => ({ ...o, items: safeJson(o.items_json, []), items_json: undefined }));
  }

  /**
   * ملخص خفيف جداً يسأله التطبيق كل بضع ثوانٍ: آخر رقم طلب، وعدد التعليقات المنتظرة وأحدثها.
   * التطبيق لا يسحب القوائم إلا إذا تغيّر شيء.
   */
  async inbox(shopId) {
    const [o, c] = await this.db.batch([
      this.db.prepare('SELECT COALESCE(MAX(id), 0) AS last_order_id FROM orders WHERE shop_id = ?').bind(shopId),
      this.db
        .prepare("SELECT COUNT(*) AS n, COALESCE(MAX(created_at), 0) AS last FROM comment_replies WHERE shop_id = ? AND status = 'pending'")
        .bind(shopId),
    ]);
    const oc = (o?.results ?? o)?.[0] ?? {};
    const cc = (c?.results ?? c)?.[0] ?? {};
    return { last_order_id: oc.last_order_id ?? 0, pending_comments: cc.n ?? 0, comments_stamp: `${cc.n ?? 0}:${cc.last ?? 0}` };
  }

  /**
   * الكمية المحجوزة لكل مادة: طلبات لم يحوّلها المحل لفاتورة ولم يرفضها بعد (خلال آخر [days] أيام).
   * بعد الفاتورة تنقص الكمية في البرنامج نفسه، فيُغلق الطلب هنا كي لا تُطرح مرتين.
   */
  async reservedQty(shopId, pids, days = RESERVE_DAYS) {
    const ids = [...new Set(pids.map(Number).filter(Number.isInteger))].slice(0, 300);
    const out = new Map();
    const since = new Date(Date.now() - days * 86400e3).toISOString();
    for (let i = 0; i < ids.length; i += 90) {
      const part = ids.slice(i, i + 90);
      const { results } = await this.db
        .prepare(
          `SELECT CAST(json_extract(j.value, '$.id') AS INTEGER) AS pid, SUM(json_extract(j.value, '$.qty')) AS qty
           FROM orders o, json_each(o.items_json) j
           WHERE o.shop_id = ? AND o.status IN ('new', 'pulled') AND o.created_at > ?
             AND CAST(json_extract(j.value, '$.id') AS INTEGER) IN (${part.map(() => '?').join(',')})
           GROUP BY pid`,
        )
        .bind(shopId, since, ...part)
        .all();
      for (const r of results ?? []) out.set(Number(r.pid), Number(r.qty) || 0);
    }
    return out;
  }


  /** البرنامج يبلغ أن الطلب صار فاتورة (invoiced) أو رُفض (rejected): يُفك حجز كميته. */
  async closeOrders(shopId, ids, status) {
    if (!ids.length) return;
    // أُرجع بعد الرفض: يعود محجوزاً. الفاتورة نهائية.
    const sql = status === 'open'
      ? "UPDATE orders SET status = 'pulled' WHERE shop_id = ? AND id = ? AND status = 'rejected'"
      : `UPDATE orders SET status = '${status === 'rejected' ? 'rejected' : 'invoiced'}' WHERE shop_id = ? AND id = ? AND status IN ('new', 'pulled')`;
    await this._batch(ids.map((id) => this.db.prepare(sql).bind(shopId, id)));
  }

  async ackOrders(shopId, ids) {
    // تأكيد الاستلام لا يعيد فتح طلب أُغلق (إعادة إرسال متأخرة بعد الفاتورة أو الرفض)
    await this._batch(ids.map((id) => this.db.prepare("UPDATE orders SET status = 'pulled' WHERE shop_id = ? AND id = ? AND status = 'new'").bind(shopId, id)));
  }

  // ───────────────────────── التعليقات ─────────────────────────

  /** يسجّل التعليق أول مرة فقط (منع التكرار). false = سُجّل من قبل. */
  async insertComment(c) {
    const now = Date.now();
    const r = await this.db
      .prepare(
        `INSERT INTO comment_replies (comment_id, platform, shop_id, channel_id, post_id, from_id, from_name, text, product_pid,
           reply_public, reply_private, status, note, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(platform, comment_id) DO NOTHING RETURNING comment_id`,
      )
      .bind(c.commentId, c.platform, c.shopId, c.channelId, c.postId ?? null, c.fromId ?? null, c.fromName ?? null, c.text,
        c.productPid ?? null, c.public ?? null, c.private ?? null, c.status, c.note ?? null, c.createdAt ?? now, now)
      .first();
    if (r && c.status === 'pending') await this._changed(c.shopId, 'comment');
    return !!r;
  }

  /** نقل حالة ذري: يفشل (null) إن لم تكن الحالة الحالية [from]. */
  async moveComment(shopId, platform, commentId, from, patch) {
    const sets = ['status = ?', 'updated_at = ?'];
    const args = [patch.status, Date.now()];
    for (const [k, col] of [['public', 'reply_public'], ['private', 'reply_private'], ['note', 'note'], ['sentAt', 'sent_at']]) {
      if (k in patch) {
        sets.push(`${col} = ?`);
        args.push(patch[k] ?? null);
      }
    }
    return this.db
      .prepare(`UPDATE comment_replies SET ${sets.join(', ')} WHERE shop_id = ? AND platform = ? AND comment_id = ? AND status = ? RETURNING *`)
      .bind(...args, shopId, platform, commentId, from)
      .first();
  }

  async getComment(shopId, platform, commentId) {
    return this.db.prepare('SELECT * FROM comment_replies WHERE shop_id = ? AND platform = ? AND comment_id = ?').bind(shopId, platform, commentId).first();
  }

  async listComments(shopId, { status, limit = 50 } = {}) {
    const { results } = await this.db
      .prepare(
        `SELECT comment_id, platform, channel_id, post_id, from_name, text, product_pid, reply_public, reply_private, status, note, created_at, sent_at
         FROM comment_replies WHERE shop_id = ? ${status ? 'AND status = ?' : ''} ORDER BY created_at DESC LIMIT ?`,
      )
      .bind(...(status ? [shopId, status, limit] : [shopId, limit]))
      .all();
    return results;
  }

  /** كم رداً خرج من المحل منذ [sinceMs] (حد الإرسال بالساعة). */
  async countSentComments(shopId, sinceMs) {
    const r = await this.db.prepare('SELECT COUNT(*) AS n FROM comment_replies WHERE shop_id = ? AND sent_at >= ?').bind(shopId, sinceMs).first();
    return r?.n ?? 0;
  }

  async pruneComments(olderThanMs) {
    await this.db.prepare('DELETE FROM comment_replies WHERE created_at < ?').bind(Date.now() - olderThanMs).run();
  }
}

/** أسماء المادة الأخرى: مصفوفة أو نص مفصول بفواصل/أسطر ← نص مرتب قصير، أو null. */
export function cleanAliases(v) {
  const list = (Array.isArray(v) ? v : String(v ?? '').split(/[\n,،;؛|]+/))
    .map((a) => String(a ?? '').replace(/\s+/g, ' ').trim().slice(0, 60))
    .filter(Boolean);
  const out = [...new Set(list)].slice(0, 15).join('، ');
  return out ? out.slice(0, 600) : null;
}

/** أرقام المواد المرتبطة (من «البحث الذكي» في البرنامج) نصاً: أربعة على الأكثر، بلا المادة نفسها. */
export function relatedIds(list, self) {
  if (!Array.isArray(list)) return null;
  const ids = [...new Set(list.map(Number).filter((n) => Number.isInteger(n) && n !== self))].slice(0, 4);
  return ids.length ? ids.join(',') : null;
}

/** الطلب المفتوح يحجز كميته هذه المدة على الأكثر، حتى لا يحبس طلب منسي المادة إلى الأبد. */
export const RESERVE_DAYS = 3;

/** وقت بالميلي ثانية من رقم أو نص تاريخ، أو null. */
export function msTime(v) {
  if (v == null || v === '') return null;
  const n = typeof v === 'number' ? v : /^\d+$/.test(String(v)) ? Number(v) : Date.parse(String(v));
  return Number.isFinite(n) && n > 0 ? Math.round(n) : null;
}

function num(v) {
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

/** صف قناة ← كائن الإرسال (التوكن مفكوك). */
function channelView(r, platform, token) {
  return {
    shopId: r.shop_id,
    platform,
    externalId: r.external_id,
    appId: r.app_id ?? null,
    provider: r.provider ?? null,
    hookId: r.hook_id ?? null,
    label: r.label ?? null,
    token,
  };
}

function safeJson(s, fallback = {}) {
  try {
    return s ? JSON.parse(s) : fallback;
  } catch {
    return fallback;
  }
}
