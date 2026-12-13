// 🔑 الطريقة الثالثة: «تسجيل الدخول بفيسبوك» لربط ماسنجر وإنستغرام عبر تطبيق ميتا واحد (تطبيق صاحب الخادم).
//
// المحل يضغط زراً ← يسجّل دخوله بفيسبوك ويوافق ← نبدّل الكود بتوكن مستخدم طويل (≈60 يوماً)
// ← نقرأ صفحاته وحسابات إنستغرام المربوطة بها (me/accounts) ← يختار صفحة
// ← نشترك بالصفحة (subscribed_apps) ونحفظ توكن الصفحة (لا ينتهي إن أُخذ من توكن مستخدم طويل).
//
// ملاحظة: قبل المراجعة (Standard Access) يعمل هذا فقط لمن له دور في التطبيق (مدير/مطور/مختبر).

import { makeGraph } from './connect.js';
import { b64urlToBytes, hex, timingSafeEqual } from '../util.js';

/** الصلاحيات التي يطلبها زر الربط (عند عدم وجود config_id لـ Facebook Login for Business). */
export const LOGIN_SCOPES = [
  'pages_show_list',
  'pages_manage_metadata',
  'pages_messaging',
  'instagram_basic',
  'instagram_manage_messages',
  'business_management',
  // الرد على التعليقات (اختياري: الربط ينجح بدونها، وتُطفأ ميزة التعليقات فقط)
  'pages_read_engagement',
  'pages_read_user_content',
  'pages_manage_engagement',
  'instagram_manage_comments',
];

export const NEED = {
  facebook: ['pages_messaging', 'pages_manage_metadata'],
  instagram: ['instagram_basic', 'instagram_manage_messages', 'pages_manage_metadata'],
};

export const PAGE_FIELDS = ['messages', 'message_echoes'];

/** أسماء الصلاحيات بكلام صاحب المحل (والاسم التقني بين قوسين ليسهل الدعم). */
const PLAIN = {
  pages_messaging: 'الرد على رسائل الصفحة',
  pages_manage_metadata: 'إدارة إعدادات الصفحة',
  pages_show_list: 'رؤية صفحاتك',
  instagram_basic: 'رؤية حساب إنستغرام',
  instagram_manage_messages: 'الرد على رسائل إنستغرام',
  instagram_manage_comments: 'الرد على تعليقات إنستغرام',
  pages_read_engagement: 'قراءة تعليقات الصفحة',
  pages_read_user_content: 'قراءة ما يكتبه الزبائن',
  pages_manage_engagement: 'الرد على تعليقات الصفحة',
  business_management: 'الوصول إلى حساب الأعمال',
};
export const plainScopes = (list) => list.map((s) => (PLAIN[s] ? `«${PLAIN[s]}» (${s})` : s)).join('، ');

/** صلاحيات الرد على التعليقات لكل منصة. ناقصة = الرسائل تعمل والتعليقات لا. */
export const COMMENT_NEED = {
  facebook: ['pages_read_engagement', 'pages_read_user_content', 'pages_manage_engagement'],
  instagram: ['instagram_manage_comments', 'pages_read_engagement'],
};

const metaSays = (res) => (res?.error?.message ? ` (رسالة ميتا: ${String(res.error.message).slice(0, 160)})` : '');

/** رابط نافذة تسجيل الدخول. configId = إعداد Facebook Login for Business إن وُجد، وإلا scope. */
export function dialogUrl({ appId, redirectUri, state, configId, graph = 'v21.0' }) {
  const u = new URL(`https://www.facebook.com/${graph}/dialog/oauth`);
  u.searchParams.set('client_id', String(appId));
  u.searchParams.set('redirect_uri', redirectUri);
  u.searchParams.set('state', state);
  u.searchParams.set('response_type', 'code');
  if (configId) u.searchParams.set('config_id', String(configId));
  else u.searchParams.set('scope', LOGIN_SCOPES.join(','));
  return u.toString();
}

