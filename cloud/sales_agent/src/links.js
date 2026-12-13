// 🔗 روابط المنشورات → مفتاح ثابت للمطابقة («المنصة:المعرّف»).
// المطابقة بالمعرّف لا بالنص الكامل: الرابط نفسه يأتي بمعاملات مختلفة (?igsh= ، ?is_from_webapp=)
// أو مختصراً (vm.tiktok.com ، fb.watch) — المختصر يُفك بطلب واحد يتبع التحويل.

const URL_RE = /https?:\/\/[^\s<>"']+/gi;

/** كل الروابط في نص. */
export function extractUrls(text) {
  return [...String(text ?? '').matchAll(URL_RE)].map((m) => m[0].replace(/[).,،؛!?]+$/, ''));
}

/** مفتاح من رابط كامل (بلا شبكة). null إن لم يُعرف. */
export function linkKey(raw) {
  let u;
  try {
    u = new URL(raw);
  } catch {
    return null;
  }
  const host = u.hostname.replace(/^(www|m|mobile|web)\./, '').toLowerCase();
  const path = u.pathname;
  let m;
  // رابط فيسبوك الخارجي (l.facebook.com/l.php?u=...) يلف الرابط الحقيقي
  if ((host === 'l.facebook.com' || host === 'lm.facebook.com') && u.searchParams.get('u')) return linkKey(u.searchParams.get('u'));
  if (host.endsWith('tiktok.com')) {
    if ((m = /\/(?:video|photo)\/(\d{8,})/.exec(path))) return `tiktok:${m[1]}`;
    if ((m = /^\/v\/(\d{8,})/.exec(path))) return `tiktok:${m[1]}`;
    return null;
  }
  if (host === 'instagram.com' || host === 'instagr.am') {
    if ((m = /^\/(?:[^/]+\/)?(?:p|reel|reels|tv)\/([A-Za-z0-9_-]{5,})/.exec(path))) return `instagram:${m[1]}`;
    return null;
  }
  if (host === 'facebook.com' || host === 'fb.com') {
    if ((m = /\/(?:videos|reel|posts|permalink)\/(?:[^/]*\/)?(\d{6,})/.exec(path))) return `facebook:${m[1]}`;
    const q = u.searchParams;
    for (const k of ['v', 'story_fbid', 'fbid']) if (/^\d{6,}$/.test(q.get(k) || '')) return `facebook:${q.get(k)}`;
    if ((m = /\/share\/[rvp]\/([A-Za-z0-9]+)/.exec(path))) return `facebookshare:${m[1]}`;
    return null;
  }
  return null;
}

/** رمز pfbid في روابط منشورات فيسبوك الحديثة (لا معرّف رقمي فيها). */
export function pfbid(url) {
  const m = /pfbid[0-9A-Za-z]{10,}/.exec(String(url ?? ''));
  return m ? m[0] : null;
}

/** مفتاح الرابط مع منشورات pfbid (facebookpfbid:...) التي لا يعرفها linkKey. */
function keyOf(url) {
  const k = linkKey(url);
  if (k) return k;
  let host = '';
  try {
    host = new URL(url).hostname.toLowerCase();
  } catch {}
  const pf = /(^|\.)facebook\.com$/.test(host) ? pfbid(url) : null;
  return pf ? `facebookpfbid:${pf}` : null;
}

const final = (k) => !!k && !k.startsWith('facebookshare:');

// نتبع التحويل داخل هذه المواقع فقط: لا نطلب موقعاً غريباً يضعه أحد في رابط
const FOLLOW_HOSTS = /(^|\.)(facebook\.com|fb\.com|fb\.watch|tiktok\.com|instagram\.com)$/i;
const MAX_HTML = 300_000;
const BROWSER_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';

/** og:url أو canonical من صفحة HTML (أول 300 ألف حرف فقط). */
function pageUrl(html) {
  const h = String(html ?? '').slice(0, MAX_HTML);
  const m =
    /<meta[^>]+property=["']og:url["'][^>]+content=["']([^"']+)["']/i.exec(h) ??
    /<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:url["']/i.exec(h) ??
    /<link[^>]+rel=["']canonical["'][^>]+href=["']([^"']+)["']/i.exec(h);
  return m ? m[1].replace(/&amp;/g, '&') : null;
}

/** خطوة واحدة: HEAD ثم GET (بعض المواقع ترفض HEAD) → الرابط التالي، أو null. */
async function nextHop(url, fetchFn) {
  for (const method of ['HEAD', 'GET']) {
    let r;
    try {
      r = await fetchFn(url, { method, redirect: 'manual', headers: { 'user-agent': BROWSER_UA, accept: 'text/html' } });
    } catch {
      return null;
    }
    const loc = r.headers.get('location');
    if (loc) return new URL(loc, url).toString();
    if (method === 'GET' && r.ok && /html/i.test(r.headers.get('content-type') || '')) {
      const p = pageUrl(await r.text().catch(() => ''));
      return p ? new URL(p, url).toString() : null;
    }
  }
  return null;
}

/**
 * يفك رابط المشاركة أو المختصر (حتى 4 خطوات، داخل مواقع المنصات فقط) إلى رابط المنشور ومفتاحه.
 * يعيد {key, url}: key قد يبقى facebookshare:... إن تعذّر الفك، وurl آخر رابط وصلنا إليه.
 */
export async function resolveLink(raw, fetchFn = fetch) {
  let url = raw;
  try {
    const w = new URL(raw);
    if (/^l[m]?\.facebook\.com$/i.test(w.hostname) && w.searchParams.get('u')) url = w.searchParams.get('u');
  } catch {
    return { key: null, url: raw };
  }
  const direct = keyOf(url);
  if (final(direct)) return { key: direct, url };
  for (let i = 0; i < 4; i++) {
    let host;
    try {
      host = new URL(url).hostname;
    } catch {
      break;
    }
    if (!FOLLOW_HOSTS.test(host) || !(SHORT_HOSTS.test(host) || keyOf(url)?.startsWith('facebookshare:') || i > 0)) break;
    const next = await nextHop(url, fetchFn);
    if (!next || next === url) break;
    let nh;
    try {
      nh = new URL(next).hostname;
    } catch {
      break;
    }
    if (!FOLLOW_HOSTS.test(nh)) break;
    url = next;
    const k = keyOf(url);
    if (final(k)) return { key: k, url };
  }
  return { key: direct, url: final(keyOf(url)) ? url : raw };
}

const SHORT_HOSTS = /^(vm|vt)\.tiktok\.com$|^(www\.)?tiktok\.com$|^fb\.watch$|^(www\.)?facebook\.com$/i;

/** المفتاح وحده (للاستعمال القديم). */
export async function resolveLinkKey(raw, fetchFn = fetch) {
  return (await resolveLink(raw, fetchFn)).key;
}
