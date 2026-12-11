// 🖥️ واجهة برنامج الحاسوب (Authorization: License <ترخيص البرنامج>).

import { authenticateShop } from './auth.js';
import { think } from './pipeline.js';
import { makeNotifier } from './channels/telegram.js';
import { HttpError, clip, json } from './util.js';
import { PROVIDERS } from './agent/llm.js';

const PLATFORMS = new Set(['facebook', 'instagram', 'whatsapp', 'tiktok']);
const MAX_BODY = 2 * 1024 * 1024;

/** الإعدادات المسموح بها (لا يُخزَّن غيرها) وأنواعها. */
const SETTINGS = {
  shopName: 'str', address: 'str', hours: 'str', delivery: 'str', extra: 'str', dialect: 'str',
  paused: 'bool', showQty: 'bool', lowStock: 'num', handoffHours: 'num', dailyCap: 'num', debounceMs: 'num',
};

export function cleanSettings(input) {
  const out = {};
  for (const [k, t] of Object.entries(SETTINGS)) {
    if (!(k in (input ?? {}))) continue;
    const v = input[k];
    if (t === 'str') out[k] = clip(String(v ?? ''), k === 'extra' ? 1200 : 200);
    else if (t === 'bool') out[k] = v === true;
    else if (Number.isFinite(Number(v))) out[k] = Math.max(0, Math.min(Number(v), k === 'dailyCap' ? 100000 : 100000));
  }
  return out;
}

export function cleanAi(ai) {
  const models = (ai?.models ?? []).filter((m) => PROVIDERS[m?.provider] && m?.model).slice(0, 8)
    .map((m) => ({ provider: m.provider, model: String(m.model).slice(0, 120) }));
  const keys = (ai?.keys ?? []).filter((k) => PROVIDERS[k?.provider] && k?.key).slice(0, 12)
    .map((k) => ({ provider: k.provider, key: String(k.key).trim().slice(0, 300) }));
  return { models, keys };
}

async function body(request) {
  const len = Number(request.headers.get('content-length') || 0);
  if (len > MAX_BODY) throw new HttpError(413, 'الطلب كبير: أرسل الكاتالوج على دفعات');
  try {
    return await request.json();
  } catch {
    throw new HttpError(400, 'JSON غير صالح');
  }
}

/** @param {Request} request @param {URL} url @param {{store: import('./store.js').Store, env: any, fetchFn?: typeof fetch}} deps */
export async function handleApi(request, url, deps) {
  const { store } = deps;
  const { shopId } = await authenticateShop(request, deps.env);
  await store.ensureShop(shopId);
  const route = `${request.method} ${url.pathname.replace(/^\/api\/v1/, '')}`;

  switch (route) {
    case 'GET /status': {
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      return json({
        shop: shopId,
        settings: shop.settings,
        catalogSyncedAt: shop.catalogSyncedAt,
        counts: await store.catalogCounts(shopId),
        channels: await store.listChannels(shopId),
        ai: { models: (secrets.ai?.models ?? []).length, keys: (secrets.ai?.keys ?? []).length },
        telegram: !!(secrets.telegramBotToken && secrets.telegramChatId),
        webhook: `${url.origin}/webhooks/meta`,
      });
    }
    case 'PUT /settings': {
      const b = await body(request);
      const secrets = {};
      if (b.ai) secrets.ai = cleanAi(b.ai);
      if (b.telegram) {
        secrets.telegramBotToken = clip(String(b.telegram.botToken ?? ''), 100);
        secrets.telegramChatId = clip(String(b.telegram.chatId ?? ''), 40);
      }
      await store.updateShop(shopId, {
        settings: b.settings ? cleanSettings(b.settings) : undefined,
        secrets: Object.keys(secrets).length ? secrets : undefined,
      });
      return json({ ok: true });
    }
    case 'PUT /channels': {
      const b = await body(request);
      const platform = String(b.platform ?? '');
      const externalId = String(b.externalId ?? '').trim();
      const token = String(b.token ?? '').trim();
      if (!PLATFORMS.has(platform) || !/^[\w.-]{3,64}$/.test(externalId) || token.length < 10) {
        throw new HttpError(400, 'بيانات القناة ناقصة: المنصة، المعرّف، والرمز');
      }
      const r = await store.putChannel(shopId, { platform, externalId, token, label: clip(b.label ?? '', 80) });
      if (!r.ok) throw new HttpError(409, r.why);
      return json({ ok: true });
    }
    case 'DELETE /channels': {
      await store.deleteChannel(shopId, url.searchParams.get('platform') ?? '', url.searchParams.get('externalId') ?? '');
      return json({ ok: true });
    }
    case 'PUT /catalog': {
      const b = await body(request);
      const products = Array.isArray(b.products) ? b.products.slice(0, 2000) : [];
      const deleted = Array.isArray(b.deleted) ? b.deleted.map(Number).filter(Number.isInteger).slice(0, 5000) : [];
      const links = Array.isArray(b.links) ? b.links.slice(0, 2000) : [];
      await store.syncCatalog(shopId, { products, deleted, links, full: b.full === true });
      return json({ ok: true, counts: await store.catalogCounts(shopId) });
    }
    case 'GET /orders': {
      return json({ orders: await store.listOrders(shopId, Number(url.searchParams.get('after') ?? 0)) });
    }
    case 'POST /orders/ack': {
      const b = await body(request);
      await store.ackOrders(shopId, (b.ids ?? []).map(Number).filter(Number.isInteger).slice(0, 500));
      return json({ ok: true });
    }
    case 'GET /conversations': {
      return json({ conversations: await store.listConversations(shopId, { state: url.searchParams.get('state') || undefined }) });
    }
    case 'POST /conversations/state': {
      const b = await body(request);
      const id = String(b.id ?? '');
      if (!id.startsWith(`${shopId}|`) || !['bot', 'human'].includes(b.state)) throw new HttpError(400, 'طلب غير صالح');
      await store.setState(id, b.state, null);
      return json({ ok: true });
    }
    case 'POST /test-chat': {
      // 🧪 تجربة الموظف من داخل البرنامج بلا فيسبوك ولا واتساب
      const b = await body(request);
      const text = clip(String(b.text ?? '').trim(), 1000);
      if (!text) throw new HttpError(400, 'اكتب رسالة');
      const convId = `${shopId}|test|desktop`;
      if (b.reset) await store.compact(convId, '', Number.MAX_SAFE_INTEGER);
      await store.recordInbound({ shopId, platform: 'test', channelId: 'desktop', userId: 'desktop', userName: 'تجربة', text });
      await store.setState(convId, 'bot');
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      const conv = await store.getConversation(convId);
      const out = await think({
        store, env: deps.env, conv, settings: shop.settings, secrets,
        notify: makeNotifier(secrets, deps.fetchFn), fetchFn: deps.fetchFn, urls: [...text.matchAll(/https?:\/\/\S+/g)].map((m) => m[0]),
      });
      await store.addMessage(convId, 'assistant', out.text);
      return json({ reply: out.text, status: out.status });
    }
    default:
      throw new HttpError(404, 'مسار غير معروف');
  }
}
