// 🔐 هوية المحل = ترخيص «الناصر» الموقَّع (Ed25519) نفسه: لا حسابات ولا كلمات مرور جديدة.
// الترخيص «محتوى.توقيع» (base64url)، والتوقيع على نص المحتوى (كما في license_token.dart).
// يُقبل فقط: حساب مالك، أو حساب فتح له الأدمن «الذكاء» أو «المزامنة»، أو ترخيص مزامنة كاملة.

import { HttpError, b64urlToBytes, hexToBytes } from './util.js';

const keyCache = new Map();

async function publicKey(hexKey) {
  let k = keyCache.get(hexKey);
  if (!k) {
    k = await crypto.subtle.importKey('raw', hexToBytes(hexKey), { name: 'Ed25519' }, false, ['verify']);
    keyCache.set(hexKey, k);
  }
  return k;
}

/** يتحقق من الترخيص ويعيد محتواه، أو null إن كان التوقيع/الشكل غير صالح. */
export async function verifyLicense(token, publicKeyHex) {
  if (typeof token !== 'string') return null;
  const parts = token.trim().split('.');
  if (parts.length !== 2 || !parts[0] || !parts[1]) return null;
  try {
    const ok = await crypto.subtle.verify(
      { name: 'Ed25519' },
      await publicKey(publicKeyHex),
      b64urlToBytes(parts[1]),
      new TextEncoder().encode(parts[0]),
    );
    if (!ok) return null;
    return JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[0])));
  } catch {
    return null;
  }
}

/** نهاية الترخيص مع المهلة بالميلي ثانية، أو 0 إن كان بلا انتهاء. */
export function licenseUntil(p) {
  const n = Number(p?.grc ?? p?.exp ?? 0);
  return Number.isFinite(n) && n > 0 ? n : 0;
}

/** هل انتهى ترخيص المحل المحفوظ على الخادم؟ null = لم يُعرف بعد (لم يفتح البرنامج منذ التحديث). */
export function shopLicenseExpired(shop, now = Date.now()) {
  const u = Number(shop?.licenseUntil ?? 0);
  return u > 0 && now > u;
}

/** هل يحق لهذا الترخيص استعمال الموظف الذكي؟ */
export function licenseAllows(p, now = Date.now()) {
  if (!p || typeof p !== 'object') return { ok: false, why: 'ترخيص غير صالح' };
  if (p.typ) return { ok: false, why: 'ليس ترخيص محل' }; // تذكرة أدمن (agent_admin) لا تصلح هوية محل
  if (p.app && p.app !== 'alnasser') return { ok: false, why: 'الترخيص لبرنامج آخر' };
  if (!p.lic) return { ok: false, why: 'ترخيص بلا حساب' };
  const until = Number(p.grc ?? p.exp ?? 0);
  if (until && now > until) return { ok: false, why: 'انتهى الترخيص' };
  const own = p.own === 1 || p.own === true;
  const unl = Array.isArray(p.unl) ? p.unl.map(String) : [];
  if (own || unl.includes('ai') || unl.includes('sync') || p.mode === 'full_sync') return { ok: true };
  return { ok: false, why: 'الميزة متاحة لمن فُتح له «الذكاء الاصطناعي» أو «المزامنة»' };
}

/** من رأس الطلب «Authorization: License <token>» إلى معرّف المحل. */
export async function authenticateShop(request, env) {
  const h = request.headers.get('authorization') || '';
  const m = /^License\s+(.+)$/i.exec(h);
  if (!m) throw new HttpError(401, 'يلزم ترخيص البرنامج', 'no_license');
  const payload = await verifyLicense(m[1], env.LICENSE_PUBLIC_KEY_HEX);
  if (!payload) throw new HttpError(401, 'توقيع الترخيص غير صالح', 'bad_license');
  const allow = licenseAllows(payload);
  if (!allow.ok) throw new HttpError(403, allow.why, 'not_allowed');
  return { shopId: String(payload.lic), payload };
}

/**
 * أي ترخيص محل صالح للبرنامج وغير منتهٍ (لا يُشترط فتح ميزة): لمسارات لكل النسخ المرخّصة
 * (مساعد الناصر، التوصيل) لا تفتح بقية واجهة المحل.
 */
export function anyLicenseAllows(p, now = Date.now()) {
  if (!p || typeof p !== 'object') return false;
  if (p.typ) return false; // تذكرة أدمن ليست محلاً
  if (p.app && p.app !== 'alnasser') return false;
  if (!p.lic) return false;
  const until = Number(p.grc ?? p.exp ?? 0);
  return !(until && now > until);
}

/** «Authorization: License <token>» ← رقم الترخيص، لأي نسخة مرخّصة غير منتهية. */
export async function authenticateLicensed(request, env) {
  const m = /^License\s+(.+)$/i.exec(request.headers.get('authorization') || '');
  if (!m) throw new HttpError(401, 'يلزم ترخيص البرنامج', 'no_license');
  const p = await verifyLicense(m[1], env.LICENSE_PUBLIC_KEY_HEX);
  if (!p) throw new HttpError(401, 'توقيع الترخيص غير صالح', 'bad_license');
  if (!anyLicenseAllows(p)) throw new HttpError(403, 'الترخيص غير صالح أو منتهٍ', 'not_allowed');
  return String(p.lic);
}