/**
 * الكود ← توكن مستخدم طويل ← الصفحات. لا يرمي: يعيد {ok:false, why} عند الفشل.
 * @returns {Promise<{ok:true, userId:string, scopes:string[], pages:Array<{id,name,token,canManage,ig:{id,username}|null}>} | {ok:false, why:string}>}
 */
export async function authorize({ app, code, redirectUri }, { graph, fetchFn } = {}) {
  const g = makeGraph({ graph, fetchFn });
  const appToken = `${app.appId}|${app.appSecret}`;

  const short = await g('oauth/access_token', {
    query: { client_id: app.appId, client_secret: app.appSecret, redirect_uri: redirectUri, code },
  });
  if (!short.ok || !short.data?.access_token) return { ok: false, why: `رفضت ميتا كود الدخول. أعد المحاولة من البرنامج${metaSays(short)}` };

  const long = await g('oauth/access_token', {
    query: { grant_type: 'fb_exchange_token', client_id: app.appId, client_secret: app.appSecret, fb_exchange_token: short.data.access_token },
  });
  if (!long.ok || !long.data?.access_token) return { ok: false, why: `تعذّر الحصول على توكن طويل المدة${metaSays(long)}` };
  const userToken = long.data.access_token;

  const dbg = await g('debug_token', { token: appToken, query: { input_token: userToken } });
  const d = dbg.data?.data;
  if (!dbg.ok || !d?.is_valid) return { ok: false, why: `توكن الدخول غير صالح${metaSays(dbg)}` };
  if (String(d.app_id) !== String(app.appId)) return { ok: false, why: 'توكن الدخول صادر لتطبيق آخر' };

  const pages = [];
  let next = 'me/accounts';
  let query = { fields: 'id,name,access_token,tasks,instagram_business_account{id,username}', limit: 100 };
  for (let i = 0; next && i < 5; i++) {
    const r = await g(next, { token: userToken, query });
    if (!r.ok) return { ok: false, why: `تعذّرت قراءة صفحاتك${metaSays(r)}` };
    for (const p of r.data?.data ?? []) {
      if (!p?.id || !p.access_token) continue;
      const tasks = Array.isArray(p.tasks) ? p.tasks.map(String) : null;
      pages.push({
        id: String(p.id),
        name: String(p.name ?? p.id).slice(0, 120),
        token: String(p.access_token),
        // الاشتراك بالصفحة يحتاج مهمة MODERATE، والرد على إنستغرام يحتاج MESSAGING
        canManage: !tasks || tasks.includes('MODERATE') || tasks.includes('MANAGE'),
        ig: p.instagram_business_account?.id
          ? { id: String(p.instagram_business_account.id), username: String(p.instagram_business_account.username ?? '').slice(0, 60) }
          : null,
      });
    }
    const after = r.data?.paging?.cursors?.after;
    next = r.data?.paging?.next && after ? 'me/accounts' : null;
    query = { ...query, after };
  }
  return { ok: true, userId: String(d.user_id ?? ''), scopes: (d.scopes ?? []).map(String), pages };
}

/**
 * يربط صفحة واحدة: يفحص الصلاحيات ثم يشترك بالصفحة. لا يحفظ شيئاً (الحفظ على المستدعي).
 * @returns {Promise<{ok:boolean, steps:{ok:boolean,warn?:boolean,title:string,fix?:string}[], channels:{platform,externalId,label}[], comments?:{facebook?:boolean,instagram?:boolean}}>}
 */
