// 🔁 مسار الرسالة الواردة: قناة → منع التكرار → تسجيل → تجميع الرسائل المتتالية → الموظف الذكي → إرسال.

import { KEEP, compactMemory, lastTurn, reply } from './agent/agent.js';
import { quickAnswer } from './agent/quick.js';
import { matchScreenshot, shotReply } from './agent/screenshot.js';
import { makeGraph } from './channels/connect.js';
import { fetchImage, fetchMedia, sendAudio, sendText, sendTyping } from './channels/meta.js';
import { VOICE_TAG, transcribe } from './agent/voice.js';
import { elevenTts, whisper } from './agent/speech.js';
import { channelOverPlan, giveBack, kindOf, metered, planOf, planStopped, platformKey, recordWa, shopLlm, takeQuota } from './billing.js';
import { makeNotifier } from './channels/telegram.js';
import { extractUrls, resolveLink } from './links.js';
import { pfbid, postCaption, productByCaption, productsInCaption } from './captions.js';
import { shopLicenseExpired } from './auth.js';
import { clip, sleep, splitMessage } from './util.js';
import { addReplyExample } from './learning.js';
import { logError } from './agent_errors.js';

export const FALLBACK_TEXT = 'أهلاً بك 🌹 سيرد عليك أحد موظفينا قريباً.';

