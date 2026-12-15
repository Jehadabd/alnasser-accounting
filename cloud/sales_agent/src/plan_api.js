// 🖥️ واجهة البرنامج للباقة: لوحة الاستهلاك، توزيع الرصيد، ربط تيليغرام بضغطة، طلب ربط واتساب،
// وتذاكر الذكاء لفواتير الموردين (البرنامج يستعمل مفتاح صاحب البرنامج عبر الخادم، لا يراه أبداً).
//
//   GET    /usage                 الباقة + المستعمل/المتبقي لكل بند
//   PUT    /plan/alloc            {alloc: {invoice: 50, ...}} ما يريده المحل فعلاً، والباقي يتحول ردود واتساب
//   POST   /telegram/link         رابط t.me للربط بضغطة
//   DELETE /telegram              فك ربط تيليغرام
//   GET    /whatsapp              حالة واتساب (القناة + آخر طلب ربط)
//   POST   /whatsapp/request      {phone, name} طلب ربط رقم (ينفّذه صاحب البرنامج، ويُنبَّه على تيليغرام)
//   POST   /ai/ticket             {kind:'invoice'} يأخذ فاتورة من رصيد الباقة ويعيد تذكرة
//   POST   /ai/chat               {ticket, messages, maxTokens?, temperature?, json?} استدعاء نموذج بالتذكرة

import { HttpError, clip, json } from './util.js';
import { PLANS, cleanAlloc } from './plans.js';
import { aiConfigFor, platformKey, planOf, takeQuota, usageView } from './billing.js';
import { makeLlm } from './agent/llm.js';
import { llmCostUsd } from './plans.js';
import { linkUrl, makeNotifier, notifyOwner, telegramState } from './channels/telegram.js';

/** استدعاءات النموذج المسموحة للفاتورة الواحدة (قراءة الصفحات + تصحيح). */
export const CALLS_PER_INVOICE = 8;

async function readJson(request) {
  try {
    return await request.json();
  } catch {
    throw new HttpError(400, 'JSON غير صالح');
  }
}

