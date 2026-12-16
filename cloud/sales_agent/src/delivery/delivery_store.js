// 🗄️ جداول التوصيل في D1 (migrations/0018_delivery.sql). لا منطق شركة هنا — قراءة وكتابة فقط.
// حساب المحل عند الشركة (اسم المستخدم + كلمة المرور + الرمز) مشفّر AES-GCM بـ ENC_KEY.

import { decryptJson, encryptJson } from '../secrets.js';

const ACTIVE = "('pending','out','issue')";

function shipmentOf(r) {
  if (!r) return null;
  return {
    ref: r.ref,
    provider: r.provider,
    extId: r.ext_id,
    qrId: r.qr_id,
    hasReceipt: !!r.receipt_url,
    state: r.state,
    statusId: r.ext_status_id,
    status: r.ext_status,
    issueNote: r.issue_note,
    price: r.price,
    fee: r.fee,
    invoiceId: r.ext_invoice_id,
    paidByDriver: !!r.paid_by_driver,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
    syncedAt: r.synced_at,
  };
}

export class DeliveryStore {
  constructor(db, encKey) {
    this.db = db;
    this.encKey = encKey;
  }

  // ───────────── الحساب

  /** {username, password, token, status, lastError} أو null. */
  async account(shopId, provider) {
    const r = await this.db
      .prepare('SELECT secret, status, last_error FROM delivery_accounts WHERE shop_id = ? AND provider = ?')
      .bind(shopId, provider)
      .first();
    if (!r) return null;
    const s = await decryptJson(r.secret, this.encKey);
    return { username: s.username, password: s.password, token: s.token ?? null, status: r.status, lastError: r.last_error };
  }

  async saveAccount(shopId, provider, { username, password, token }, now = Date.now()) {
    const secret = await encryptJson({ username, password, token: token ?? null }, this.encKey);
    await this.db
      .prepare(
        `INSERT INTO delivery_accounts (shop_id, provider, secret, status, last_error, created_at, updated_at)
         VALUES (?, ?, ?, 'ok', NULL, ?, ?)
         ON CONFLICT(shop_id, provider) DO UPDATE SET secret = excluded.secret, status = 'ok', last_error = NULL, updated_at = excluded.updated_at`,
      )
      .bind(shopId, provider, secret, now, now)
      .run();
  }

  /** رمز جديد بعد دخول تلقائي (لا يغيّر اسم المستخدم وكلمة المرور). */
  async saveToken(shopId, provider, token, now = Date.now()) {
    const a = await this.account(shopId, provider);
    if (!a) return;
    await this.saveAccount(shopId, provider, { ...a, token }, now);
  }

  async markAccount(shopId, provider, status, error, now = Date.now()) {
    await this.db
      .prepare('UPDATE delivery_accounts SET status = ?, last_error = ?, updated_at = ? WHERE shop_id = ? AND provider = ?')
      .bind(status, error ? String(error).slice(0, 200) : null, now, shopId, provider)
      .run();
  }

  async deleteAccount(shopId, provider) {
    await this.db.prepare('DELETE FROM delivery_accounts WHERE shop_id = ? AND provider = ?').bind(shopId, provider).run();
  }

  // ───────────── الشحنات

  async shipment(shopId, ref) {
    return shipmentOf(await this.db.prepare('SELECT * FROM delivery_shipments WHERE shop_id = ? AND ref = ?').bind(shopId, ref).first());
  }

  /** يعدّ طلباً للمحل في نافذة الدقيقة الحالية (ذرياً) ويعيد العدد بعده. */
  async takeRequest(shopId, nowMs) {
    const win = Math.floor(nowMs / 60_000);
    const r = await this.db
      .prepare(
        `INSERT INTO delivery_rate (shop_id, window_start, n) VALUES (?, ?, 1)
         ON CONFLICT(shop_id) DO UPDATE SET
           n = CASE WHEN delivery_rate.window_start = excluded.window_start THEN delivery_rate.n + 1 ELSE 1 END,
           window_start = excluded.window_start
         RETURNING n`,
      )
      .bind(shopId, win)
      .first();
    return Number(r?.n ?? 1);
  }

