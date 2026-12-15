// 🟢 واتساب عبر Gupshup (مزوّد معتمد من ميتا: لا يحتاج صاحب البرنامج شركة ولا Tech Provider).
//
// كل رقم واتساب لمحل = «تطبيق» في Gupshup له appId ورمز (app token). القناة تُحفظ هكذا:
//   platform = 'whatsapp', provider = 'gupshup', external_id = appId, token = app token، hook_id = رابط سري.
// الرسائل الواردة تصل إلى /webhooks/gupshup/<hook_id> بصيغة ميتا (v3) فيفهمها parseWebhook نفسه.
//
// الإرسال: POST https://partner.gupshup.io/partner/app/{appId}/v3/message  (Authorization: <app token>)
// القراءة + «يكتب...»: POST .../partner/app/{appId}/v1/event
// الاشتراك بالويب هوك: POST .../partner/app/{appId}/subscription (version 3, modes MESSAGE)
// المصدر: partner-docs.gupshup.io (قُرئت 2026-12-15). أي اختلاف عند التجربة يُصلح هنا فقط.

const BASE = 'https://partner.gupshup.io/partner';

const headers = (token, json = true) => ({ authorization: String(token), ...(json ? { 'content-type': 'application/json' } : {}) });

/** إرسال نص. true عند النجاح. */
export async function gsSendText({ externalId, token }, to, text, { fetchFn = fetch } = {}) {
  try {
    const r = await fetchFn(`${BASE}/app/${encodeURIComponent(externalId)}/v3/message`, {
      method: 'POST',
      headers: headers(token),
      body: JSON.stringify({ messaging_product: 'whatsapp', recipient_type: 'individual', to: String(to), type: 'text', text: { body: String(text).slice(0, 4000) } }),
    });
    return r.ok;
  } catch {
    return false;
  }
}

/** إرسال بصمة من رابط عام (ملفنا المؤقت). true عند النجاح. */
export async function gsSendAudio({ externalId, token }, to, link, { fetchFn = fetch } = {}) {
  try {
    const r = await fetchFn(`${BASE}/app/${encodeURIComponent(externalId)}/v3/message`, {
      method: 'POST',
      headers: headers(token),
      body: JSON.stringify({ messaging_product: 'whatsapp', recipient_type: 'individual', to: String(to), type: 'audio', audio: { link } }),
    });
    return r.ok;
  } catch {
    return false;
  }
}

/** قراءة الرسالة + «يكتب...». لا يرمي. */
export async function gsTyping({ externalId, token }, mid, { fetchFn = fetch } = {}) {
  if (!mid) return false;
  try {
    const r = await fetchFn(`${BASE}/app/${encodeURIComponent(externalId)}/v1/event`, {
      method: 'POST',
      headers: headers(token),
      body: JSON.stringify({ type: 'message-event', message: { messaging_product: 'whatsapp', status: 'read', message_id: mid, typing_indicator: { type: 'text' } } }),
    });
    return r.ok;
  } catch {
    return false;
  }
}

/** يسجّل رابط الويب هوك للتطبيق (يُستدعى عند الربط). {ok, error?} */
export async function gsSubscribe({ externalId, token }, url, { fetchFn = fetch } = {}) {
  try {
    const body = new URLSearchParams({ modes: 'MESSAGE', tag: 'alnasser', url, version: '3', showOnUI: 'false' });
    const r = await fetchFn(`${BASE}/app/${encodeURIComponent(externalId)}/subscription`, {
      method: 'POST',
      headers: { authorization: String(token), 'content-type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
    });
    if (r.ok) return { ok: true };
    const t = await r.text().catch(() => '');
    // مشترك مسبقاً بنفس الوسم: نجاح
    if (/already|exists|duplicate/i.test(t)) return { ok: true };
    return { ok: false, error: `Gupshup: HTTP ${r.status} ${t.slice(0, 120)}` };
  } catch (e) {
    return { ok: false, error: String(e?.message ?? e).slice(0, 120) };
  }
}

/**
 * يحمّل وسائط واتساب الواردة (صورة/بصمة). الرابط المباشر أولاً (بالرمز)، ثم واجهة التنزيل.
 * {type, bytes(ArrayBuffer)} أو null.
 */
export async function gsFetchMedia(ref, { externalId, token }, { fetchFn = fetch, maxBytes }) {
  const tries = [];
  if (ref.url) tries.push({ url: ref.url, h: { authorization: String(token) } });
  if (ref.waMediaId) tries.push({ url: `${BASE}/app/${encodeURIComponent(externalId)}/media/${encodeURIComponent(ref.waMediaId)}`, h: { authorization: String(token) } });
  for (const t of tries) {
    try {
      const r = await fetchFn(t.url, { headers: t.h });
      if (!r.ok) continue;
      const buf = await r.arrayBuffer();
      if (!buf.byteLength || buf.byteLength > maxBytes) return null;
      return { type: (r.headers.get('content-type') || '').split(';')[0].trim().toLowerCase(), buf };
    } catch {}
  }
  return null;
}

/** معرّف تطبيق Gupshup صالح الشكل (UUID أو أرقام/حروف). */
export const validAppId = (s) => /^[A-Za-z0-9-]{8,64}$/.test(String(s ?? ''));

/** يضيف رابط الوسائط ومعرّف التطبيق إلى أحداث Gupshup (parseWebhook يأخذ المعرّف فقط). */
export function gsEnrich(body, events) {
  const urls = new Map();
  for (const e of body?.entry ?? []) {
    for (const ch of e.changes ?? []) {
      for (const m of ch.value?.messages ?? []) {
        const media = m.image ?? m.audio;
        if (media?.id && media.url) urls.set(String(media.id), String(media.url));
      }
    }
  }
  for (const ev of events) {
    for (const list of [ev.images, ev.audios]) {
      for (const ref of list ?? []) if (ref.waMediaId && urls.has(ref.waMediaId)) ref.url = urls.get(ref.waMediaId);
    }
  }
  return events;
}
