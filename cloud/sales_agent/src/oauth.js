// 🌐 صفحات المتصفح للطريقة الثالثة (ربط ماسنجر وإنستغرام بتسجيل الدخول بفيسبوك).
//
//   GET  /oauth/meta/begin?s=<جلسة>     يفتحه البرنامج في المتصفح: يضع كوكي ويحوّل لفيسبوك
//   GET  /oauth/meta/callback            يعود إليه فيسبوك بالكود: نبدّله ونعرض الصفحات للاختيار
//   POST /oauth/meta/link                اختيار الصفحة (ماسنجر و/أو إنستغرام) ← اشتراك وحفظ
//   POST /oauth/meta/data-deletion       طلب حذف البيانات من ميتا (signed_request)
//   POST /oauth/meta/deauthorize         إلغاء التفويض من ميتا (signed_request)
//   GET  /oauth/meta/deletion-status     حالة طلب الحذف برمز التأكيد
//
// الحماية: الجلسة تُستعمل مرة واحدة وتنتهي خلال 15 دقيقة، ومربوطة بكوكي المتصفح الذي بدأها،
// ونموذج الاختيار يحمل رمز CSRF، وصفحة الاختيار تعرض اسم المحل الذي ستُربط به الصفحة.

import { channelRoom } from './billing.js';
import { authorize, dialogUrl, linkPage, parseSignedRequest } from './channels/fblogin.js';
import { randomId } from './store.js';
import { hex, json, timingSafeEqual } from './util.js';
import { metaAppOf } from './server_config.js';

const COOKIE = '__Host-alnasser_fbl';

// تطبيق ميتا العام: من أسرار Cloudflare أو مما حفظه المالك من شاشة «الخادم» (server_config.js)
export { metaAppOf as appOf } from './server_config.js';
export const originOf = (env, url) => String(env.PUBLIC_ORIGIN || url.origin).replace(/\/+$/, '');
export const redirectUriOf = (env, url) => `${originOf(env, url)}/oauth/meta/callback`;
const graphOf = (env) => env.GRAPH_VERSION || 'v21.0';

async function sha256(s) {
  return hex(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(String(s))));
}

function readCookie(request) {
  const m = (request.headers.get('cookie') || '').match(new RegExp(`(?:^|;\\s*)${COOKIE}=([A-Za-z0-9_-]{16,64})`));
  return m ? m[1] : '';
}

async function cookieOk(request, session) {
  const c = readCookie(request);
  return !!(c && session.cookieHash && timingSafeEqual(await sha256(c), session.cookieHash));
}

/** @param {{store: import('./store.js').Store, env: any, fetchFn?: typeof fetch}} deps */
export async function handleOauth(request, url, deps) {
  const route = `${request.method} ${url.pathname}`;
  switch (route) {
    case 'GET /oauth/meta/begin':
      return begin(url, deps);
    case 'GET /oauth/meta/callback':
      return callback(request, url, deps);
    case 'POST /oauth/meta/link':
      return link(request, url, deps);
    case 'POST /oauth/meta/data-deletion':
      return deletion(request, url, deps, true);
    case 'POST /oauth/meta/deauthorize':
      return deletion(request, url, deps, false);
    case 'GET /oauth/meta/deletion-status': {
      const d = await deps.store.getDeletion(url.searchParams.get('code'));
      return page(d ? 'تم حذف البيانات' : 'رمز غير معروف',
        d ? `<p>رمز التأكيد: <code dir="ltr">${esc(d.code)}</code></p><p>حُذفت ${Number(d.removed)} قناة مربوطة وتوكناتها في ${esc(d.created_at)}.</p>` : '<p>لا يوجد طلب حذف بهذا الرمز.</p>',
        d ? 200 : 404);
    }
    default:
      return page('غير موجود', '<p>هذا الرابط غير معروف.</p>', 404);
  }
}

// ───────────────────────── 1) البداية ─────────────────────────

async function begin(url, { store, env, waitUntil }) {
  const app = await metaAppOf(env);
  if (!app) return page('الربط غير مفعّل', '<p>لم يضبط صاحب الخادم تطبيق ميتا بعد.</p>', 503);
  const id = url.searchParams.get('s') ?? '';
  const nonce = randomId(24);
  const s = await store.getFbLogin(id);
  if (!s || !(await store.moveFbLogin(id, 'new', { stage: 'begun', cookieHash: await sha256(nonce) }))) {
    return page('انتهى الرابط', '<p>هذا الرابط استُعمل من قبل أو انتهت مدته. ارجع إلى برنامج الناصر واضغط زر الربط من جديد.</p>', 400);
  }
  waitUntil?.(store.bumpUsage('oauth'));
  const to = dialogUrl({ appId: app.appId, redirectUri: redirectUriOf(env, url), state: id, configId: app.configId, graph: graphOf(env) });
  return new Response(null, {
    status: 302,
    headers: {
      location: to,
      'set-cookie': `${COOKIE}=${nonce}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=900`,
      'cache-control': 'no-store',
      'referrer-policy': 'no-referrer',
    },
  });
}

