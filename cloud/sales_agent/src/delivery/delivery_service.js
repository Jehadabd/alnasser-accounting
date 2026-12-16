// 🚚 منطق التوصيل: يربط حساب المحل وعميل الشركة والجداول والتنبيهات. الواجهة (delivery_api.js)
// والتحديث الدوري (delivery_poll.js) يستدعيان هذا فقط.
//
// قواعد الأمان:
//   • كلمة مرور الشركة لا تُعاد أبداً، والرمز لا يخرج من الخادم.
//   • الإرسال بمفتاح ref يولّده البرنامج: الإعادة لا تُنشئ طلباً ثانياً عند الشركة. انقطاع أثناء
//     الإنشاء ⇒ «غير مؤكد»: لا إعادة تلقائية، ويُطلب من المستخدم التحقق في تطبيق الوسيط.
//   • ربط الحساب: 5 محاولات كل 15 دقيقة للمحل (لا تخمين كلمات مرور عبر خادمنا).
//   • لا يُحفظ اسم الزبون ولا هاتفه ولا عنوانه على الخادم.

import { HttpError } from '../util.js';
import { makeNotifier } from '../channels/telegram.js';
import { ALERT, mapStatus, stateLabel } from './status_map.js';
import { ProviderError, WaseetClient, orderForm, waseetLogin } from './waseet.js';

export const PROVIDER = 'waseet';
export const REF_RE = /^[A-Za-z0-9_-]{8,64}$/;
const LOOKUP_TTL = 7 * 24 * 3600e3;
const CONNECT_TRIES = 5;
const CONNECT_WINDOW = 15 * 60e3;
const REFRESH_MAX = 200;

/** خطأ الشركة ← خطأ HTTP للبرنامج برسالة عربية. */
export function httpOf(e) {
  if (e instanceof HttpError) return e;
  if (e instanceof ProviderError) {
    const map = { auth: [409, 'auth_failed'], rejected: [422, 'rejected'], rate: [429, 'busy'], network: [502, 'provider_down'], bad_response: [502, 'provider_bad'] };
    const [status, code] = map[e.kind] ?? [502, 'provider_error'];
    return new HttpError(status, e.message, code);
  }
  return e;
}

export class DeliveryService {
  /** @param {{dstore, store, env, fetchFn, now?}} deps */
  constructor({ dstore, store, env, fetchFn = fetch, now = () => Date.now() }) {
    this.dstore = dstore;
    this.store = store;
    this.env = env;
    this.fetchFn = fetchFn;
    this.now = now;
  }

  // ───────────── الحساب

  async accountState(shopId) {
    const a = await this.dstore.account(shopId, PROVIDER);
    if (!a) return { connected: false };
    return { connected: true, username: a.username, ok: a.status === 'ok', error: a.status === 'ok' ? null : a.lastError };
  }

  async connect(shopId, username, password) {
    const u = String(username ?? '').trim();
    const p = String(password ?? '');
    if (!u || u.length > 100) throw new HttpError(400, 'اكتب اسم المستخدم في الوسيط', 'bad_input');
    if (!p || p.length > 200) throw new HttpError(400, 'اكتب كلمة المرور', 'bad_input');
    await this._takeConnectTry(shopId);
    let token;
    try {
      token = await waseetLogin(this.fetchFn, u, p);
    } catch (e) {
      if (e instanceof ProviderError && e.kind === 'auth') throw new HttpError(400, `لم يقبل الوسيط الدخول: ${e.message}`, 'auth_failed');
      throw httpOf(e);
    }
    await this.dstore.saveAccount(shopId, PROVIDER, { username: u, password: p, token }, this.now());
    return this.accountState(shopId);
  }

  async disconnect(shopId) {
    await this.dstore.deleteAccount(shopId, PROVIDER);
  }

  async _takeConnectTry(shopId) {
    const key = `rl:connect:${shopId}`;
    const now = this.now();
    const cur = (await this.dstore.lookup(key, CONNECT_WINDOW, now)) ?? { n: 0, since: now };
    if (cur.n >= CONNECT_TRIES) throw new HttpError(429, 'محاولات ربط كثيرة، حاول بعد ربع ساعة', 'busy');
    // الوقت المحفوظ = أول محاولة في النافذة، فتنتهي النافذة بعد 15 دقيقة منها
    await this.dstore.putLookup(key, { n: cur.n + 1, since: cur.since }, cur.since);
  }

