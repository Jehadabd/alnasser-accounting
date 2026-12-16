// 🛍️ الموظف الذكي للمبيعات — نقطة الدخول (Cloudflare Worker).
//
//   GET  /health                 فحص
//   GET  /privacy, /terms        سياسة الخصوصية وشروط الخدمة (تطلبهما ميتا للنشر) — انظر legal.js
//   GET  /webhooks/meta          تحقق ميتا عند تسجيل الرابط
//   POST /webhooks/meta          رسائل فيسبوك/إنستغرام/واتساب + تعليقات المنشورات (يُرد 200 فوراً، والمعالجة بعدها)
//   GET|POST /webhooks/meta/s/<hookId>   نفسه لتطبيق ميتا الخاص بمحل (سرّه ورمز تحققه من meta_apps)
//   *    /oauth/meta/...         الطريقة الثالثة: ربط ماسنجر وإنستغرام بتسجيل الدخول بفيسبوك — انظر oauth.js
//   *    /api/v1/...             برنامج الحاسوب (ترخيص موقَّع) — انظر api.js
//   *    /api/v1/delivery/...    التوصيل عبر الوسيط (أي نسخة مرخّصة) — انظر delivery/delivery_api.js
//   GET  /api/v1/live            WebSocket: حدث فوري للبرنامج عند طلب أو تعليق جديد — انظر hub.js (ربط HUB)
//   POST /webhooks/gupshup/<hook> رسائل واتساب عبر Gupshup (رابط سري لكل رقم) — انظر channels/gupshup.js
//   POST /webhooks/telegram      بوت التنبيهات الموحّد (ربط المحل بضغطة) — انظر channels/telegram.js
//   GET  /media/<id>.mp3         بصمة رد مؤقتة (ساعة) تجلبها المنصة
//   *    /admin/v1/...           أداة الأدمن (Bearer ADMIN_TOKEN) — انظر admin.js
//
// أسرار الباقات (wrangler secret put): DEEPINFRA_API_KEY، ELEVENLABS_API_KEY، ADMIN_TOKEN،
//   TELEGRAM_BOT_TOKEN + TELEGRAM_WEBHOOK_SECRET (ومتغير TELEGRAM_BOT_NAME)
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
import { handleAdmin } from './admin.js';
import { handleGuide } from './guide.js';
import { gsEnrich } from './channels/gupshup.js';
import { telegramWebhook } from './channels/telegram.js';
import { daily } from './reports.js';
import { deliveryService, handleDelivery } from './delivery/delivery_api.js';
import { pollDeliveries } from './delivery/delivery_poll.js';

export { InboxHub } from './hub.js';

/** يطابق wrangler.toml [triggers]. */
export const DELIVERY_CRON = '*/15 * * * *';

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
      const deps = { store, env, fetchFn: fetchFn ?? fetch, waitUntil: (p) => ctx?.waitUntil?.(p), origin: String(env.PUBLIC_ORIGIN || url.origin).replace(/\/+$/, '') };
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

        const gs = url.pathname.match(/^\/webhooks\/gupshup\/([A-Za-z0-9_-]{16,64})$/);
        if (gs) return await gupshupWebhook(request, ctx, deps, gs[1]);
        if (url.pathname === '/webhooks/telegram') return await telegramWebhook(request, deps);
        const media = url.pathname.match(/^\/media\/([A-Za-z0-9_-]{16,40})\.mp3$/);
        if (media) {
          const m = await store.getMedia(media[1]);
          if (!m) return new Response('gone', { status: 404 });
          const bin = atob(m.b64);
          const bytes = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
          return new Response(bytes, { headers: { 'content-type': m.type, 'cache-control': 'private, max-age=3600' } });
        }
        if (url.pathname.startsWith('/admin/v1/')) {
          return await handleAdmin(request, url, deps);
        }
        if (url.pathname.startsWith('/oauth/meta/')) {
          return await handleOauth(request, url, deps);
        }
        // ✨ مساعد الناصر: لكل نسخة مرخّصة، بمسار منفصل لا يفتح بقية واجهة المحل
        if (url.pathname === '/api/v1/guide') {
          return await handleGuide(request, deps);
        }
        // 🚚 التوصيل (الوسيط): لكل نسخة مرخّصة، بمسار منفصل — انظر delivery/delivery_api.js
        if (url.pathname.startsWith('/api/v1/delivery/')) {
          return await handleDelivery(request, url, deps);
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

/**
 * واتساب عبر Gupshup: الرابط سري لكل رقم (hook_id)، فلا يقبل إلا أحداث تلك القناة.
 * الصيغة v3 = صيغة ميتا نفسها، فيفهمها parseWebhook ثم يمر الحدث بالمسار نفسه.
 */
async function gupshupWebhook(request, ctx, deps, hookId) {
  if (request.method !== 'POST') return new Response('ok');
  const channel = await deps.store.channelByHook(hookId);
  if (!channel || channel.provider !== 'gupshup') return new Response('not found', { status: 404 });
  let body;
  try {
    body = await request.json();
  } catch {
    return new Response('ok');
  }
  ctx.waitUntil(deps.store.bumpUsage('webhook'));
  const events = gsEnrich(body, parseWebhook({ ...body, object: 'whatsapp_business_account' }))
    .filter((e) => e.platform === 'whatsapp')
    .map((e) => ({ ...e, channelId: channel.externalId }));
  deps = { ...deps, startedAt: Date.now(), hookShopId: channel.shopId, enqueue: deps.env?.HUB ? (shopId, item) => enqueueRetry(deps.env, shopId, item) : null };
  ctx.waitUntil(Promise.allSettled(events.map((e) => handleInbound(e, deps))));
  return new Response('ok', { status: 200 });
}

const handler = makeHandler();
export default {
  fetch: handler.fetch,
  async scheduled(event, env, ctx) {
    const store = new Store(env.DB, env.ENC_KEY);
    // كل 15 دقيقة: حالات شحنات الوسيط. يومياً 03:00 UTC: التقرير والتنظيف
    if (event?.cron === DELIVERY_CRON) {
      ctx.waitUntil(pollDeliveries(deliveryService({ store, env, fetchFn: fetch })).catch((e) => console.error('delivery', e?.stack || e)));
      return;
    }
    ctx.waitUntil(daily(env, store).catch((e) => console.error('daily', e?.stack || e)));
  },
};