// ───────────────────────── 2) العودة من فيسبوك ─────────────────────────

async function callback(request, url, deps) {
  const { store, env } = deps;
  const q = url.searchParams;
  const id = q.get('state') ?? '';
  const s = await store.getFbLogin(id);
  if (!s || s.stage !== 'begun' || !(await cookieOk(request, s))) {
    return page('تعذّر إكمال الربط', '<p>انتهت الجلسة أو فُتحت في متصفح آخر. ارجع إلى البرنامج واضغط زر الربط من جديد، وأكمل في المتصفح نفسه.</p>', 400);
  }
  if (q.get('error') || !q.get('code')) {
    await store.moveFbLogin(id, 'begun', { stage: 'failed' });
    return page('أُلغي الربط', '<p>لم تكتمل الموافقة في فيسبوك. يمكنك المحاولة مجدداً من البرنامج متى شئت.</p>', 200);
  }
  const app = await metaAppOf(env);
  const r = await authorize({ app, code: q.get('code'), redirectUri: redirectUriOf(env, url) }, { graph: graphOf(env), fetchFn: deps.fetchFn });
  if (!r.ok) {
    await store.moveFbLogin(id, 'begun', { stage: 'failed' });
    return page('تعذّر إكمال الربط', `<p>${esc(r.why)}</p>`, 502);
  }
  const csrf = randomId(24);
  if (!(await store.moveFbLogin(id, 'begun', { stage: 'authorized', csrfHash: await sha256(csrf), data: { userId: r.userId, scopes: r.scopes, pages: r.pages } }))) {
    return page('تعذّر إكمال الربط', '<p>انتهت الجلسة. ابدأ من البرنامج من جديد.</p>', 400);
  }
  const shop = await store.getShop(s.shopId);
  return pickPage({ id, csrf, shopName: shop?.settings?.shopName || s.shopId, pages: r.pages });
}

function pickPage({ id, csrf, shopName, pages }) {
  if (!pages.length) {
    return page('لم نجد صفحتك', `<p>لم نجد صفحة فيسبوك تديرها، أو لم تضع علامة عليها في نافذة فيسبوك.</p>
      <ol><li>الموظف يعمل على <strong>صفحة</strong> فيسبوك للمحل، لا على حسابك الشخصي. أنشئ صفحة إن لم تكن لديك، أو اطلب من مالكها إضافتك مسؤولاً.</li>
      <li>ارجع إلى البرنامج واضغط زر الربط من جديد، وفي نافذة فيسبوك اضغط «تعديل الإعدادات» وضع علامة على صفحة المحل.</li></ol>`);
  }
  const forms = pages.map((p) => `
    <form method="post" action="/oauth/meta/link" class="card">
      <input type="hidden" name="s" value="${esc(id)}"><input type="hidden" name="csrf" value="${esc(csrf)}">
      <input type="hidden" name="page" value="${esc(p.id)}">
      <h2>${esc(p.name)}</h2>
      <label><input type="checkbox" name="facebook" value="1" checked> ماسنجر (رسائل الصفحة)</label>
      ${p.ig
        ? `<label><input type="checkbox" name="instagram" value="1" checked> إنستغرام <span dir="ltr">@${esc(p.ig.username || p.ig.id)}</span></label>`
        : `<div class="muted"><p>لا يوجد حساب إنستغرام احترافي مربوط بهذه الصفحة، لذلك سيُربط ماسنجر فقط. لإضافة إنستغرام:</p>
            <ol><li>حوّل حسابك في إنستغرام إلى حساب احترافي: الإعدادات ← نوع الحساب والأدوات ← التبديل إلى حساب احترافي ← أعمال.</li>
            <li>اربطه بالصفحة: إنستغرام ← الإعدادات ← مركز الحسابات ← أضف صفحة فيسبوك.</li>
            <li>ارجع إلى البرنامج واضغط زر الربط من جديد.</li></ol></div>`}
      ${p.canManage ? '' : '<p class="warn">صلاحيتك على هذه الصفحة محدودة وقد يفشل الربط.</p>'}
      <button type="submit">اربط هذه الصفحة</button>
    </form>`).join('');
  return page('اختر الصفحة', `<p>ستُربط الصفحة التي تختارها بمحل: <strong>${esc(shopName)}</strong>. إن لم يكن هذا محلك فأغلق الصفحة ولا تضغط شيئاً.</p>${forms}`);
}

// ───────────────────────── 3) الاختيار والحفظ ─────────────────────────

