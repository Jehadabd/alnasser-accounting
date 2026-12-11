// 🔒 تشفير أسرار المحلات في القاعدة (رموز ميتا، مفاتيح الذكاء، بوت تيليجرام) بـ AES-GCM.
// المفتاح ENC_KEY سرّ في Cloudflare (wrangler secret put ENC_KEY) — 64 حرفاً hex (32 بايت).
// لو سُرّبت القاعدة وحدها لا تُقرأ الأسرار.

import { b64urlToBytes, bytesToB64, hexToBytes } from './util.js';

const cache = new Map();

async function key(rawKey) {
  const hexKey = String(rawKey ?? '').trim();
  if (!/^[0-9a-f]{64}$/i.test(hexKey || '')) throw new Error('ENC_KEY must be 64 hex chars');
  let k = cache.get(hexKey);
  if (!k) {
    k = await crypto.subtle.importKey('raw', hexToBytes(hexKey), 'AES-GCM', false, ['encrypt', 'decrypt']);
    cache.set(hexKey, k);
  }
  return k;
}

/** نص → «v1.iv.cipher» (base64). */
export async function encryptText(plain, hexKey) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await key(hexKey), new TextEncoder().encode(plain));
  return `v1.${bytesToB64(iv)}.${bytesToB64(ct)}`;
}

export async function decryptText(box, hexKey) {
  const [v, iv, ct] = String(box || '').split('.');
  if (v !== 'v1' || !iv || !ct) throw new Error('bad secret box');
  const b = (s) => b64urlToBytes(s.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''));
  const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: b(iv) }, await key(hexKey), b(ct));
  return new TextDecoder().decode(pt);
}

export const encryptJson = (obj, k) => encryptText(JSON.stringify(obj ?? {}), k);
export async function decryptJson(box, k) {
  if (!box) return {};
  return JSON.parse(await decryptText(box, k));
}