/** يعيد Response أو null إن لم يكن المسار من هنا. */
export async function handlePlanApi(request, route, shopId, deps) {
  const { store, env } = deps;
  const fetchFn = deps.fetchFn ?? fetch;
  switch (route) {
    case 'GET /usage': {
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      return json({ ...(await usageView(store, shop)), telegram: telegramState(secrets, env), ai: { platform: !!platformKey(env) } });
    }
    case 'PUT /plan/alloc': {
      const b = await readJson(request);
      const shop = await store.getShop(shopId);
      const plan = planOf(shop);
      if (!plan || PLANS[plan.id].ownKeys) throw new HttpError(400, 'توزيع الرصيد متاح في الباقات المدفوعة فقط', 'no_plan');
      // التوزيع ملك المحل: لا يغيّر تاريخ الباقة (at) حتى لا يُعدّ «أحدث» من ترخيص قادم
      await store.setPlan(shopId, { ...plan, alloc: cleanAlloc(plan.id, b?.alloc) });
      return json(await usageView(store, await store.getShop(shopId)));
    }
    case 'POST /telegram/link': {
      if (!env.TELEGRAM_BOT_TOKEN || !env.TELEGRAM_BOT_NAME) throw new HttpError(503, 'بوت التنبيهات لم يُفعَّل بعد على الخادم', 'tg_off');
      const code = await store.createTgLink(shopId);
      return json({ url: linkUrl(env, code), expiresInSec: 1800 });
    }
    case 'DELETE /telegram': {
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      delete secrets.tgChat;
      delete secrets.tgName;
      await store.updateShop(shopId, { secrets: { ...secrets, tgChat: undefined, tgName: undefined } });
      return json({ ok: true });
    }
    case 'POST /telegram/test': {
      const shop = await store.getShop(shopId);
      const ok = await makeNotifier(await store.shopSecrets(shop), fetchFn, env)('✅ تجربة: تنبيهات الموظف الذكي تعمل.');
      return json({ ok });
    }
    case 'GET /whatsapp': {
      const channels = (await store.listChannels(shopId)).filter((c) => c.platform === 'whatsapp');
      const requests = await store.listWaRequests({ shopId });
      const shop = await store.getShop(shopId);
      const plan = planOf(shop);
      return json({
        allowed: plan ? PLANS[plan.id].waNumbers : null,
        channels,
        request: requests[0] ?? null,
      });
    }
    case 'POST /whatsapp/request': {
      const b = await readJson(request);
      const phone = String(b?.phone ?? '').replace(/[^\d+]/g, '');
      if (!/^\+?\d{9,15}$/.test(phone)) throw new HttpError(400, 'اكتب رقم واتساب صحيحاً مع رمز الدولة (مثل 9647701234567)');
      const shop = await store.getShop(shopId);
      const plan = planOf(shop);
      if (plan && !PLANS[plan.id].waNumbers) throw new HttpError(403, 'واتساب غير متاح في باقتك الحالية', 'plan_no_wa');
      const have = (await store.listChannels(shopId)).filter((c) => c.platform === 'whatsapp').length;
      if (plan && have >= PLANS[plan.id].waNumbers) throw new HttpError(403, 'وصلت لعدد أرقام واتساب في باقتك', 'plan_wa_max');
      const name = clip(String(b?.name ?? shop?.settings?.shopName ?? ''), 80);
      const r = await store.addWaRequest(shopId, { phone, name });
      deps.waitUntil?.(notifyOwner(store, env, `🟢 طلب ربط واتساب: ${name || shopId}\nالرقم: ${phone}\nافتح أداة الأدمن ← واتساب لإكماله.`, fetchFn));
      return json({ ok: true, id: r.id });
    }
    case 'POST /ai/ticket': {
      const b = await readJson(request);
      const kind = String(b?.kind ?? 'invoice');
      if (kind !== 'invoice') throw new HttpError(400, 'نوع غير معروف');
      const shop = await store.getShop(shopId);
      const plan = planOf(shop);
      if (!plan || PLANS[plan.id].ownKeys) throw new HttpError(403, 'فواتير الموردين بالذكاء عبر الخادم متاحة في الباقات المدفوعة', 'no_plan');
      if (!platformKey(env)) throw new HttpError(503, 'ذكاء الخادم لم يُفعَّل بعد', 'ai_off');
      const notify = makeNotifier(await store.shopSecrets(shop), fetchFn, env);
      const q = await takeQuota({ store, shop, kind: 'invoice', notify });
      if (!q.ok) throw new HttpError(429, `انتهى رصيد فواتير الموردين في باقتك (${q.limit})`, 'quota');
      const ticket = await store.createTicket(shopId, 'invoice');
      return json({ ticket, used: q.used, limit: q.limit, calls: CALLS_PER_INVOICE });
    }
    case 'POST /ai/chat': {
      const b = await readJson(request);
      const t = await store.useTicket(shopId, String(b?.ticket ?? ''), CALLS_PER_INVOICE);
      if (!t) throw new HttpError(403, 'التذكرة منتهية أو استُعملت بالكامل', 'ticket');
      const shop = await store.getShop(shopId);
      const hasImage = JSON.stringify(b?.messages ?? []).includes('image_url');
      const cfg = aiConfigFor(shop, {}, env, hasImage ? 'vision' : 'text');
      if (!cfg.paid) throw new HttpError(503, 'ذكاء الخادم لم يُفعَّل بعد', 'ai_off');
      const messages = Array.isArray(b?.messages) ? b.messages.slice(0, 20) : [];
      if (!messages.length) throw new HttpError(400, 'لا رسائل');
      const llm = makeLlm(cfg.ai, fetchFn, {
        timeoutMs: 90_000,
        onUsage: ({ model, usage }) => store.addSpend(shopId, 'deepinfra.invoice', { units: usage?.prompt_tokens ?? 0, units2: usage?.completion_tokens ?? 0, usd: llmCostUsd(model, usage) }),
      });
      const r = await llm.chat({
        messages,
        maxTokens: Math.min(Number(b?.maxTokens) || 4000, 8000),
        temperature: Number.isFinite(Number(b?.temperature)) ? Number(b.temperature) : 0,
        ...(b?.json ? { responseFormat: { type: 'json_object' } } : {}),
      });
      return json({ content: r.message?.content ?? '', usage: r.usage ?? null, model: r.model });
    }
    default:
      return null;
  }
}