// ⏳ طابور الانتظار: بعد الرد على ميتا لا يبقى للخادم إلا 30 ثانية (حد waitUntil في Cloudflare).
// إن رفضت كل النماذج (حد الطلبات/عطل/بطء) أو نفد الوقت، لا نرد «سيرد عليك موظف» فوراً:
// تُحفظ الرسالة في غرفة المحل (InboxHub) ويُعاد الرد بمنبّه بعد 20 ثانية، ثم دقيقة، ثم دقيقتين، ثم 5 دقائق.
// بعد آخر محاولة فقط تذهب المحادثة لموظف.
/** وقت معالجة الرسالة من لحظة الرد على ميتا (يبقى هامش للإرسال ضمن الـ30 ثانية). */
export const LIVE_BUDGET_MS = 23000;
/** متى تُعاد المحاولة، محسوباً من لحظة الفشل الأول. */
export const RETRY_AT = Object.freeze([20e3, 60e3, 120e3, 300e3]);
/** وقت كل إعادة من الطابور (منبّه Durable Object يتحمل حتى 15 دقيقة). */
export const RETRY_BUDGET_MS = 120e3;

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
    if (ev.text) {
      // رد صاحب المحل على سؤال الزبون: يُقترح مثالاً على أسلوبه (لا يستعمله الموظف قبل موافقته)
      const question = await pendingQuestion(store, convId);
      if (question) await addReplyExample(store, { shopId: channel.shopId, convId, question, answer: ev.text }).catch(() => false);
      await store.addMessage(convId, 'human', clip(ev.text, 2000));
    }
    const shop = await store.getShop(channel.shopId);
    const hours = Number(shop?.settings?.handoffHours ?? 12);
    await store.setState(convId, 'human', new Date(Date.now() + hours * 3600e3).toISOString());
    return { status: 'human_took_over' };
  }

  if (!(await store.claimMessage(`${ev.platform}:${ev.mid}`))) return { status: 'duplicate' };

  // اشتراك المحل انتهى: لا رد ولا استدعاء للنموذج ولا تخزين للرسالة
  const shop0 = await store.getShop(channel.shopId);
  if (shopLicenseExpired(shop0)) return { status: 'license_expired' };
  // باقة الموظف الذكي انتهت: يتوقف فقط، والإعدادات تبقى كما هي
  if (planStopped(shop0)) return { status: 'plan_expired' };
  // بعد تخفيض الباقة: الصفحات/الأرقام الزائدة عن حدها لا يرد عليها الموظف (تبقى مربوطة)
  if (await channelOverPlan(store, shop0, channel.platform, channel.externalId)) return { status: 'plan_channel_limit' };
  if (ev.platform === 'whatsapp') await recordWa(store, env, channel, { inbound: 1 });

  // ريلز أو منشور شاركه الزبون من التطبيق: نسأل Graph عن رابطه الدائم ليطابق الروابط المحفوظة
  const shared = await permalinks(ev.mediaIds, { token: channel.token, graph, fetchFn });
  const urls = [...new Set([...shared, ...(ev.urls ?? []), ...extractUrls(ev.text)])].slice(0, 3);
  const voice = ev.audios?.length ? ev.audios[0] : null;
  const shown =
    [ev.text, ...shared, ...(ev.urls ?? [])].filter(Boolean).join('\n') ||
    (voice ? VOICE_TAG : ev.images?.length ? '[صورة]' : ev.mediaIds?.length ? '[منشور مُشارَك]' : ev.media ? MEDIA_LABEL[ev.mediaKind ?? 'video'] : '');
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

  const secrets = await store.shopSecrets(shop);
  const notify = makeNotifier(secrets, fetchFn, env);
  // channelFor يعيد externalId، وsendText ينتظر channelId (كان رابط واتساب يخرج /undefined/messages)
  const to = { ...channel, channelId: channel.externalId };
  // «يكتب...» فوراً للرسالة النصية، فيعرف الزبون أن رسالته وصلت أثناء الانتظار والتفكير (لا ننتظره هنا).
  // الصورة والمقطع قد يذهبان لإنسان، فلا نُظهر «يكتب...» ثم نسكت؛ والبصمة بعد أن تُسمع.
  const typeNow = () => sendTyping(to, ev.userId, { graph, fetchFn, mid: ev.mid });
  let typing = String(ev.text ?? '').trim() && !ev.images?.length ? typeNow() : null;

  // بصمة صوتية: تُحوَّل إلى نص قبل الانتظار، فيراها النموذج في السجل كأنها مكتوبة
  let text = ev.text;
  if (voice) {
    const heard = await hearVoice({ store, env, conv, settings, secrets, shop, channel, notify, ref: voice, token: channel.token, graph, fetchFn });
    if (!heard.text) {
      await logError(store, { shopId: channel.shopId, platform: ev.platform, kind: 'voice_failed', detail: heard.error });
      return { status: await handToHuman({ store, conv, settings, notify, why: `بصمة صوتية لم أستطع سماعها (${heard.error})`, icon: '🎤', kind: 'بصمة صوتية', status: 'voice_human' }) };
    }
    text = [ev.text, heard.text].filter(Boolean).join('\n');
    typing ??= typeNow();
    await store.setMessageText(messageId, clip(`${VOICE_TAG} ${text}`, 2000));
  }

  // الزبون يكتب عادةً على دفعات: ننتظر قليلاً ونرد مرة واحدة على آخر رسالة فقط
  await sleep(deps.debounceMs ?? Number(settings.debounceMs ?? 2500));
  conv = await store.getConversation(convId);
  if (conv.latest_in !== messageId) return { status: 'superseded' };
  // مؤشر الكتابة يجب أن يصل قبل الرد، وإلا ظهر «يكتب...» بعد الرد
  await typing;

  // مقطع رفعه الزبون من جهازه، أو منشور مُشارَك تعذّر معرفة رابطه: لا نخمّن المادة، ننتظر رد إنسان
  if (!voice && !urls.length && !ev.images?.length && (ev.media || ev.mediaIds?.length) && !String(ev.text ?? '').trim()) {
    const why = ev.media ? `أرسل ${MEDIA_LABEL[ev.mediaKind ?? 'video'].slice(1, -1)}` : 'شارك منشوراً لم أعرف رابطه';
    return { status: await handToHuman({ store, conv, settings, notify, why }) };
  }

  // صورة بلا رابط: لقطة من منشور للمحل نعرّفها، وغيرها تنتظر رد إنسان (قرار صاحب المحل)
  if (ev.images?.length && !urls.length) {
    const photo = await answerPhoto({ store, env, conv, settings, secrets, shop, channel, notify, fetchFn, ref: ev.images[0], token: channel.token, graph });
    if (!photo.text) return { status: photo.status };
    const ok = await sendText(to, ev.userId, photo.text, { graph, fetchFn });
    if (ok && ev.platform === 'whatsapp') await recordWa(store, env, channel, { outbound: 1 });
    if (ok) await store.addMessage(convId, 'assistant', photo.text);
    else await logError(store, { shopId: channel.shopId, platform: ev.platform, kind: 'send_failed', detail: 'رد صورة' });
    return { status: ok ? photo.status : 'send_failed', text: photo.text };
  }

  const queue =
    deps.startedAt && deps.enqueue
      ? () => {
          const now = Date.now();
          const item = { convId, messageId, platform: ev.platform, channelId: ev.channelId, userId: ev.userId, mid: ev.mid, text, urls, voice: !!voice, origin: deps.origin };
          return deps.enqueue(channel.shopId, { ...item, attempt: 0, firstAt: now, due: now + RETRY_AT[0] });
        }
      : null;
  return answerAndSend({
    store, env, conv, settings, secrets, shop, notify, fetchFn, graph, to, typeNow, text, urls, queue,
    voiceIn: !!voice,
    origin: deps.origin,
    userId: ev.userId,
    token: channel.token,
    until: deps.startedAt ? deps.startedAt + LIVE_BUDGET_MS : undefined,
  });
}

