// 📏 تقرير قياس التوكنز لأداة الأدمن: من صفوف llm_usage و reply_usage إلى أرقام تُقرأ.
//    دالة نقية: لا قاعدة ولا شبكة، فتُختبر وحدها.
//
// «كلفة تقديرية» = لو مرّت هذه التوكنز على نموذج الباقات المدفوعة (DeepInfra) بأسعاره المسجّلة،
// بما فيها سعر الكاش. لمحل بمفاتيحه الخاصة هي تقدير للمقارنة فقط، لا مالاً دُفع.

import { DEFAULT_MODELS, llmCostUsd } from './plans.js';

const ITEMS = Object.freeze({ chat: 'ردود الزبائن', comment: 'التعليقات', photo: 'الصور', other: 'وصف المواد' });

const n = (v) => Number(v) || 0;
const per = (a, b) => (b ? Math.round(a / b) : 0);
const pct = (a, b) => (b ? Math.round((a / b) * 1000) / 10 : null);
const usd = (v) => Math.round(v * 1e6) / 1e6;

/** كلفة تقديرية بالدولار لمجموع توكنز على نموذج الباقات. */
export function estimateUsd({ prompt, cached, completion }, model = DEFAULT_MODELS.text) {
  return llmCostUsd(model, { prompt_tokens: n(prompt), prompt_tokens_details: { cached_tokens: n(cached) }, completion_tokens: n(completion) });
}

function sum(rows) {
  const t = { calls: 0, prompt: 0, cached: 0, completion: 0, cacheKnown: 0 };
  for (const r of rows) {
    t.calls += n(r.calls);
    t.prompt += n(r.prompt);
    t.cached += n(r.cached);
    t.completion += n(r.completion);
    t.cacheKnown += n(r.cache_known);
  }
  return t;
}

/** مجاميع + نسبة الكاش. cacheRate = null إن لم يذكر أي مزوّد الكاش (لا نعرف، لا صفر). */
function view(t) {
  return {
    calls: t.calls,
    prompt: t.prompt,
    cached: t.cached,
    completion: t.completion,
    cacheRate: t.cacheKnown ? pct(t.cached, t.prompt) : null,
    cacheReported: pct(t.cacheKnown, t.calls),
    estUsd: usd(estimateUsd(t)),
  };
}

function replyView(r) {
  const replies = n(r?.replies);
  const t = { prompt: n(r?.prompt), cached: n(r?.cached), completion: n(r?.completion) };
  return {
    replies,
    callsPerReply: replies ? Math.round((n(r?.calls) / replies) * 10) / 10 : 0,
    promptPerReply: per(t.prompt, replies),
    completionPerReply: per(t.completion, replies),
    cacheRate: pct(t.cached, t.prompt),
    maxCalls: n(r?.max_calls),
    maxPrompt: n(r?.max_prompt),
    estUsdPerReply: replies ? usd(estimateUsd(t) / replies) : 0,
  };
}

function group(rows, key) {
  const m = new Map();
  for (const r of rows) m.set(key(r), [...(m.get(key(r)) ?? []), r]);
  return m;
}

/**
 * @param {{models: object[], replies: object[]}} data من store.llmUsageBetween
 * @param {Map<string,string>|object} names اسم كل محل
 */
export function tokenReport(data, names = {}) {
  const models = data?.models ?? [];
  const replies = data?.replies ?? [];
  const nameOf = (id) => (names instanceof Map ? names.get(id) : names[id]) ?? '';
  const allReplies = replies.reduce((a, r) => {
    for (const k of ['replies', 'calls', 'prompt', 'cached', 'completion']) a[k] += n(r[k]);
    a.max_calls = Math.max(a.max_calls, n(r.max_calls));
    a.max_prompt = Math.max(a.max_prompt, n(r.max_prompt));
    return a;
  }, { replies: 0, calls: 0, prompt: 0, cached: 0, completion: 0, max_calls: 0, max_prompt: 0 });

  const byShopReplies = new Map(replies.map((r) => [r.shop_id, r]));
  const shops = [...group(models, (r) => r.shop_id).entries()].map(([id, rows]) => ({
    id,
    name: nameOf(id),
    ...view(sum(rows)),
    reply: replyView(byShopReplies.get(id)),
  }));

  return {
    estModel: DEFAULT_MODELS.text,
    total: view(sum(models)),
    reply: replyView(allReplies),
    items: [...group(models, (r) => r.item).entries()].map(([item, rows]) => ({ item, label: ITEMS[item] ?? item, ...view(sum(rows)) }))
      .sort((a, b) => b.prompt - a.prompt),
    models: [...group(models, (r) => r.model).entries()].map(([model, rows]) => ({ model, ...view(sum(rows)) }))
      .sort((a, b) => b.prompt - a.prompt),
    shops: shops.sort((a, b) => b.prompt - a.prompt),
  };
}
