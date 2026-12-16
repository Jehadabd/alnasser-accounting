// 🚚 عميل واجهة «الوسيط» للتجار (Merchant API V2.3 — https://al-waseet.com/apis-main/index).
//
//   • كل طلب: multipart، والرمز ?token= في الرابط. النجاح {status:true, errNum:"S000", data}،
//     الرفض {status:false, errNum:"999", msg}.
//   • مدة الرمز ورمز خطأ «الرمز منتهٍ» غير موثّقين ⇒ إن رُفض طلب برمز محفوظ: دخول جديد وإعادة مرة
//     واحدة فقط. كل طلبات هذا الملف آمنة الإعادة بعد رفض (الرفض يعني لم يُنفَّذ شيء).
//   • انقطاع الشبكة أو مهلة أو خطأ خادم (5xx) ⇒ kind 'network': نتيجة الإنشاء «غير مؤكدة» (قد يكون أُنشئ).
//   • الرمز سرّ: لا يخرج من الخادم (رابط الوصل يحمله ⇒ يُحفظ بلا رمز ويُجلب عبر الخادم).
//   • حد الشركة: 30 طلباً كل 30 ثانية للمستخدم.

import { asciiDigits, clip } from '../util.js';

export const WASEET_BASE = 'https://api.alwaseet-iq.net/v1/merchant/';
const RECEIPT_HOSTS = /^(?:[a-z0-9-]+\.)*alwaseet-iq\.net$/i;
const TIMEOUT_MS = 15000;
export const BULK_MAX = 25;

/** فشل من الشركة. kind: auth | rejected | network | rate | bad_response */
export class ProviderError extends Error {
  constructor(message, kind) {
    super(message);
    this.kind = kind;
  }
}

// ───────────────────────── التحقق من المدخلات

/** رقم موبايل عراقي بأي كتابة ← ‎+9647XXXXXXXXX (صيغة الوسيط)، أو null. */
export function waseetMobile(s) {
  let d = asciiDigits(s).replace(/[\s\-.()]/g, '');
  if (d.startsWith('+')) d = d.slice(1);
  if (d.startsWith('00')) d = d.slice(2);
  if (d.startsWith('964')) d = d.slice(3);
  if (d.startsWith('0')) d = d.slice(1);
  return /^7\d{9}$/.test(d) ? `+964${d}` : null;
}

const text = (v, max) => clip(String(v ?? '').replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\s+/g, ' ').trim(), max);
const int = (v, min, max) => {
  const n = Number(asciiDigits(v));
  return Number.isSafeInteger(n) && n >= min && n <= max ? n : null;
};

export const ORDER_LIMITS = { name: 100, location: 300, goods: 100, notes: 300, items: 999, price: 100_000_000 };

/**
 * حقول طلب من البرنامج ← حقول الوسيط بعد التحقق. يرمي Error برسالة عربية تخص الحقل.
 * in: {name, mobile, mobile2?, cityId, regionId, location, goods, items, price, packageSize, notes?, replacement?}
 */
export function orderForm(o) {
  if (!o || typeof o !== 'object') throw new Error('بيانات الطلب ناقصة');
  const f = {
    client_name: text(o.name, ORDER_LIMITS.name),
    client_mobile: waseetMobile(o.mobile),
    city_id: int(o.cityId, 1, 1e9),
    region_id: int(o.regionId, 1, 1e9),
    location: text(o.location, ORDER_LIMITS.location),
    type_name: text(o.goods, ORDER_LIMITS.goods),
    items_number: int(o.items, 1, ORDER_LIMITS.items),
    price: int(o.price, 0, ORDER_LIMITS.price),
    package_size: int(o.packageSize, 1, 1e9),
    replacement: o.replacement ? 1 : 0,
  };
  if (!f.client_name) throw new Error('اسم الزبون مطلوب');
  if (!f.client_mobile) throw new Error('رقم موبايل الزبون غير صحيح (مثال 07701234567)');
  if (!f.city_id) throw new Error('اختر المحافظة');
  if (!f.region_id) throw new Error('اختر المنطقة');
  if (!f.location) throw new Error('اكتب وصف العنوان');
  if (!f.type_name) throw new Error('اكتب نوع البضاعة');
  if (!f.items_number) throw new Error('عدد القطع غير صحيح');
  if (f.price == null) throw new Error('المبلغ غير صحيح');
  if (!f.package_size) throw new Error('اختر حجم الطرد');
  if (o.mobile2 != null && String(o.mobile2).trim()) {
    const m2 = waseetMobile(o.mobile2);
    if (!m2) throw new Error('الرقم الثاني غير صحيح');
    f.client_mobile2 = m2;
  }
  const notes = text(o.notes, ORDER_LIMITS.notes);
  if (notes) f.merchant_notes = notes;
  return f;
}