  /** مفاتيح شحنات المحل لأرقام طلبات الوسيط (لفاتورة الوسيط). خريطة ext_id ← ref. */
  async refsByExtIds(shopId, extIds, provider = 'waseet') {
    const ids = [...new Set(extIds.filter((x) => typeof x === 'string' && /^\d{1,15}$/.test(x)))].slice(0, 500);
    const out = new Map();
    for (let i = 0; i < ids.length; i += 50) {
      const part = ids.slice(i, i + 50);
      const { results } = await this.db
        .prepare(`SELECT ref, ext_id FROM delivery_shipments WHERE shop_id = ? AND provider = ? AND ext_id IN (${part.map(() => '?').join(',')})`)
        .bind(shopId, provider, ...part)
        .all();
      for (const r of results ?? []) out.set(r.ext_id, r.ref);
    }
    return out;
  }

  /** قالب رابط الوصل (بلا رمز) — للخادم فقط، لا يُرسل للبرنامج. */
  async receiptTemplate(shopId, ref) {
    const r = await this.db.prepare('SELECT receipt_url FROM delivery_shipments WHERE shop_id = ? AND ref = ?').bind(shopId, ref).first();
    return r?.receipt_url ?? null;
  }

  /**
   * يحجز الإرسال قبل الاتصال بالشركة: true إن حُجز الآن، false إن وُجد سابقاً (إرسال مكرر).
   * الحجز يمنع طلبين عند الشركة إن ضُغط الزر مرتين أو أعاد البرنامج المحاولة.
   */
  async reserve(shopId, ref, provider, price, now = Date.now()) {
    const r = await this.db
      .prepare(
        `INSERT INTO delivery_shipments (shop_id, ref, provider, state, price, created_at, updated_at)
         VALUES (?, ?, ?, 'sending', ?, ?, ?) ON CONFLICT(shop_id, ref) DO NOTHING`,
      )
      .bind(shopId, ref, provider, price, now, now)
      .run();
    return (r?.meta?.changes ?? 0) > 0;
  }

  /** رفضت الشركة الطلب: لم يُنشأ شيء ⇒ يُحذف الحجز فتجوز الإعادة بالمفتاح نفسه. */
  async release(shopId, ref) {
    await this.db.prepare("DELETE FROM delivery_shipments WHERE shop_id = ? AND ref = ? AND state = 'sending'").bind(shopId, ref).run();
  }

  /** انقطع الاتصال أثناء الإنشاء: قد يكون أُنشئ عند الشركة — لا إعادة تلقائية. */
  async markUncertain(shopId, ref, now = Date.now()) {
    await this.db
      .prepare("UPDATE delivery_shipments SET state = 'uncertain', updated_at = ? WHERE shop_id = ? AND ref = ? AND state = 'sending'")
      .bind(now, shopId, ref)
      .run();
  }

  /** المستخدم تحقق أن الإرسال «غير المؤكد» لم يصل للشركة. */
  async dropUncertain(shopId, ref) {
    await this.db.prepare("DELETE FROM delivery_shipments WHERE shop_id = ? AND ref = ? AND state = 'uncertain'").bind(shopId, ref).run();
  }

  async created(shopId, ref, { extId, qrId, receipt, fee, price }, now = Date.now()) {
    await this.db
      .prepare(
        `UPDATE delivery_shipments SET ext_id = ?, qr_id = ?, receipt_url = ?, fee = ?, price = ?, state = 'pending',
           ext_status_id = '1', synced_at = ?, updated_at = ? WHERE shop_id = ? AND ref = ?`,
      )
      .bind(extId, qrId, receipt ?? null, fee ?? null, price, now, now, shopId, ref)
      .run();
  }

  async edited(shopId, ref, price, now = Date.now()) {
    await this.db.prepare('UPDATE delivery_shipments SET price = ?, updated_at = ? WHERE shop_id = ? AND ref = ?').bind(price, now, shopId, ref).run();
  }

  /** حالة جديدة من الشركة. يعيد الحالة السابقة (للتنبيه). */
  async applyStatus(shopId, ref, s, now = Date.now()) {
    const prev = await this.db
      .prepare('SELECT state, ext_status_id, ext_status, issue_note, fee, ext_invoice_id, paid_by_driver FROM delivery_shipments WHERE shop_id = ? AND ref = ?')
      .bind(shopId, ref)
      .first();
    if (!prev) return null;
    const same =
      prev.state === s.state &&
      prev.ext_status_id === s.statusId &&
      prev.ext_status === s.status &&
      prev.issue_note === s.issueNote &&
      (s.fee == null || prev.fee === s.fee) &&
      prev.ext_invoice_id === s.invoiceId &&
      !!prev.paid_by_driver === !!s.paidByDriver;
    await this.db
      .prepare(
        same
          ? 'UPDATE delivery_shipments SET synced_at = ? WHERE shop_id = ? AND ref = ?'
          : `UPDATE delivery_shipments SET synced_at = ?, state = ?, ext_status_id = ?, ext_status = ?, issue_note = ?,
               fee = COALESCE(?, fee), ext_invoice_id = ?, paid_by_driver = ?, updated_at = ? WHERE shop_id = ? AND ref = ?`,
      )
      .bind(...(same ? [now, shopId, ref] : [now, s.state, s.statusId, s.status, s.issueNote, s.fee, s.invoiceId, s.paidByDriver ? 1 : 0, now, shopId, ref]))
      .run();
    return prev.state;
  }

