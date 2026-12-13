// 📝 نص المنشور: الزبون أحياناً ينسخ شرح المنشور (النص فوق الصورة أو الريلز) ويرسله بدل الرابط.
//   • عند رفع المواد من البرنامج نجلب نص المنشورات المربوطة بالمواد من فيسبوك وإنستغرام (على دفعات صغيرة).
//   • عند وصول رسالة طويلة بلا رابط نقارن كلماتها بنصوص المنشورات، وإن طابقت منشوراً واحداً بوضوح نعرف مادته.

import { makeGraph } from './channels/connect.js';
import { linkKey } from './links.js';
import { normalizeArabic } from './util.js';

const RETRY_MS = 6 * 3600e3; // منشور لم نجد نصه: نحاول بعد 6 ساعات
const STALE_MS = 7 * 864e5; // نص محفوظ: يُحدَّث أسبوعياً (قد يعدّل المحل المنشور)
const FB_PER_RUN = 8; // كل مفتاح فيسبوك قد يكلف 3 طلبات: نبقى بعيدين عن حد الطلبات لكل تشغيل

const STOP = new Set(
  ['هذا', 'هذه', 'هاي', 'هذي', 'على', 'الى', 'إلى', 'في', 'من', 'عن', 'مع', 'كل', 'اللي', 'الذي', 'التي', 'وين', 'شنو', 'ليش', 'عدنا', 'عندنا', 'متوفر', 'متوفره', 'السعر', 'سعر', 'دينار', 'للطلب', 'الطلب', 'خاص', 'التوصيل', 'توصيل', 'جميع', 'المحافظات', 'the', 'and', 'for', 'with']
    .map(normalizeArabic),
);

/** كلمات النص المميزة (بلا تكرار). */
export function words(s) {
  return [...new Set(normalizeArabic(s).split(' ').filter((w) => w.length >= 3 && !STOP.has(w) && !/^\d+$/.test(w)))];
}

/**
 * أفضل منشور يطابق نص الزبون. [rows]: {link_key, caption, pid}.
 * يشترط 5 كلمات مميزة على الأقل يوجد 60% منها في نص المنشور، وألا ينافسه منشور لمادة أخرى بفارق صغير.
 * @returns {{pid: number, key: string, score: number}|null}
 */
export function matchCaption(text, rows) {
  const q = words(text);
  if (q.length < 5) return null;
  const scored = [];
  for (const r of rows) {
    const c = new Set(words(r.caption));
    if (!c.size) continue;
    const hit = q.filter((w) => c.has(w)).length;
    if (hit >= 5) scored.push({ pid: Number(r.pid), key: r.link_key, score: hit / q.length });
  }
  scored.sort((a, b) => b.score - a.score);
  const best = scored[0];
  if (!best || best.score < 0.6) return null;
  const rival = scored.find((s) => s.pid !== best.pid);
  if (rival && best.score - rival.score < 0.15) return null;
  return best;
}

/** يجلب نص المنشورات المربوطة التي لا نعرف نصها بعد. لا يرمي. يعيد عدد ما وُجد. */
export async function refreshCaptions({ store, shopId, graph = 'v21.0', fetchFn = fetch, now = Date.now() }) {
  const missing = await store.captionsToFetch(shopId, now - RETRY_MS, now - STALE_MS, 60);
  if (!missing.length) return 0;
  const g = makeGraph({ graph, fetchFn });
  const fb = [];
  const ig = [];
  for (const c of await store.listChannels(shopId)) {
    if (c.platform !== 'facebook' && c.platform !== 'instagram') continue;
    const ch = await store.channelFor(c.platform, c.external_id);
    if (ch?.token) (c.platform === 'facebook' ? fb : ig).push(ch);
  }
  const got = new Map();
  const tried = [];
  const igKeys = missing.filter((k) => k.startsWith('instagram:'));
  if (igKeys.length && ig.length) {
    for (const ch of ig) {
      const r = await g(`${ch.externalId}/media`, { token: ch.token, query: { fields: 'caption,permalink', limit: 100 } });
      for (const m of r.ok ? r.data?.data ?? [] : []) {
        const k = typeof m?.permalink === 'string' ? linkKey(m.permalink) : null;
        if (k && typeof m.caption === 'string' && m.caption.trim()) got.set(k, m.caption);
      }
    }
    tried.push(...igKeys);
  }
  if (fb.length) {
    for (const k of missing.filter((x) => x.startsWith('facebook:')).slice(0, FB_PER_RUN)) {
      const id = k.slice('facebook:'.length);
      for (const ch of fb) {
        // ريلز/فيديو ← description، صورة ← name، منشور ← message (بمعرّف الصفحة_المنشور)
        let text = null;
        for (const [node, field] of [[id, 'description'], [id, 'name'], [`${ch.externalId}_${id}`, 'message']]) {
          const r = await g(node, { token: ch.token, query: { fields: field } });
          if (r.ok && typeof r.data?.[field] === 'string' && r.data[field].trim()) {
            text = r.data[field];
            break;
          }
        }
        if (text) {
          got.set(k, text);
          break;
        }
      }
      tried.push(k);
    }
  }
  if (tried.length) await store.putCaptions(shopId, tried.map((k) => ({ key: k, caption: got.get(k) ?? '' })), now);
  return tried.filter((k) => got.has(k)).length;
}

/** المادة التي نُسخ نص منشورها في رسالة الزبون، أو null. */
export async function productByCaption(store, shopId, text) {
  if (words(text).length < 5) return null;
  const hit = matchCaption(text, await store.linkedCaptions(shopId));
  if (!hit) return null;
  const product = await store.getProduct(shopId, hit.pid);
  return product ? { key: hit.key, product } : null;
}