// ───────────────────────── قراءة الردود

const str = (v) => (v == null ? null : String(v));
const num = (v) => {
  const n = Number(v);
  return Number.isFinite(n) ? Math.round(n) : null;
};

/** رابط الوصل بلا رمز الدخول (يُحفظ هكذا ويُكمل بالرمز عند الجلب). null إن لم يكن من نطاق الوسيط. */
export function receiptTemplate(link) {
  try {
    const u = new URL(String(link));
    if (u.protocol !== 'https:' || !RECEIPT_HOSTS.test(u.hostname)) return null;
    u.searchParams.delete('token');
    return u.toString();
  } catch {
    return null;
  }
}

/** طلب من «بالمعرّفات» أو قائمة فاتورة ← شكل موحّد. */
export function readOrder(o) {
  return {
    extId: str(o?.id),
    statusId: str(o?.status_id),
    status: o?.status == null ? null : clip(String(o.status), 120),
    issueNote: o?.issue_notes == null ? null : clip(String(o.issue_notes), 300),
    price: num(o?.price),
    fee: num(o?.delivery_price),
    invoiceId: str(o?.merchant_invoice_id),
    paidByDriver: Number(o?.deliver_confirmed_fin) === 1,
    updatedAt: o?.updated_at == null ? null : String(o.updated_at),
  };
}

export function readInvoice(i) {
  return {
    id: str(i?.id),
    amount: num(i?.merchant_price),
    delivered: num(i?.delivered_orders_count) ?? 0,
    replacements: num(i?.replacement_delivered_orders_count) ?? 0,
    status: i?.status == null ? '' : clip(String(i.status), 120),
    updatedAt: i?.updated_at == null ? null : String(i.updated_at),
  };
}

// ───────────────────────── النقل

async function call(fetchFn, path, { token, query = {}, form, method = form ? 'POST' : 'GET' } = {}) {
  const u = new URL(path, WASEET_BASE);
  if (token) u.searchParams.set('token', token);
  for (const [k, v] of Object.entries(query)) u.searchParams.set(k, String(v));
  let body;
  if (form) {
    body = new FormData();
    for (const [k, v] of Object.entries(form)) if (v != null) body.append(k, String(v));
  }
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), TIMEOUT_MS);
  let r;
  try {
    r = await fetchFn(u.toString(), { method, body, signal: ctl.signal, headers: { accept: 'application/json' } });
  } catch {
    throw new ProviderError('تعذّر الاتصال بالوسيط', 'network');
  } finally {
    clearTimeout(timer);
  }
  if (r.status === 429) throw new ProviderError('طلبات كثيرة للوسيط، حاول بعد دقيقة', 'rate');
  if (r.status === 401 || r.status === 403) throw new ProviderError('رفض الوسيط الدخول', 'auth');
  if (r.status >= 500) throw new ProviderError('خادم الوسيط لا يستجيب الآن', 'network');
  let j;
  try {
    j = await r.json();
  } catch {
    throw new ProviderError('رد غير مفهوم من الوسيط', r.ok ? 'bad_response' : 'network');
  }
  if (j?.status === true) return j.data;
  const msg = clip(String(j?.msg ?? 'رفض الوسيط الطلب'), 200);
  throw new ProviderError(msg, 'rejected');
}

/** دخول: اسم المستخدم وكلمة المرور ← رمز. فشل الدخول ⇒ kind 'auth' برسالة الوسيط. */
export async function waseetLogin(fetchFn, username, password) {
  let data;
  try {
    data = await call(fetchFn, 'login', { form: { username, password } });
  } catch (e) {
    if (e instanceof ProviderError && e.kind === 'rejected') throw new ProviderError(e.message, 'auth');
    throw e;
  }
  const token = data?.token;
  if (typeof token !== 'string' || token.length < 8 || token.length > 512) throw new ProviderError('رد دخول غير مفهوم من الوسيط', 'bad_response');
  return token;
}

/**
 * عميل بحساب محل: يحمل الرمز المحفوظ، ويدخل من جديد مرة واحدة إن رُفض به.
 * onToken(token) يُستدعى عند رمز جديد ليُحفظ (مشفّراً).
 */
export class WaseetClient {
  constructor({ fetchFn = fetch, username, password, token = null, onToken = async () => {} }) {
    this.fetchFn = fetchFn;
    this.username = username;
    this.password = password;
    this.token = token;
    this.onToken = onToken;
  }