/**
 * يفكر ثم يرسل الرد (مشترك بين الرسالة الواردة وإعادتها من الطابور).
 * queue: يحفظ الرسالة للإعادة إن فشلت كل النماذج فشلاً عابراً؛ final: آخر محاولة (بعدها لموظف).
 * stillCurrent: قبل الإرسال، هل ما زالت هذه آخر رسالة للزبون؟ (الإعادة المتأخرة لا ترد على رسالة قديمة)
 */
async function answerAndSend({ store, env, conv, settings, secrets, shop, notify, fetchFn, graph, to, typeNow, text, urls, queue, userId, token, until, final = false, skipQuota = false, stillCurrent, voiceIn = false, origin }) {
  // النموذج قد يبحث بنفسه عدة جولات: نجدد «يكتب...» كل 8 ثوانٍ على الأقل (يختفي عند الزبون بعد نحو 20 ثانية)
  let typedAt = Date.now();
  const onRound = () => {
    if (Date.now() - typedAt < 8000) return null;
    typedAt = Date.now();
    return typeNow().catch(() => false);
  };
  let out = await think({ store, env, conv, settings, secrets, shop, notify, fetchFn, urls, text, token, graph, onRound, until, queue: !!queue, final, skipQuota });
  if (out.status === 'queued') {
    try {
      return { status: 'queued', next: await queue() };
    } catch (e) {
      out = await giveUp({ store, conv, notify, detail: `تعذّر حفظ الرسالة في طابور الانتظار: ${clip(e?.message, 150)}` });
    }
  }
  if (stillCurrent && !(await stillCurrent())) return { status: 'superseded' };
  // VIP: الزبون أرسل بصمة → الرد ببصمة بصوت بشري ما دام في الباقة رصيد (وإلا نص كالمعتاد)
  const spoken = voiceIn && out.status !== 'fallback' && out.status !== 'limit'
    ? await speakReply({ store, env, shop, notify, to, userId, text: out.text, origin, graph, fetchFn })
    : false;
  // رد طويل (قائمة كل الأنواع) يُرسل على رسائل متتالية بدل أن يقطعه ماسنجر.
  // بعد البصمة يُرسل النص فقط إن كان فيه رابط (الرابط لا يُنطق).
  const parts = spoken ? (/https?:\/\//.test(out.text) ? splitMessage(out.text) : []) : splitMessage(out.text);
  let delivered = 0;
  for (const part of parts) {
    if (!(await sendText(to, userId, part, { graph, fetchFn }))) break;
    delivered++;
  }
  if (to.platform === 'whatsapp') await recordWa(store, env, to, { outbound: delivered + (spoken ? 1 : 0) });
  const sent = delivered > 0 || spoken;
  if (sent && delivered < parts.length) {
    await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'send_failed', detail: `وصل ${delivered} من ${parts.length} أجزاء الرد` });
  }
  if (sent) await store.addMessage(conv.id, 'assistant', out.text);
  else await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'send_failed', detail: `حالة الرد ${out.status}` });
  // تلخيص الذاكرة (طلب نموذج إضافي) بعد إرسال الرد لا قبله: الزبون لا ينتظره
  await out.after?.().catch(() => {});
  return { status: sent ? out.status : 'send_failed', text: out.text };
}