async function link(request, url, deps) {
  const { store, env } = deps;
  let f;
  try {
    f = await request.formData();
  } catch {
    return page('طلب غير صالح', '<p>أعد المحاولة من البرنامج.</p>', 400);
  }
  const id = String(f.get('s') ?? '');
  const s = await store.getFbLogin(id);
  const csrfOk = s?.csrfHash && timingSafeEqual(await sha256(String(f.get('csrf') ?? '')), s.csrfHash);
  if (!s || s.stage !== 'authorized' || !csrfOk || !(await cookieOk(request, s))) {
    return page('تعذّر إكمال الربط', '<p>انتهت الجلسة أو استُعملت. ارجع إلى البرنامج واضغط زر الربط من جديد.</p>', 400);
  }
  const p = (s.data?.pages ?? []).find((x) => x.id === String(f.get('page') ?? ''));
  if (!p) return page('صفحة غير معروفة', '<p>اختر صفحة من القائمة.</p>', 400);
  const wantFacebook = f.get('facebook') === '1';
  const wantInstagram = f.get('instagram') === '1';
  if (!wantFacebook && !wantInstagram) return page('لم تختر شيئاً', '<p>ارجع للخلف وضع علامة على ماسنجر أو إنستغرام.</p>', 400);

  // نقفل الجلسة قبل أي طلب لميتا كي لا يُنفَّذ الربط مرتين
  if (!(await store.moveFbLogin(id, 'authorized', { stage: 'linking' }))) {
    return page('تعذّر إكمال الربط', '<p>هذا الطلب نُفّذ من قبل.</p>', 409);
  }
  const app = await metaAppOf(env);
  const r = await linkPage({ page: p, scopes: s.data.scopes, wantFacebook, wantInstagram }, { graph: graphOf(env), fetchFn: deps.fetchFn });
  const steps = [...r.steps];
  let ok = r.ok;
  if (ok) {
    for (const ch of r.channels) {
      const room = await channelRoom(store, s.shopId, ch.platform, ch.externalId);
      if (room) {
        steps.push({ ok: false, title: `${ch.label}: ${room}` });
        ok = false;
        continue;
      }
      const saved = await store.putChannel(s.shopId, { ...ch, token: p.token, appId: app?.appId, linkedBy: s.data.userId || null });
      steps.push(saved.ok ? { ok: true, title: `تم ربط ${ch.label}` } : { ok: false, title: `${ch.label}: ${saved.why}`, fix: 'إن كانت لك فعلاً فافكك ربطها من البرنامج الآخر أولاً' });
      ok = ok && saved.ok;
    }
  }
  // انتهت الجلسة: نمسح توكنات كل الصفحات (حُفظ توكن الصفحة المختارة فقط في channels)
  await store.moveFbLogin(id, 'linking', { stage: ok ? 'done' : 'failed', data: null });

  const list = steps.map((x) => `<li class="${x.warn ? 'warn' : x.ok ? 'ok' : 'bad'}">${x.warn ? '!' : x.ok ? '✓' : '✗'} ${esc(x.title)}${x.fix ? `<br><span class="muted">الحل: ${esc(x.fix)}</span>` : ''}</li>`).join('');
  const tail = ok
    ? `<p>ارجع إلى برنامج الناصر واضغط «تحديث» لترى القناة. يمكنك إغلاق هذه الصفحة.</p>
       <p class="muted">لإنستغرام: تأكد من تفعيل «السماح بالوصول إلى الرسائل» في تطبيق إنستغرام ← الإعدادات ← الرسائل والردود على القصص ← أدوات الرسائل ← الأدوات المتصلة.</p>`
    : '<p>ارجع إلى البرنامج واضغط زر الربط من جديد بعد إصلاح ما سبق.</p>';
  return page(ok ? 'تم الربط' : 'لم يكتمل الربط', `<ul>${list}</ul>${tail}`, ok ? 200 : 400);
}

// ───────────────────────── حذف البيانات / إلغاء التفويض ─────────────────────────

async function deletion(request, url, { store, env }, wantStatus) {
  const app = await metaAppOf(env);
  let signed = '';
  try {
    signed = String((await request.formData()).get('signed_request') ?? '');
  } catch {}
  const data = app ? await parseSignedRequest(signed, app.appSecret) : null;
  if (!data?.user_id) return json({ error: 'bad_signed_request' }, 400);
  const code = randomId(12);
  await store.deleteLinkedBy(app.appId, String(data.user_id), code);
  if (!wantStatus) return json({ ok: true });
  return json({ url: `${originOf(env, url)}/oauth/meta/deletion-status?code=${code}`, confirmation_code: code });
}

// ───────────────────────── HTML ─────────────────────────

export function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function page(title, body, status = 200) {
  const html = `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(title)} · الموظف الذكي</title>
<style>
body{font-family:system-ui,Tahoma,sans-serif;max-width:560px;margin:24px auto;padding:0 16px;line-height:1.7;color:#1d1d1f;background:#fafafa}
h1{font-size:22px}h2{font-size:17px;margin:0 0 8px}.card{background:#fff;border:1px solid #ddd;border-radius:12px;padding:14px;margin:12px 0}
label{display:block;margin:6px 0}button{margin-top:10px;padding:10px 18px;border:0;border-radius:10px;background:#1877f2;color:#fff;font-size:15px;cursor:pointer}
.muted{color:#666;font-size:14px}.warn{color:#a15c00}.ok{color:#1b7a2f}.bad{color:#b3261e}ul{padding-inline-start:18px}code{background:#eee;padding:2px 6px;border-radius:6px}
</style></head><body><h1>${esc(title)}</h1>${body}</body></html>`;
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'referrer-policy': 'no-referrer',
      'x-frame-options': 'DENY',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
    },
  });
}
