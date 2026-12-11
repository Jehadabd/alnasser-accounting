// أدوات مشتركة صغيرة بلا اعتماديات.

/** رد JSON. */
export function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', ...headers },
  });
}

/** خطأ يُعاد للعميل برمز HTTP محدد ورسالة عربية واضحة. */
export class HttpError extends Error {
  constructor(status, message, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export const nowIso = () => new Date().toISOString();

/** تطبيع عربي للبحث: يوحّد الألف والياء والتاء المربوطة ويحذف التشكيل والتطويل. */
export function normalizeArabic(s) {
  return String(s ?? '')
    .toLowerCase()
    .replace(/[ً-ٰٟـ]/g, '') // تشكيل وتطويل
    .replace(/[أإآٱ]/g, 'ا')
    .replace(/ى/g, 'ي')
    .replace(/ؤ/g, 'و')
    .replace(/ئ/g, 'ي')
    .replace(/ة/g, 'ه')
    .replace(/[٠-٩]/g, (d) => String('٠١٢٣٤٥٦٧٨٩'.indexOf(d)))
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
}

/** استعلام FTS5 آمن: كلمات مطبّعة، كل كلمة بادئة («شاح*»)، بلا عوامل FTS من المستخدم. */
export function ftsQuery(text, { any = false } = {}) {
  const words = normalizeArabic(text)
    .split(' ')
    .filter((w) => w.length >= 2)
    .slice(0, 8);
  if (!words.length) return '';
  return words.map((w) => `"${w.replace(/"/g, '')}"*`).join(any ? ' OR ' : ' ');
}

export function hex(bytes) {
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export function hexToBytes(h) {
  const out = new Uint8Array(h.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.substr(i * 2, 2), 16);
  return out;
}

export function b64urlToBytes(s) {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function bytesToB64(bytes) {
  let s = '';
  const u = new Uint8Array(bytes);
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(s);
}

/** مقارنة بزمن ثابت (للتواقيع). */
export function timingSafeEqual(a, b) {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** يقصّ النص إلى حد أقصى من الأحرف (لحماية التوكنات والقاعدة). */
export const clip = (s, n) => {
  const t = String(s ?? '');
  return t.length > n ? t.slice(0, n) + '…' : t;
};