/**
 * صورة من الزبون: إن كانت لقطة من منشور أو ريلز لمادة نعرفها نرسل رابط المنشور ونسأل «هل هذه هي المادة؟»،
 * وإلا لا نرد ونحوّل المحادثة لإنسان بصمت (مع تنبيه للمحل).
 * @returns {Promise<{status: string, text?: string}>}
 */
export async function answerPhoto({ store, env, conv, settings, secrets, shop, channel, notify, fetchFn = fetch, ref, token, graph }) {
  const toHuman = async (why, broken = false) => {
    if (broken) await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'photo_failed', detail: why });
    return { status: await handToHuman({ store, conv, settings, notify, why, icon: '📷', kind: 'صورة', status: 'photo_human' }) };
  };
  shop ??= await store.getShop(conv.shop_id);
  const llm = shopLlm({ store, env, shop, secrets, fetchFn, use: 'vision', item: 'photo' });
  const cap = Number(settings.dailyCap ?? env.DAILY_LLM_CAP ?? 1500);
  if (!llm.available || !(await store.takeLlmQuota(conv.shop_id, cap))) return toHuman('الموظف الذكي متوقف الآن');
  const q = llm.paid ? await takeQuota({ store, shop, kind: 'image', notify }) : { ok: true };
  if (!q.ok) return toHuman('انتهى رصيد فهم الصور في الباقة');
  const image = await fetchImage(ref, { token, graph, fetchFn, channel });
  if (!image) {
    await giveBack({ store, shop, kind: 'image', period: q.period });
    return toHuman('تعذّر فتح الصورة', true);
  }
  let found;
  try {
    found = await matchScreenshot({ store, llm, shopId: conv.shop_id, image });
    await llm.meter.flush();
  } catch (e) {
    await llm.meter.flush();
    await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'photo_failed', detail: clip(e?.message, 200) });
    return toHuman('تعذّر تحليل الصورة');
  }
  if (!found.matches.length) {
    return toHuman(found.screenshot ? `لقطة من منشور لم أجد مادتها (بحثت عن «${found.query}»)` : 'الموظف الذكي لا يرد على الصور');
  }
  return { status: 'photo_match', text: shotReply(found.matches, settings) };
}

const MEDIA_LABEL = { video: '[مقطع فيديو]', file: '[ملف]', audio: '[بصمة صوتية]' };

/**
 * يحمّل البصمة ويحوّلها إلى نص. {text} أو {error}.
 * باقة مدفوعة: Whisper على DeepInfra ويُعدّ من رصيد البصمات. غير ذلك: Gemini بمفتاح المحل ومن الحد اليومي.
 */
export async function hearVoice({ store, env, conv, settings, secrets, shop, channel, notify, ref, token, graph, fetchFn = fetch }) {
  shop ??= await store.getShop(conv.shop_id);
  const plan = planOf(shop);
  const key = platformKey(env);
  if (plan && metered(plan, 'voice_in') && key) {
    const q = await takeQuota({ store, shop, kind: 'voice_in', notify });
    if (!q.ok) return { error: 'انتهى رصيد سماع البصمات في الباقة' };
    const audio = await fetchMedia(ref, { token, graph, fetchFn, channel });
    if (!audio) {
      await giveBack({ store, shop, kind: 'voice_in', period: q.period });
      return { error: 'تعذّر تحميل الملف أو حجمه كبير' };
    }
    const r = await whisper(audio, { key, model: env.WHISPER_MODEL, fetchFn, url: ref.url });
    if (r.seconds) await store.addSpend(shop.id, 'whisper', { units: r.seconds, usd: r.usd });
    return r;
  }
  const cap = Number(settings.dailyCap ?? env.DAILY_LLM_CAP ?? 1500);
  if (!(secrets?.ai?.keys ?? []).some((k) => k.provider === 'gemini' && k.key)) return { error: 'لا يوجد مفتاح Gemini' };
  if (!(await store.takeLlmQuota(conv.shop_id, cap))) return { error: 'تجاوز الحد اليومي' };
  const audio = await fetchMedia(ref, { token, graph, fetchFn, channel });
  if (!audio) return { error: 'تعذّر تحميل الملف أو حجمه كبير' };
  return transcribe(audio, secrets.ai, { fetchFn, url: ref.url });
}