  /** عميل بحساب المحل، يحفظ أي رمز جديد ويعلّم الحساب إن رُفضت كلمة المرور. */
  async client(shopId) {
    const a = await this.dstore.account(shopId, PROVIDER);
    if (!a) throw new HttpError(409, 'اربط حساب الوسيط أولاً من «التوصيل» ← «حساب الوسيط»', 'not_connected');
    return new WaseetClient({
      fetchFn: this.fetchFn,
      username: a.username,
      password: a.password,
      token: a.token,
      onToken: (t) => this.dstore.saveToken(shopId, PROVIDER, t, this.now()),
    });
  }

  /** يشغّل عملية على عميل المحل، ويعلّم الحساب إن رُفض الدخول (تغيّرت كلمة المرور). */
  async _with(shopId, fn) {
    const c = await this.client(shopId);
    try {
      return await fn(c);
    } catch (e) {
      if (e instanceof ProviderError && e.kind === 'auth') {
        await this.dstore.markAccount(shopId, PROVIDER, 'auth_failed', e.message, this.now()).catch(() => {});
        throw new HttpError(409, 'رفض الوسيط الدخول — ربما تغيّرت كلمة المرور. أعد ربط الحساب', 'auth_failed');
      }
      throw httpOf(e);
    }
  }

  // ───────────── القوائم

  async lookups(shopId, kind, cityId) {
    const spec = {
      cities: ['waseet:citys', (c) => c.cities()],
      sizes: ['waseet:sizes', (c) => c.packageSizes()],
      statuses: ['waseet:statuses', (c) => c.statuses()],
      regions: [`waseet:regions:${cityId}`, (c) => c.regions(cityId)],
    }[kind];
    if (!spec) throw new HttpError(404, 'قائمة غير معروفة', 'not_found');
    if (kind === 'regions' && !/^\d{1,9}$/.test(String(cityId ?? ''))) throw new HttpError(400, 'اختر المحافظة أولاً', 'bad_input');
    const [key, get] = spec;
    const cached = await this.dstore.lookup(key, LOOKUP_TTL, this.now());
    if (cached) return cached;
    const list = await this._with(shopId, get);
    if (list.length) await this.dstore.putLookup(key, list, this.now());
    return list;
  }

  // ───────────── الطلبات

  async send(shopId, ref, order) {
    if (!REF_RE.test(String(ref ?? ''))) throw new HttpError(400, 'مفتاح الإرسال غير صالح', 'bad_input');
    let form;
    try {
      form = orderForm(order);
    } catch (e) {
      throw new HttpError(400, e.message, 'bad_input');
    }
    const existing = await this.dstore.shipment(shopId, ref);
    if (existing) return this._again(existing);
    if (!(await this.dstore.reserve(shopId, ref, PROVIDER, form.price, this.now()))) return this._again(await this.dstore.shipment(shopId, ref));
    try {
      const res = await this._with(shopId, (c) => c.createOrder(form));
      await this.dstore.created(shopId, ref, res, this.now());
    } catch (e) {
      // انقطاع أو رد غير مفهوم بعد الإرسال ⇒ لا نعرف إن أُنشئ: يبقى الحجز «غير مؤكد».
      // رفض صريح (أو لا حساب) ⇒ لم يُنشأ شيء: يُحذف الحجز.
      if (e?.code === 'provider_down' || e?.code === 'provider_bad') {
        await this.dstore.markUncertain(shopId, ref, this.now());
        throw new HttpError(502, 'لم يتأكد وصول الطلب للوسيط — تحقق في تطبيق الوسيط قبل الإعادة', 'uncertain');
      }
      await this.dstore.release(shopId, ref);
      throw e;
    }
    return this.dstore.shipment(shopId, ref);
  }

  _again(s) {
    if (s.state === 'sending') throw new HttpError(409, 'الطلب قيد الإرسال الآن', 'in_progress');
    if (s.state === 'uncertain')
      throw new HttpError(409, 'إرسال سابق لم يُعرف مصيره — تحقق في تطبيق الوسيط، ثم «تجاهل» وأعد الإرسال إن لم يصل', 'uncertain');
    return s;
  }

  /** تجاهل إرسال «غير مؤكد» بعد أن تحقق المستخدم أنه لم يصل للوسيط. */
  async dismiss(shopId, ref) {
    const s = await this.dstore.shipment(shopId, ref);
    if (!s) return;
    if (s.state !== 'uncertain') throw new HttpError(409, 'لا يُحذف إلا إرسال غير مؤكد', 'not_allowed');
    await this.dstore.dropUncertain(shopId, ref);
  }

