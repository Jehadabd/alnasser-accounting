// 🔁 مسار الرسالة الواردة: قناة → منع التكرار → تسجيل → تجميع الرسائل المتتالية → الموظف الذكي → إرسال.

import { compactMemory, reply } from './agent/agent.js';
import { makeLlm } from './agent/llm.js';
import { fetchImage, sendText } from './channels/meta.js';
import { makeNotifier } from './channels/telegram.js';
import { extractUrls, resolveLinkKey } from './links.js';
import { clip, sleep } from './util.js';

export const FALLBACK_TEXT = 'أهلاً بك 🌹 سيرد عليك أحد موظفينا قريباً.';

/**
 * @param {import('./channels/meta.js').InboundEvent} ev
 * @param {{store: import('./store.js').Store, env: any, fetchFn?: typeof fetch, debounceMs?: number}} deps
 * @returns {Promise<{status: string, text?: string}>}
 */
export async function handleInbound(ev, deps) {
  const { store, env } = deps;
  const fetchFn = deps.fetchFn ?? fetch;
  const graph = env.GRAPH_VERSION || 'v21.0';

  const channel = await store.channelFor(ev.platform, ev.channelId);
  if (!channel) return { status: 'unknown_channel' };
  // ويب هوك تطبيق محل معيّن: لا يُقبل منه حدث لقناة محل آخر (تطبيقه يوقّع ما يشاء)
  if (deps.hookShopId && channel.shopId !== deps.hookShopId) return { status: 'foreign_channel' };
  // التطبيق الذي نرسل بتوكنه: echo منه = ردّنا نحن، ومن غيره = رد صاحب المحل
  const ownAppId = channel.appId ?? deps.hookAppId ?? env.META_APP_ID;

  if (ev.echo) {
    // رسالة خرجت من الصفحة: إن لم تكن من تطبيقنا فقد رد صاحب المحل بنفسه → نسكت ونتركه
    if (ev.echoAppId && ownAppId && ev.echoAppId === String(ownAppId)) return { status: 'own_echo' };
    const convId = `${channel.shopId}|${ev.platform}|${ev.userId}`;
    const conv = await store.getConversation(convId);
    if (!conv) return { status: 'echo_no_conv' };
    if (ev.text) await store.addMessage(convId, 'human', clip(ev.text, 2000));
    const shop = await store.getShop(channel.shopId);
    const hours = Number(shop?.settings?.handoffHours ?? 12);
    await store.setState(convId, 'human', new Date(Date.now() + hours * 3600e3).toISOString());
    return { status: 'human_took_over' };
  }

  if (!(await store.claimMessage(`${ev.platform}:${ev.mid}`))) return { status: 'duplicate' };

  const urls = [...new Set([...(ev.urls ?? []), ...extractUrls(ev.text)])].slice(0, 3);
  const shown = [ev.text, ...(ev.urls ?? [])].filter(Boolean).join('\n') || (ev.images?.length ? '[صورة]' : '');
  if (!shown.trim()) return { status: 'empty' };

  const { convId, messageId } = await store.recordInbound({
    shopId: channel.shopId,
    platform: ev.platform,
    channelId: ev.channelId,
    userId: ev.userId,
    userName: ev.userName,
    text: clip(shown, 2000),
  });

  const shop = await store.getShop(channel.shopId);
  const settings = shop?.settings ?? {};
  if (settings.paused) return { status: 'paused' };

  let conv = await store.getConversation(convId);
  if (conv.state === 'human') {
    if (conv.state_until && Date.parse(conv.state_until) < Date.now()) await store.setState(convId, 'bot');
    else return { status: 'human_mode' };
  }

  // الزبون يكتب عادةً على دفعات: ننتظر قليلاً ونرد مرة واحدة على آخر رسالة فقط
  await sleep(deps.debounceMs ?? Number(settings.debounceMs ?? 2500));
  conv = await store.getConversation(convId);
  if (conv.latest_in !== messageId) return { status: 'superseded' };

  const secrets = await store.shopSecrets(shop);
  const notify = makeNotifier(secrets, fetchFn);
  const out = await think({ store, env, conv, settings, secrets, notify, fetchFn, urls, imageRefs: ev.images ?? [], token: channel.token, graph });

  // channelFor يعيد externalId، وsendText ينتظر channelId (كان رابط واتساب يخرج /undefined/messages)
  const sent = await sendText({ ...channel, channelId: channel.externalId }, ev.userId, out.text, { graph, fetchFn });
  if (sent) await store.addMessage(convId, 'assistant', out.text);
  return { status: sent ? out.status : 'send_failed', text: out.text };
}

/** قلب الرد (مشترك بين القنوات وتجربة المحادثة من البرنامج). */
export async function think({ store, env, conv, settings, secrets, notify, fetchFn = fetch, urls = [], imageRefs = [], token, graph }) {
  const cap = Number(settings.dailyCap ?? env.DAILY_LLM_CAP ?? 1500);
  const llm = makeLlm(secrets?.ai ?? {}, fetchFn);
  if (!llm.available || !(await store.takeLlmQuota(conv.shop_id, cap))) {
    await store.setState(conv.id, 'human', new Date(Date.now() + 3600e3).toISOString());
    await notify(`⚠️ الموظف الذكي متوقف (${llm.available ? 'تجاوز الحد اليومي' : 'لا يوجد نموذج بمفتاح'}). زبون ينتظر على ${conv.platform}: ${conv.user_name ?? ''}`);
    return { text: FALLBACK_TEXT, status: 'fallback' };
  }

  const linkHits = [];
  for (const u of urls) {
    const key = await resolveLinkKey(u, fetchFn);
    if (key) linkHits.push({ key, product: await store.productByLink(conv.shop_id, key) });
  }
  const images = [];
  for (const ref of imageRefs.slice(0, 2)) {
    const d = await fetchImage(ref, { token, graph, fetchFn });
    if (d) images.push(d);
  }

  try {
    const r = await reply({ store, llm, conv, settings, linkHits, images, notify });
    try {
      await compactMemory({ store, llm, conv: await store.getConversation(conv.id) });
    } catch {}
    return { text: r.text, status: r.orderId ? 'order' : r.handoff ? 'handoff' : 'replied' };
  } catch (e) {
    await store.setState(conv.id, 'human', new Date(Date.now() + 3600e3).toISOString());
    await notify(`⚠️ تعذّر رد الموظف الذكي على ${conv.platform} (${clip(e?.message, 150)}). زبون ينتظر: ${conv.user_name ?? ''}`);
    return { text: FALLBACK_TEXT, status: 'fallback' };
  }
}