/**
 * الرد ببصمة (ElevenLabs) إن كانت في الباقة وبقي رصيد. true = أُرسلت البصمة.
 * الملف يُحفظ ساعة في media_tmp ويُرسل رابطه (/media/<id>.mp3) للمنصة.
 */
export async function speakReply({ store, env, shop, notify, to, userId, text, origin, graph, fetchFn = fetch }) {
  const plan = planOf(shop);
  if (!plan || !metered(plan, 'voice_out') || !env?.ELEVENLABS_API_KEY || !text) return false;
  const base = String(env.PUBLIC_ORIGIN || origin || '').replace(/\/+$/, '');
  if (!base) return false;
  const q = await takeQuota({ store, shop, kind: 'voice_out', notify });
  if (!q.ok) return false;
  const tts = await elevenTts(text, env, { fetchFn });
  if (!tts.b64) {
    await giveBack({ store, shop, kind: 'voice_out', period: q.period });
    await logError(store, { shopId: shop.id, platform: to.platform, kind: 'voice_failed', detail: `الرد الصوتي: ${tts.error}` });
    return false;
  }
  await store.addSpend(shop.id, 'elevenlabs', { units: tts.chars, usd: tts.usd });
  const id = await store.putMedia(tts.type, tts.b64);
  const ok = await sendAudio(to, userId, `${base}/media/${id}.mp3`, { graph, fetchFn });
  if (!ok) await logError(store, { shopId: shop.id, platform: to.platform, kind: 'send_failed', detail: 'بصمة الرد' });
  return ok;
}

/** يحوّل المحادثة لإنسان مدة handoffHours وينبّه المحل. */
async function handToHuman({ store, conv, settings, notify, why, icon = '🎬', kind = 'رسالة', status = 'media_human' }) {
  const hours = Number(settings.handoffHours ?? 12);
  await store.setState(conv.id, 'human', new Date(Date.now() + hours * 3600e3).toISOString());
  await notify(`${icon} زبون أرسل ${kind} على ${conv.platform}: ${conv.user_name ?? ''}\n${why}، رد عليه بنفسك.`);
  return status;
}

/** معرّفات وسائط (ريلز/منشور مُشارَك) → روابطها الدائمة. الفشل يعيد قائمة أقصر، لا يرمي. */
export async function permalinks(ids, { token, graph, fetchFn = fetch }) {
  if (!ids?.length || !token) return [];
  const g = makeGraph({ graph, fetchFn });
  const out = [];
  for (const id of ids.slice(0, 3)) {
    const r = await g(id, { token, query: { fields: 'permalink' } }).catch(() => null);
    const link = r?.ok ? r.data?.permalink : null;
    if (typeof link === 'string' && link.startsWith('https://')) out.push(link);
  }
  return out;
}

