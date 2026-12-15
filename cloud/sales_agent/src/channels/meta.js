// 📘 ميتا: Messenger (صفحة فيسبوك) + Instagram Direct + WhatsApp Cloud API — تطبيق ميتا واحد.
// • التحقق من الطلب: X-Hub-Signature-256 = HMAC-SHA256(META_APP_SECRET, الجسم الخام).
// • كل رسالة تُحوَّل إلى حدث موحّد، والإرسال حسب المنصة.

import { bytesToB64, hex, timingSafeEqual } from '../util.js';
import { gsFetchMedia, gsSendAudio, gsSendText, gsTyping } from './gupshup.js';

const enc = new TextEncoder();

export async function verifySignature(rawBody, header, appSecret) {
  if (!appSecret || !header?.startsWith('sha256=')) return false;
  const k = await crypto.subtle.importKey('raw', enc.encode(appSecret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = hex(await crypto.subtle.sign('HMAC', k, enc.encode(rawBody)));
  return timingSafeEqual(sig, header.slice(7));
}

/** طلب التحقق عند تسجيل الرابط في لوحة ميتا. */
export function verifyChallenge(url, verifyToken) {
  const q = url.searchParams;
  if (q.get('hub.mode') === 'subscribe' && verifyToken && timingSafeEqual(String(q.get('hub.verify_token') ?? ''), String(verifyToken))) {
    return new Response(q.get('hub.challenge') ?? '', { status: 200 });
  }
  return new Response('forbidden', { status: 403 });
}

/**
 * @typedef {object} InboundEvent
 * @property {'facebook'|'instagram'|'whatsapp'} platform
 * @property {string} channelId   الصفحة / حساب إنستغرام / phone_number_id
 * @property {string} userId
 * @property {string} [userName]
 * @property {string} mid         معرّف الرسالة (لمنع التكرار)
 * @property {string} text
 * @property {string[]} urls      روابط مشاركة (منشور/ريل) إضافة للنص
 * @property {{url?: string, waMediaId?: string}[]} images
 * @property {{url?: string, waMediaId?: string}[]} [audios] بصمات صوتية
 * @property {boolean} [media]   فيديو أو ملف لا نفهمه
 * @property {'video'|'file'|'audio'} [mediaKind]
 * @property {boolean} [echo]     رسالة خرجت من الصفحة (رد بشري من صندوق ميتا أو ردّنا)
 * @property {string} [echoAppId]
 */

/** @returns {InboundEvent[]} */
export function parseWebhook(body) {
  const out = [];
  if (body?.object === 'page' || body?.object === 'instagram') {
    const platform = body.object === 'page' ? 'facebook' : 'instagram';
    for (const entry of body.entry ?? []) {
      for (const ev of entry.messaging ?? []) {
        const msg = ev.message;
        if (!msg || msg.is_deleted) continue;
        const echo = !!msg.is_echo;
        const channelId = String(echo ? ev.sender?.id : ev.recipient?.id ?? entry.id);
        const userId = String(echo ? ev.recipient?.id : ev.sender?.id);
        const urls = [];
        const images = [];
        const mediaIds = []; // ريلز/منشور شاركه الزبون بزر الإرسال: معرّف الوسائط يُحوَّل لاحقاً إلى رابطه الدائم
        let media = false; // مقطع فيديو أو ملف رفعه الزبون من جهازه: لا رابط له نطابقه
        let mediaKind;
        const audios = []; // بصمة صوتية: تُحوَّل إلى نص
        for (const a of msg.attachments ?? []) {
          const p = a?.payload ?? {};
          const id = p.reel_video_id ?? p.ig_post_media_id ?? p.media_id;
          if (id && /^\d{6,}$/.test(String(id))) {
            mediaIds.push(String(id)); // رابط payload.url هنا غالباً ملف الفيديو على CDN لا رابط المنشور
            continue;
          }
          const u = p.url;
          if (a.type === 'audio') {
            if (u) audios.push({ url: u });
            else (media = true), (mediaKind = 'audio');
            continue;
          }
          if (a.type === 'video' || a.type === 'file') {
            media = true;
            mediaKind = a.type;
            continue;
          }
          if (!u) continue;
          if (a.type === 'image') images.push({ url: u });
          else urls.push(u); // share / reel / fallback: رابط المنشور
        }
        if (msg.reply_to?.story?.url) urls.push(msg.reply_to.story.url);
        out.push({ platform, channelId, userId, mid: String(msg.mid), text: String(msg.text ?? ''), urls, images, mediaIds, media, mediaKind, audios, echo, echoAppId: msg.app_id ? String(msg.app_id) : undefined });
      }
    }
  } else if (body?.object === 'whatsapp_business_account') {
    for (const entry of body.entry ?? []) {
      for (const ch of entry.changes ?? []) {
        const v = ch.value ?? {};
        const channelId = String(v.metadata?.phone_number_id ?? '');
        const names = Object.fromEntries((v.contacts ?? []).map((c) => [c.wa_id, c.profile?.name]));
        for (const m of v.messages ?? []) {
          const images = m.type === 'image' && m.image?.id ? [{ waMediaId: m.image.id }] : [];
          const audios = m.type === 'audio' && m.audio?.id ? [{ waMediaId: m.audio.id }] : [];
          // فيديو أو ملف أو بصمة بلا معرّف: لا نتركه يضيع بصمت، يُحوَّل لإنسان
          const mediaKind = m.type === 'video' ? 'video' : m.type === 'document' ? 'file' : m.type === 'audio' && !audios.length ? 'audio' : undefined;
          const text =
            m.text?.body ?? m.image?.caption ?? m.video?.caption ?? m.document?.caption ?? m.button?.text ?? m.interactive?.button_reply?.title ?? m.interactive?.list_reply?.title ?? '';
          out.push({ platform: 'whatsapp', channelId, userId: String(m.from), userName: names[m.from], mid: String(m.id), text: String(text), urls: [], images, audios, media: !!mediaKind, mediaKind });
        }
      }
    }
  }
  return out;
}

/** إرسال نص للزبون. يعيد true عند النجاح. */
export async function sendText({ platform, channelId, token, provider, externalId }, userId, text, { graph = 'v21.0', fetchFn = fetch } = {}) {
  if (provider === 'gupshup') return gsSendText({ externalId: externalId ?? channelId, token }, userId, text, { fetchFn });
  let url, body;
  if (platform === 'whatsapp') {
    url = `https://graph.facebook.com/${graph}/${channelId}/messages`;
    body = { messaging_product: 'whatsapp', to: userId, type: 'text', text: { body: text.slice(0, 4000) } };
  } else {
    url = `https://graph.facebook.com/${graph}/me/messages`;
    body = { recipient: { id: userId }, messaging_type: 'RESPONSE', message: { text: text.slice(0, 1900) } };
  }
  const r = await fetchFn(url, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
  return r.ok;
}

/**
 * «يكتب...» عند الزبون أثناء تجهيز الرد. ماسنجر وإنستغرام: sender_action، واتساب: قراءة الرسالة مع مؤشر الكتابة.
 * لا يرمي أبداً: فشله لا يؤخر الرد ولا يمنعه.
 */
export async function sendTyping({ platform, channelId, token, provider, externalId }, userId, { graph = 'v21.0', fetchFn = fetch, mid } = {}) {
  if (provider === 'gupshup') return gsTyping({ externalId: externalId ?? channelId, token }, mid, { fetchFn });
  let url, body;
  if (platform === 'whatsapp') {
    if (!mid) return false;
    url = `https://graph.facebook.com/${graph}/${channelId}/messages`;
    body = { messaging_product: 'whatsapp', status: 'read', message_id: mid, typing_indicator: { type: 'text' } };
  } else if (platform === 'facebook' || platform === 'instagram') {
    url = `https://graph.facebook.com/${graph}/me/messages`;
    body = { recipient: { id: userId }, sender_action: 'typing_on' };
  } else return false;
  try {
    const r = await fetchFn(url, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    });
    return r.ok;
  } catch {
    return false;
  }
}

const MAX_IMAGE = 4 * 1024 * 1024;
export const MAX_AUDIO = 8 * 1024 * 1024;

/**
 * بصمة صوتية من رابط عام (ملف مؤقت عندنا). ماسنجر وإنستغرام: مرفق audio، واتساب: audio.link. true عند النجاح.
 */
export async function sendAudio({ platform, channelId, token, provider, externalId }, userId, link, { graph = 'v21.0', fetchFn = fetch } = {}) {
  if (provider === 'gupshup') return gsSendAudio({ externalId: externalId ?? channelId, token }, userId, link, { fetchFn });
  let url, body;
  if (platform === 'whatsapp') {
    url = `https://graph.facebook.com/${graph}/${channelId}/messages`;
    body = { messaging_product: 'whatsapp', to: userId, type: 'audio', audio: { link } };
  } else {
    url = `https://graph.facebook.com/${graph}/me/messages`;
    body = { recipient: { id: userId }, messaging_type: 'RESPONSE', message: { attachment: { type: 'audio', payload: { url: link, is_reusable: false } } } };
  }
  try {
    const r = await fetchFn(url, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    });
    return r.ok;
  } catch {
    return false;
  }
}

/** يحمّل صورة الزبون إلى data: URL للنموذج (حد 4 ميغا). null عند الفشل. */
export async function fetchImage(ref, { token, graph = 'v21.0', fetchFn = fetch, channel }) {
  const m = await fetchMedia(ref, { token, graph, fetchFn, maxBytes: MAX_IMAGE, channel });
  return m ? `data:${m.type || 'image/jpeg'};base64,${m.b64}` : null;
}

/** يحمّل ملف وسائط (صورة/بصمة) من رابط ميتا أو بمعرّف واتساب. {type, b64, bytes} أو null. */
export async function fetchMedia(ref, { token, graph = 'v21.0', fetchFn = fetch, maxBytes = MAX_AUDIO, channel }) {
  if (channel?.provider === 'gupshup') {
    const g = await gsFetchMedia(ref, { externalId: channel.externalId, token: channel.token ?? token }, { fetchFn, maxBytes });
    return g ? { type: g.type, b64: bytesToB64(g.buf), bytes: g.buf.byteLength } : null;
  }
  try {
    let url = ref.url;
    const headers = {};
    if (ref.waMediaId) {
      const meta = await fetchFn(`https://graph.facebook.com/${graph}/${ref.waMediaId}`, { headers: { authorization: `Bearer ${token}` } });
      if (!meta.ok) return null;
      url = (await meta.json()).url;
      headers.authorization = `Bearer ${token}`;
    }
    if (!url) return null;
    const r = await fetchFn(url, { headers });
    if (!r.ok) return null;
    const buf = await r.arrayBuffer();
    if (!buf.byteLength || buf.byteLength > maxBytes) return null;
    const type = (r.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
    return { type, b64: bytesToB64(buf), bytes: buf.byteLength };
  } catch {
    return null;
  }
}
