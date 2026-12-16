// 🌐 واجهة التوصيل للبرنامج: /api/v1/delivery/* (ترخيص البرنامج الموقَّع لأي نسخة مرخّصة).
//
//   GET    /account                      حالة ربط حساب الوسيط (بلا كلمة المرور أبداً)
//   PUT    /account   {username,password} يختبر الدخول عند الوسيط ثم يحفظ مشفّراً
//   DELETE /account                      فك الربط
//   GET    /lookups/cities | sizes | statuses | regions?city=ID
//   POST   /orders    {ref, order}       إرسال طلب (الإعادة بالمفتاح نفسه لا تكرره)
//   PUT    /orders/<ref> {order}         تعديل قبل أن يستلمه المندوب
//   DELETE /orders/<ref>                 تجاهل إرسال «غير مؤكد» بعد التحقق
//   GET    /orders/<ref>/receipt         وصل الوسيط PDF (يُجلب عبر الخادم: رابطه يحمل رمز الدخول)
//   GET    /orders?since=ms              الشحنات التي تغيّرت (للمزامنة)
//   POST   /orders/refresh {refs?}       تحديث الحالات من الوسيط الآن
//   GET    /invoices                     فواتير الوسيط للتاجر
//   GET    /invoices/<id>                طلبات فاتورة
//   POST   /invoices/<id>/receive        «استلمت المبلغ»

import { authenticateLicensed } from '../auth.js';
import { HttpError, json } from '../util.js';
import { DeliveryStore } from './delivery_store.js';
import { DeliveryService, REF_RE } from './delivery_service.js';

const BODY_MAX = 8192;
/** طلبات المحل في الدقيقة (البرنامج العادي: بضعة طلبات؛ التحديث الدوري على الخادم لا يُحسب). */
export const SHOP_PER_MINUTE = 60;
const RECEIPT_MAX = 5 * 1024 * 1024;

export const deliveryService = ({ store, env, fetchFn, now }) =>
  new DeliveryService({ dstore: new DeliveryStore(env.DB, env.ENC_KEY), store, env, fetchFn, now });

async function body(request) {
  const raw = await request.text();
  if (raw.length > BODY_MAX) throw new HttpError(413, 'الطلب كبير', 'too_large');
  try {
    const b = raw ? JSON.parse(raw) : {};
    if (!b || typeof b !== 'object' || Array.isArray(b)) throw new Error();
    return b;
  } catch {
    throw new HttpError(400, 'صيغة الطلب غير صحيحة', 'bad_json');
  }
}

export async function handleDelivery(request, url, deps) {
  const shopId = await authenticateLicensed(request, deps.env);
  const svc = deliveryService(deps);
  if ((await svc.dstore.takeRequest(shopId, svc.now())) > SHOP_PER_MINUTE) {
    return json({ error: 'busy', message: 'طلبات كثيرة من هذا المحل — انتظر دقيقة ثم أعد المحاولة' }, 429);
  }
  const path = url.pathname.replace(/^\/api\/v1\/delivery/, '') || '/';
  const m = request.method;

  if (path === '/account') {
    if (m === 'GET') return json(await svc.accountState(shopId));
    if (m === 'PUT') {
      const b = await body(request);
      return json(await svc.connect(shopId, b.username, b.password));
    }
    if (m === 'DELETE') {
      await svc.disconnect(shopId);
      return json({ ok: true });
    }
  }

  const look = path.match(/^\/lookups\/(cities|sizes|statuses|regions)$/);
  if (look && m === 'GET') return json({ items: await svc.lookups(shopId, look[1], url.searchParams.get('city')) });

  if (path === '/orders' && m === 'POST') {
    const b = await body(request);
    return json({ shipment: await svc.send(shopId, b.ref, b.order) });
  }
  if (path === '/orders' && m === 'GET') {
    const since = Number(url.searchParams.get('since') ?? 0);
    const list = await svc.dstore.list(shopId, { since: Number.isFinite(since) && since > 0 ? since : 0 });
    return json({ shipments: list, now: Date.now() });
  }
  if (path === '/orders/refresh' && m === 'POST') {
    const b = await body(request);
    const refs = Array.isArray(b.refs) ? b.refs.filter((r) => REF_RE.test(String(r))).slice(0, 200) : null;
    return json({ changed: await svc.refresh(shopId, refs?.length ? refs : null) });
  }

  const ord = path.match(/^\/orders\/([A-Za-z0-9_-]{8,64})(\/receipt)?$/);
  if (ord) {
    const ref = ord[1];
    if (ord[2] && m === 'GET') return receipt(await svc.receipt(shopId, ref));
    if (!ord[2] && m === 'PUT') {
      const b = await body(request);
      return json({ shipment: await svc.edit(shopId, ref, b.order) });
    }
    if (!ord[2] && m === 'DELETE') {
      await svc.dismiss(shopId, ref);
      return json({ ok: true });
    }
  }

  if (path === '/invoices' && m === 'GET') return json({ invoices: await svc.invoices(shopId) });
  const inv = path.match(/^\/invoices\/(\d{1,12})(\/receive)?$/);
  if (inv && !inv[2] && m === 'GET') return json(await svc.invoiceOrders(shopId, inv[1]));
  if (inv && inv[2] && m === 'POST') {
    await svc.receiveInvoice(shopId, inv[1]);
    return json({ ok: true });
  }

  return json({ error: 'not_found' }, 404);
}

/** وصل PDF: الحجم محدود ولا تُمرَّر رؤوس الوسيط (ولا أي كوكي). */
async function receipt(r) {
  const len = Number(r.headers.get('content-length') ?? 0);
  if (len > RECEIPT_MAX) throw new HttpError(502, 'ملف الوصل كبير', 'provider_bad');
  const bytes = await r.arrayBuffer();
  if (bytes.byteLength > RECEIPT_MAX) throw new HttpError(502, 'ملف الوصل كبير', 'provider_bad');
  return new Response(bytes, { headers: { 'content-type': 'application/pdf', 'cache-control': 'no-store' } });
}