/** قلب الرد (مشترك بين القنوات وتجربة المحادثة من البرنامج). */
export async function think({ store, env, conv, settings, secrets, shop, notify, fetchFn = fetch, urls = [], text = '', imageRefs = [], token, graph, onRound, until, queue = false, final = false, skipQuota = false }) {
  // سؤال عن العنوان/الدوام/التوصيل/الدفع/الرقم وجوابه مكتوب: رد فوري بلا نموذج
  if (!urls.length && !imageRefs.length) {
    const { turn, prevBot } = lastTurn(await store.recentMessages(conv.id, KEEP).catch(() => []));
    // إذا كان آخر رد سؤالاً («استلام لو توصيل؟») فكلمة «توصيل» جواب له لا سؤال جديد: يكمل النموذج
    const answering = /[؟?]/.test(String(prevBot?.content ?? ''));
    const quick = answering ? null : quickAnswer(turn.replace(VOICE_TAG, ' '), settings);
    if (quick) return { text: quick, status: 'quick' };
  }
  const cap = Number(settings.dailyCap ?? env.DAILY_LLM_CAP ?? 1500);
  shop ??= await store.getShop(conv.shop_id);
  const llm = shopLlm({ store, env, shop: shop ?? { id: conv.shop_id }, secrets, fetchFn, until });
  // حد الباقة لهذه المنصة (فيسبوك/إنستغرام يومي، واتساب شهري): يتوقف هذا البند فقط، والتنبيه مرة واحدة
  const kind = kindOf(conv.platform);
  if (llm.available && !skipQuota && kind && shop) {
    const q = await takeQuota({ store, shop, kind, notify });
    if (!q.ok) {
      await store.setState(conv.id, 'human', new Date(Date.now() + 3600e3).toISOString());
      return { text: FALLBACK_TEXT, status: 'limit' };
    }
  }
  // الإعادة من الطابور لا تُحسب مرة ثانية من الحد اليومي: الرسالة نفسها
  if (!llm.available || (!skipQuota && !(await store.takeLlmQuota(conv.shop_id, cap)))) {
    const why = llm.available ? 'تجاوز الحد اليومي' : 'لا يوجد نموذج بمفتاح';
    await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'llm_off', detail: why });
    await store.setState(conv.id, 'human', new Date(Date.now() + 3600e3).toISOString());
    await notify(`⚠️ الموظف الذكي متوقف (${why}). زبون ينتظر على ${conv.platform}: ${conv.user_name ?? ''}`);
    return { text: FALLBACK_TEXT, status: 'fallback' };
  }

  const linkHits = [];
  for (const u of urls) {
    // رابط المشاركة المختصر يُفك أولاً حتى المنشور نفسه (معرّفه الرقمي أو pfbid)
    const { key: found, url: real } = await resolveLink(u, fetchFn);
    // رابط مشاركة لم يُفك قد يكون صاحب المحل ربطه بنفسه بالمفتاح نفسه
    let key = found;
    const product = key ? await store.productByLink(conv.shop_id, key) : null;
    if (!product && key?.startsWith('facebookpfbid:')) key = null; // postCaption يعرف pfbid من الرابط
    // منشور غير مربوط بمادة: نقرأ نصه من صفحة المحل ونبحث به في المواد
    const post = product ? null : await postCaption({ store, shopId: conv.shop_id, url: real, key, graph, fetchFn });
    if (post) {
      const candidates = await productsInCaption(store, conv.shop_id, post.caption);
      linkHits.push({ key: post.key, product: null, post: { caption: post.caption, candidates } });
    } else if (found || pfbid(real)) linkHits.push({ key: found ?? `facebookpfbid:${pfbid(real)}`, product });
  }
  // بلا رابط: ربما نسخ الزبون شرح منشور مربوط بمادة
  if (!urls.length && text) {
    const hit = await productByCaption(store, conv.shop_id, text).catch(() => null);
    if (hit) linkHits.push({ ...hit, caption: true });
  }
  const images = []; // الصور لا تصل هنا: answerPhoto يتولاها
  for (const ref of imageRefs.slice(0, 2)) {
    const d = await fetchImage(ref, { token, graph, fetchFn });
    if (d) images.push(d);
  }

  // 📏 قياس التوكنز: استدعاءات هذا الرد تُجمع وتُكتب مرة واحدة (لا يوقف الرد إن فشل)
  llm.meter.startReply();
  try {
    const r = await reply({ store, llm, conv, settings, linkHits, images, notify, onRound });
    llm.meter.endReply();
    await llm.meter.flush();
    // after: يستدعيه المستدعي بعد إرسال الرد (تلخيص ما قبل آخر KEEP رسالة)
    const after = async () => {
      try {
        await compactMemory({ store, llm, conv: await store.getConversation(conv.id) });
      } catch {}
      await llm.meter.flush();
    };
    return { text: r.text, status: r.orderId ? 'order' : r.handoff ? 'handoff' : 'replied', after };
  } catch (e) {
    await llm.meter.flush();
    // فشل عابر وهناك طابور: الزبون ينتظر قليلاً بدل أن يُحوَّل لموظف فوراً
    if (queue && !final && e?.retryable) {
      await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'llm_queued', detail: clip(e?.message, 300) });
      return { text: null, status: 'queued' };
    }
    return giveUp({ store, conv, notify, detail: clip(e?.message, 300) });
  }
}