  async edit(shopId, ref, order) {
    const s = await this.dstore.shipment(shopId, ref);
    if (!s?.qrId) throw new HttpError(404, 'الشحنة غير موجودة', 'not_found');
    if (s.state !== 'pending') throw new HttpError(409, 'لا يُعدَّل الطلب بعد أن يستلمه المندوب', 'not_allowed');
    let form;
    try {
      form = orderForm(order);
    } catch (e) {
      throw new HttpError(400, e.message, 'bad_input');
    }
    await this._with(shopId, (c) => c.editOrder(s.qrId, form));
    await this.dstore.edited(shopId, ref, form.price, this.now());
    return this.dstore.shipment(shopId, ref);
  }

  /**
   * يجلب حالات الشحنات الجارية (أو [refs]) من الشركة ويحفظها، وينبّه عن الواصلة والراجعة والمتعثرة.
   * يعيد عدد ما تغيّر.
   */
  async refresh(shopId, refs = null) {
    const list = await this.dstore.active(shopId, PROVIDER, { refs, limit: REFRESH_MAX });
    if (!list.length) return 0;
    const orders = await this._with(shopId, (c) => c.ordersByIds(list.map((x) => x.extId)));
    const byExt = new Map(orders.map((o) => [o.extId, o]));
    const notify = await this._notifier(shopId);
    let changed = 0;
    const missing = [];
    for (const { ref, extId } of list) {
      const o = byExt.get(extId);
      if (!o) {
        missing.push(ref); // لم يُرجعه الوسيط: يُعلَّم وقت السؤال كي لا يبقى أول الطابور دائماً
        continue;
      }
      const state = mapStatus(o.statusId, o.status);
      const prev = await this.dstore.applyStatus(shopId, ref, { ...o, state }, this.now());
      if (prev !== state) changed++;
      if (ALERT.has(state) && prev !== state && (await this.dstore.notifiedState(shopId, ref)) !== state) {
        const s = await this.dstore.shipment(shopId, ref);
        if (await notify(alertText(s))) await this.dstore.markNotified(shopId, ref, state);
      }
    }
    if (missing.length) await this.dstore.touch(shopId, missing, this.now());
    return changed;
  }

  async _notifier(shopId) {
    try {
      const shop = await this.store?.getShop(shopId);
      if (!shop) return async () => false;
      return makeNotifier(await this.store.shopSecrets(shop), this.fetchFn, this.env);
    } catch {
      return async () => false;
    }
  }

  // ───────────── حساب الوسيط

  invoices(shopId) {
    return this._with(shopId, (c) => c.invoices());
  }

  /** طلبات فاتورة الوسيط بمفاتيح البرنامج (ref)؛ طلب لم يُرسل من البرنامج يبقى بلا مفتاح. */
  async invoiceOrders(shopId, invoiceId) {
    if (!/^\d{1,12}$/.test(String(invoiceId))) throw new HttpError(400, 'رقم فاتورة غير صالح', 'bad_input');
    const r = await this._with(shopId, (c) => c.invoiceOrders(invoiceId));
    const refs = await this.dstore.refsByExtIds(shopId, r.orders.map((o) => o.extId));
    return {
      invoice: r.invoice,
      orders: r.orders.map((o) => ({ ref: refs.get(o.extId) ?? null, statusId: o.statusId, status: o.status, price: o.price, fee: o.fee })),
    };
  }

  async receiveInvoice(shopId, invoiceId) {
    if (!/^\d{1,12}$/.test(String(invoiceId))) throw new HttpError(400, 'رقم فاتورة غير صالح', 'bad_input');
    await this._with(shopId, (c) => c.receiveInvoice(invoiceId));
  }

  async receipt(shopId, ref) {
    const t = await this.dstore.receiptTemplate(shopId, ref);
    if (!t) throw new HttpError(404, 'لا وصل لهذه الشحنة', 'not_found');
    return this._with(shopId, (c) => c.receipt(t));
  }
}

const fmt = (n) => (n == null ? '' : Number(n).toLocaleString('en-US'));

/** نص تنبيه تيليغرام — بلا بيانات الزبون (لا تُحفظ على الخادم أصلاً). */
export function alertText(s) {
  const icon = { delivered: '✅', returned: '↩️', issue: '⚠️' }[s.state] ?? '🚚';
  const lines = [`${icon} الوسيط — الوصل ${s.qrId}: ${stateLabel(s.state)}`];
  if (s.status) lines.push(`الحالة عندهم: ${s.status}`);
  if (s.issueNote && s.issueNote !== 'لا يوجد') lines.push(`ملاحظة المندوب: ${s.issueNote}`);
  if (s.state === 'delivered') lines.push(`المبلغ: ${fmt(s.price)} — أجور التوصيل: ${fmt(s.fee)}`);
  return lines.join('\n');
}