  async touch(shopId, refs, now = Date.now()) {
    for (let i = 0; i < refs.length; i += 50) {
      const part = refs.slice(i, i + 50);
      await this.db
        .prepare(`UPDATE delivery_shipments SET synced_at = ? WHERE shop_id = ? AND ref IN (${part.map(() => '?').join(',')})`)
        .bind(now, shopId, ...part)
        .run();
    }
  }

  async markNotified(shopId, ref, state) {
    await this.db.prepare('UPDATE delivery_shipments SET notified_state = ? WHERE shop_id = ? AND ref = ?').bind(state, shopId, ref).run();
  }

  async notifiedState(shopId, ref) {
    const r = await this.db.prepare('SELECT notified_state FROM delivery_shipments WHERE shop_id = ? AND ref = ?').bind(shopId, ref).first();
    return r?.notified_state ?? null;
  }

  /** شحنات المحل التي تغيّرت بعد [since] (للبرنامج). */
  async list(shopId, { since = 0, limit = 500 } = {}) {
    const { results } = await this.db
      .prepare('SELECT * FROM delivery_shipments WHERE shop_id = ? AND updated_at > ? ORDER BY updated_at ASC LIMIT ?')
      .bind(shopId, since, Math.min(limit, 500))
      .all();
    return results.map(shipmentOf);
  }

  /** شحنات جارية لمحل (لها معرّف عند الشركة). */
  async active(shopId, provider, { refs = null, limit = 200 } = {}) {
    const byRef = Array.isArray(refs) && refs.length;
    const { results } = await this.db
      .prepare(
        `SELECT ref, ext_id FROM delivery_shipments WHERE shop_id = ? AND provider = ? AND ext_id IS NOT NULL
           AND ${byRef ? `ref IN (${refs.map(() => '?').join(',')})` : `state IN ${ACTIVE}`}
         ORDER BY COALESCE(synced_at, 0) ASC LIMIT ?`,
      )
      .bind(shopId, provider, ...(byRef ? refs : []), limit)
      .all();
    return results.map((r) => ({ ref: r.ref, extId: r.ext_id }));
  }

  /** المحلات التي لها شحنات جارية لم تُحدَّث منذ [staleMs] (للتحديث الدوري). */
  async shopsToPoll(provider, staleBefore, limit = 25) {
    const { results } = await this.db
      .prepare(
        `SELECT s.shop_id, MIN(COALESCE(s.synced_at, 0)) oldest FROM delivery_shipments s
           JOIN delivery_accounts a ON a.shop_id = s.shop_id AND a.provider = s.provider AND a.status = 'ok'
         WHERE s.provider = ? AND s.state IN ${ACTIVE} AND s.ext_id IS NOT NULL AND COALESCE(s.synced_at, 0) < ?
         GROUP BY s.shop_id ORDER BY oldest ASC LIMIT ?`,
      )
      .bind(provider, staleBefore, limit)
      .all();
    return results.map((r) => r.shop_id);
  }

  // ───────────── القوائم العامة (مخزّنة)

  async lookup(key, maxAgeMs, now = Date.now()) {
    const r = await this.db.prepare('SELECT body, fetched_at FROM delivery_lookups WHERE key = ?').bind(key).first();
    if (!r || now - r.fetched_at > maxAgeMs) return null;
    try {
      return JSON.parse(r.body);
    } catch {
      return null;
    }
  }

  async putLookup(key, body, now = Date.now()) {
    await this.db
      .prepare('INSERT INTO delivery_lookups (key, body, fetched_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET body = excluded.body, fetched_at = excluded.fetched_at')
      .bind(key, JSON.stringify(body), now)
      .run();
  }
}