export async function linkPage({ page, scopes, wantFacebook, wantInstagram }, { graph, fetchFn } = {}) {
  const g = makeGraph({ graph, fetchFn });
  const steps = [];
  const channels = [];
  const have = new Set(scopes ?? []);
  const fail = (title, fix) => {
    steps.push({ ok: false, title, fix });
    return { ok: false, steps, channels };
  };

  if (!wantFacebook && !wantInstagram) return fail('لم تختر ماسنجر ولا إنستغرام', 'ضع علامة على واحد منهما على الأقل');
  if (wantInstagram && !page.ig) {
    return fail('هذه الصفحة غير مربوط بها حساب إنستغرام احترافي',
      'حوّل حساب إنستغرام إلى احترافي واربطه بالصفحة من إعدادات الصفحة، ثم أعد الربط من البرنامج');
  }
  for (const [want, key, name] of [[wantFacebook, 'facebook', 'ماسنجر'], [wantInstagram, 'instagram', 'إنستغرام']]) {
    if (!want) continue;
    const missing = NEED[key].filter((s) => !have.has(s));
    if (missing.length) {
      return fail(`لم تسمح بـ ${plainScopes(missing)}، لذلك لن يرد الموظف على ${name}`,
        'اضغط زر الربط من جديد، وفي نافذة فيسبوك اضغط «تعديل الإعدادات» واترك كل الخيارات مفعّلة');
    }
  }
  if (!page.canManage) {
    return fail('حسابك ليس له تحكم كافٍ بهذه الصفحة', 'يلزم أن تكون مسؤولاً عن الصفحة بصلاحية كاملة أو «إدارة الرسائل والتعليقات» على الأقل');
  }
  steps.push({ ok: true, title: 'الصلاحيات المطلوبة ممنوحة' });

  // التعليقات: نكمل الربط حتى لو نقصت صلاحياتها، ونقول ذلك صراحة
  const comments = {};
  for (const [want, key, name] of [[wantFacebook, 'facebook', 'فيسبوك'], [wantInstagram, 'instagram', 'إنستغرام']]) {
    if (!want) continue;
    const missing = COMMENT_NEED[key].filter((s) => !have.has(s));
    comments[key] = !missing.length;
    steps.push(missing.length
      ? { ok: true, warn: true, title: `الرد على تعليقات ${name} غير متاح: لم تسمح بـ ${plainScopes(missing)}`, fix: 'الرسائل تعمل. لتفعيل التعليقات اضغط زر الربط من جديد واترك كل الخيارات مفعّلة' }
      : { ok: true, title: `صلاحيات تعليقات ${name} ممنوحة` });
  }
  // feed = تعليقات منشورات الصفحة. تعليقات إنستغرام حقل comments في إعداد Webhooks لتطبيق إنستغرام
  const fields = comments.facebook ? [...PAGE_FIELDS, 'feed'] : PAGE_FIELDS;
  const sub = await g(`${page.id}/subscribed_apps`, { token: page.token, method: 'POST', query: { subscribed_fields: fields.join(',') } });
  if (!sub.ok) return fail('تعذّر اشتراك التطبيق في رسائل الصفحة', `تأكد أنك مسؤول عن الصفحة${metaSays(sub)}`);
  steps.push({ ok: true, title: `اشترك الموظف الذكي في رسائل صفحة ${page.name}` });

  if (wantFacebook) channels.push({ platform: 'facebook', externalId: page.id, label: `فيسبوك ${page.name}` });
  if (wantInstagram) channels.push({ platform: 'instagram', externalId: page.ig.id, label: `إنستغرام @${page.ig.username || page.ig.id}` });
  return { ok: true, steps, channels, comments };
}

/** يفك signed_request الذي ترسله ميتا (حذف البيانات / إلغاء التفويض). null إن كان التوقيع غير صحيح. */
export async function parseSignedRequest(signed, appSecret) {
  const [sig, payload] = String(signed ?? '').split('.');
  if (!sig || !payload || !appSecret) return null;
  const enc = new TextEncoder();
  const k = await crypto.subtle.importKey('raw', enc.encode(appSecret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const want = hex(await crypto.subtle.sign('HMAC', k, enc.encode(payload)));
  let got;
  try {
    got = hex(b64urlToBytes(sig));
  } catch {
    return null;
  }
  if (!timingSafeEqual(want, got)) return null;
  try {
    const data = JSON.parse(new TextDecoder().decode(b64urlToBytes(payload)));
    return String(data?.algorithm ?? '').toUpperCase() === 'HMAC-SHA256' ? data : null;
  } catch {
    return null;
  }
}
