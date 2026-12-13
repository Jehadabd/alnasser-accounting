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

const SHORT_HOSTS = /^(vm|vt)\.tiktok\.com$|^(www\.)?tiktok\.com$|^fb\.watch$|^(www\.)?facebook\.com$/i;

/** يفك الرابط المختصر (حتى 3 تحويلات) ثم يستخرج المفتاح. [fetchFn] قابلة للاستبدال في الاختبار. */
export async function resolveLinkKey(raw, fetchFn = fetch) {
  const direct = linkKey(raw);
  if (direct && !direct.startsWith('facebookshare:')) return direct;
  let url = raw;
  try {
    const w = new URL(raw);
    if (/^l[m]?\.facebook\.com$/i.test(w.hostname) && w.searchParams.get('u')) url = w.searchParams.get('u');
  } catch {}
  for (let i = 0; i < 3; i++) {
    let host;
    try {
      host = new URL(url).hostname;
    } catch {
      return direct;
    }
    if (!SHORT_HOSTS.test(host)) break;
    try {
      const r = await fetchFn(url, { method: 'HEAD', redirect: 'manual' });
      const loc = r.headers.get('location');
      if (!loc) break;
      url = new URL(loc, url).toString();
      const k = linkKey(url);
      if (k && !k.startsWith('facebookshare:')) return k;
    } catch {
      break;
    }
  }
  return direct;
}
