// 🛍️ الموظف الذكي للمبيعات — نقطة الدخول (Cloudflare Worker).
//
//   GET  /health                 فحص
//   GET  /privacy, /terms        سياسة الخصوصية وشروط الخدمة (تطلبهما ميتا للنشر) — انظر legal.js
//   GET  /webhooks/meta          تحقق ميتا عند تسجيل الرابط
//   POST /webhooks/meta          رسائل فيسبوك/إنستغرام/واتساب + تعليقات المنشورات (يُرد 200 فوراً، والمعالجة بعدها)
//   GET|POST /webhooks/meta/s/<hookId>   نفسه لتطبيق ميتا الخاص بمحل (سرّه ورمز تحققه من meta_apps)
//   *    /oauth/meta/...         الطريقة الثالثة: ربط ماسنجر وإنستغرام بتسجيل الدخول بفيسبوك — انظر oauth.js
//   *    /api/v1/...             برنامج الحاسوب (ترخيص موقَّع) — انظر api.js
//   GET  /api/v1/live            WebSocket: حدث فوري للبرنامج عند طلب أو تعليق جديد — انظر hub.js (ربط HUB)
//
// الأسرار (wrangler secret put): ENC_KEY. مفاتيح ميتا يُدخلها المالك من شاشة «الخادم» (أو META_APP_ID/META_APP_SECRET/META_VERIFY_TOKEN هنا وتغلب)
// اختياري: OWNER_LIC = رقم ترخيص المالك (يقصر شاشة الخادم عليه)
// اختياري (متغيرات): META_LOGIN_CONFIG_ID (إعداد Facebook Login for Business)، PUBLIC_ORIGIN (إن تغيّر النطاق)

import { handleApi } from './api.js';
import { parseWebhook, verifyChallenge, verifySignature } from './channels/meta.js';
import { handleInbound } from './pipeline.js';
import { handleComment, parseComments } from './comments.js';
import { handleOauth } from './oauth.js';
import { legalPage } from './legal.js';
import { Store } from './store.js';
import { HttpError, json } from './util.js';
import { metaAppOf, webhookAuthOf } from './server_config.js';
import { enqueueRetry, hubNotifier } from './hub.js';
import { pruneLearning } from './learning.js';
import { pruneErrors } from './agent_errors.js';

export { InboxHub } from './hub.js';

export function makeHandler({ fetchFn } = {}) {
  return {
    async fetch(request, env, ctx) {
      const url = new URL(request.url);
      const store = new Store(env.DB, env.ENC_KEY);
      store.onChange = hubNotifier(env);
      // البحث بالمعنى (اختياري): ربط Workers AI، وتحديث المتجهات في الخلفية
      store.ai = env.AI;
      store.bg = (p) => ctx?.waitUntil?.(p);
      // كل عدّاد استهلاك يُكتب بعد التحقق من صاحب الطلب: الطلبات المزيفة لا تكتب في القاعدة
      const deps = { store, env, fetchFn: fetchFn ?? fetch, waitUntil: (p) => ctx?.waitUntil?.(p) };
      try {
        if (url.pathname === '/health') return json({ ok: true });
        const legal = legalPage(request, url);
        if (legal) return legal;

        if (url.pathname === '/webhooks/meta') {
          const app = await metaAppOf(env);
          return await metaWebhook(request, ctx, { ...deps, hookAppId: app?.appId }, await webhookAuthOf(env));
        }
        const hook = url.pathname.match(/^\/webhooks\/meta\/s\/([A-Za-z0-9_-]{8,64})$/);
        if (hook) {
          const app = await store.metaAppByHook(hook[1]);
          if (!app) return new Response('not found', { status: 404 });
          return await metaWebhook(request, ctx, { ...deps, hookShopId: app.shopId, hookAppId: app.appId }, {
            secret: app.appSecret,
            verifyToken: app.verifyToken,
          });
        }

        if (url.pathname.startsWith('/oauth/meta/')) {
          return await handleOauth(request, url, deps);
        }
        if (url.pathname.startsWith('/api/v1/')) {
          return await handleApi(request, url, deps);
        }
        return json({ error: 'not_found' }, 404);
      } catch (e) {
        if (e instanceof HttpError) return json({ error: e.code, message: e.message }, e.status);
        console.error('sales-agent', e?.stack || e);
        return json({ error: 'internal', message: 'خطأ داخلي' }, 500);
      }
    },
  };
}

/** تحقق ميتا (GET) أو حدث موقَّع (POST): يُرد 200 فوراً والرد على الزبون يكمل في الخلفية. */
async function metaWebhook(request, ctx, deps, { secret, verifyToken }) {
  const url = new URL(request.url);
  if (request.method === 'GET') return verifyChallenge(url, verifyToken);
  if (request.method !== 'POST') return new Response('method', { status: 405 });
  const raw = await request.text();
  if (!(await verifySignature(raw, request.headers.get('x-hub-signature-256'), secret))) {
    return new Response('bad signature', { status: 401 });
  }
  ctx.waitUntil(deps.store.bumpUsage('webhook'));
  // وقت المعالجة يُحسب من هنا (يُرد على ميتا بعد قليل، ثم 30 ثانية فقط)، والفشل العابر يذهب لطابور الغرفة
  deps = { ...deps, startedAt: Date.now(), enqueue: deps.env?.HUB ? (shopId, item) => enqueueRetry(deps.env, shopId, item) : null };
  let events = [];
  let comments = [];
  try {
    const body = JSON.parse(raw);
    events = parseWebhook(body);
    comments = parseComments(body);
  } catch {}
  ctx.waitUntil(
    Promise.allSettled([...events.map((e) => handleInbound(e, deps)), ...comments.map((c) => handleComment(c, deps))]).then(() =>
      Math.random() < 0.02
        ? Promise.all([
            deps.store.pruneProcessed(7 * 24 * 3600e3),
            deps.store.pruneComments(30 * 24 * 3600e3),
            pruneLearning(deps.store).catch(() => {}),
            pruneErrors(deps.store).catch(() => {}),
          ])
        : null,
    ),
  );
  return new Response('EVENT_RECEIVED', { status: 200 });
}

export default makeHandler();
