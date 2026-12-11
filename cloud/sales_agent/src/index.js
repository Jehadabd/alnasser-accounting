// 🛍️ الموظف الذكي للمبيعات — نقطة الدخول (Cloudflare Worker).
//
//   GET  /health                 فحص
//   GET  /webhooks/meta          تحقق ميتا عند تسجيل الرابط
//   POST /webhooks/meta          رسائل فيسبوك/إنستغرام/واتساب (يُرد 200 فوراً، والمعالجة بعدها)
//   *    /api/v1/...             برنامج الحاسوب (ترخيص موقَّع) — انظر api.js
//
// الأسرار (wrangler secret put): META_APP_SECRET, META_VERIFY_TOKEN, META_APP_ID, ENC_KEY

import { handleApi } from './api.js';
import { parseWebhook, verifyChallenge, verifySignature } from './channels/meta.js';
import { handleInbound } from './pipeline.js';
import { Store } from './store.js';
import { HttpError, json } from './util.js';

export function makeHandler({ fetchFn } = {}) {
  return {
    async fetch(request, env, ctx) {
      const url = new URL(request.url);
      const store = new Store(env.DB, env.ENC_KEY);
      const deps = { store, env, fetchFn: fetchFn ?? fetch };
      try {
        if (url.pathname === '/health') return json({ ok: true });

        if (url.pathname === '/webhooks/meta') {
          if (request.method === 'GET') return verifyChallenge(url, env.META_VERIFY_TOKEN);
          if (request.method !== 'POST') return new Response('method', { status: 405 });
          const raw = await request.text();
          if (!(await verifySignature(raw, request.headers.get('x-hub-signature-256'), env.META_APP_SECRET))) {
            return new Response('bad signature', { status: 401 });
          }
          let events = [];
          try {
            events = parseWebhook(JSON.parse(raw));
          } catch {}
          // ميتا تريد 200 سريعاً؛ الرد على الزبون يكمل في الخلفية
          ctx.waitUntil(
            Promise.allSettled(events.map((e) => handleInbound(e, deps))).then(() =>
              Math.random() < 0.02 ? store.pruneProcessed(7 * 24 * 3600e3) : null,
            ),
          );
          return new Response('EVENT_RECEIVED', { status: 200 });
        }

        if (url.pathname.startsWith('/api/v1/')) return await handleApi(request, url, deps);
        return json({ error: 'not_found' }, 404);
      } catch (e) {
        if (e instanceof HttpError) return json({ error: e.code, message: e.message }, e.status);
        console.error('sales-agent', e?.stack || e);
        return json({ error: 'internal', message: 'خطأ داخلي' }, 500);
      }
    },
  };
}

export default makeHandler();