  async _fresh() {
    this.token = await waseetLogin(this.fetchFn, this.username, this.password);
    await this.onToken(this.token);
    return this.token;
  }

  async _do(path, opts = {}) {
    const cached = !!this.token;
    const token = this.token ?? (await this._fresh());
    try {
      return await call(this.fetchFn, path, { ...opts, token });
    } catch (e) {
      const retry = cached && e instanceof ProviderError && (e.kind === 'rejected' || e.kind === 'auth');
      if (!retry) throw e;
      return call(this.fetchFn, path, { ...opts, token: await this._fresh() });
    }
  }

  async cities() {
    const d = await this._do('citys');
    return (Array.isArray(d) ? d : []).map((c) => ({ id: str(c?.id), name: text(c?.city_name, 80) })).filter((c) => c.id && c.name);
  }

  async regions(cityId) {
    const d = await this._do('regions', { query: { city_id: cityId } });
    return (Array.isArray(d) ? d : []).map((r) => ({ id: str(r?.id), name: text(r?.region_name, 120) })).filter((r) => r.id && r.name);
  }

  async packageSizes() {
    const d = await this._do('package-sizes');
    return (Array.isArray(d) ? d : []).map((s) => ({ id: str(s?.id), name: text(s?.size, 60) })).filter((s) => s.id && s.name);
  }

  async statuses() {
    const d = await this._do('statuses');
    return (Array.isArray(d) ? d : []).map((s) => ({ id: str(s?.id), name: text(s?.status, 120) })).filter((s) => s.id && s.name);
  }

  /** إنشاء طلب ← {extId, qrId, receipt (بلا رمز), fee, price}. */
  async createOrder(form) {
    const d = await this._do('create-order', { form });
    const o = Array.isArray(d) ? d[0] : d;
    const qrId = str(o?.qr_id);
    if (!qrId) throw new ProviderError('رد إنشاء الطلب بلا رقم وصل', 'bad_response');
    return {
      extId: str(o?.id) ?? qrId,
      qrId,
      receipt: receiptTemplate(o?.qr_link),
      fee: num(o?.company_price),
      price: num(o?.price) ?? form.price,
    };
  }

  /** تعديل طلب ما زال عند التاجر (لم يستلمه المندوب). */
  async editOrder(qrId, form) {
    await this._do('edit-order', { form: { ...form, qr_id: qrId } });
  }

  /** حالات طلبات بمعرّفاتها (25 في الطلب الواحد). */
  async ordersByIds(ids) {
    const out = [];
    for (let i = 0; i < ids.length; i += BULK_MAX) {
      const d = await this._do('get-orders-by-ids-bulk', { form: { ids: ids.slice(i, i + BULK_MAX).join(',') } });
      for (const o of Array.isArray(d) ? d : []) out.push(readOrder(o));
    }
    return out;
  }

  async invoices() {
    const d = await this._do('get_merchant_invoices');
    return (Array.isArray(d) ? d : []).map(readInvoice).filter((i) => i.id);
  }

  async invoiceOrders(invoiceId) {
    const d = await this._do('get_merchant_invoice_orders', { query: { invoice_id: invoiceId } });
    return {
      invoice: Array.isArray(d?.invoice) && d.invoice[0] ? readInvoice(d.invoice[0]) : null,
      orders: (Array.isArray(d?.orders) ? d.orders : []).map(readOrder),
    };
  }

  /** «استلمت المبلغ»: تأكيد استلام التاجر فاتورة الوسيط. */
  async receiveInvoice(invoiceId) {
    await this._do('receive_merchant_invoice', { query: { invoice_id: invoiceId } });
  }

  /** وصل الطلب (PDF) من القالب المحفوظ مع الرمز الحالي. */
  async receipt(template) {
    const base = receiptTemplate(template);
    if (!base) throw new ProviderError('لا وصل لهذا الطلب', 'bad_response');
    const get = async (token) => {
      const u = new URL(base);
      u.searchParams.set('token', token);
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), TIMEOUT_MS);
      try {
        return await this.fetchFn(u.toString(), { signal: ctl.signal, redirect: 'manual' });
      } catch {
        throw new ProviderError('تعذّر جلب الوصل من الوسيط', 'network');
      } finally {
        clearTimeout(timer);
      }
    };
    const isPdf = (r) => r.ok && /pdf/i.test(r.headers.get('content-type') || '');
    let r = await get(this.token ?? (await this._fresh()));
    if (!isPdf(r)) r = await get(await this._fresh());
    if (!isPdf(r)) throw new ProviderError('لم يُرجع الوسيط ملف الوصل', 'bad_response');
    return r;
  }
}