/** لا رد من النموذج: المحادثة لموظف ساعة، وتنبيه المحل. التفاصيل التقنية لشاشة المالك فقط. */
export async function giveUp({ store, conv, notify, detail }) {
  await logError(store, { shopId: conv.shop_id, platform: conv.platform, kind: 'llm_failed', detail });
  await store.setState(conv.id, 'human', new Date(Date.now() + 3600e3).toISOString());
  await notify(`⚠️ الموظف الذكي لم يستطع الرد الآن. زبون ينتظر على ${conv.platform}: ${conv.user_name ?? ''}، رد عليه بنفسك.`);
  return { text: FALLBACK_TEXT, status: 'fallback' };
}

/**
 * إعادة رسالة من طابور الانتظار (يستدعيها منبّه InboxHub). {status, next?}: next = المحاولة التالية إن فشلت هذه أيضاً.
 * لا تُعاد إن كتب الزبون بعدها (رسالته الجديدة تُعالج وحدها) أو رد صاحب المحل أو أُوقف الموظف.
 */
export async function retryQueued(item, { store, env, fetchFn = fetch }) {
  const graph = env.GRAPH_VERSION || 'v21.0';
  const current = async () => (await store.getConversation(item.convId))?.latest_in === item.messageId;
  let conv = await store.getConversation(item.convId);
  if (!conv || conv.latest_in !== item.messageId) return { status: 'superseded' };
  if (conv.state === 'human') {
    if (conv.state_until && Date.parse(conv.state_until) < Date.now()) await store.setState(conv.id, 'bot');
    else return { status: 'human_mode' };
  }
  const channel = await store.channelFor(item.platform, item.channelId);
  if (!channel) return { status: 'unknown_channel' };
  const shop = await store.getShop(channel.shopId);
  if (shopLicenseExpired(shop)) return { status: 'license_expired' };
  if (planStopped(shop)) return { status: 'plan_expired' };
  const settings = shop?.settings ?? {};
  if (settings.paused) return { status: 'paused' };
  const secrets = await store.shopSecrets(shop);
  const notify = makeNotifier(secrets, fetchFn, env);
  const to = { ...channel, channelId: channel.externalId };
  const typeNow = () => sendTyping(to, item.userId, { graph, fetchFn, mid: item.mid });
  await typeNow().catch(() => false);
  const attempt = Number(item.attempt) || 0;
  const final = attempt >= RETRY_AT.length - 1;
  const next = { ...item, attempt: attempt + 1, due: Number(item.firstAt) + (RETRY_AT[attempt + 1] ?? RETRY_AT.at(-1)) };
  return answerAndSend({
    store, env, conv, settings, secrets, shop, notify, fetchFn, graph, to, typeNow,
    voiceIn: !!item.voice,
    origin: item.origin,
    text: item.text ?? '',
    urls: Array.isArray(item.urls) ? item.urls : [],
    userId: item.userId,
    token: channel.token,
    until: Date.now() + RETRY_BUDGET_MS,
    final,
    skipQuota: true,
    queue: final ? null : async () => next,
    stillCurrent: current,
  });
}

/**
 * سؤال الزبون الذي يجيب عنه صاحب المحل الآن: آخر رسائل الزبون المتتالية (ولو رد الموظف بعدها).
 * رد صاحب المحل الثاني على التوالي لا يُعد جواباً جديداً.
 */
export async function pendingQuestion(store, convId) {
  const recent = await store.recentMessages(convId, 8).catch(() => []);
  let j = recent.length;
  if (!j || recent[j - 1].role === 'human') return null;
  while (j > 0 && recent[j - 1].role === 'assistant') j--;
  let i = j;
  while (i > 0 && recent[i - 1].role === 'user') i--;
  const turn = recent.slice(i, j).map((m) => String(m.content ?? '').replace(VOICE_TAG, '').trim()).filter(Boolean).join('\n');
  return turn ? clip(turn, 500) : null;
}
