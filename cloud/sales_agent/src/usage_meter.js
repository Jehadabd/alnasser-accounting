// 📏 قياس استهلاك النماذج لكل المحلات (حتى بمفاتيح المحل): توكنز الإدخال، منها من الكاش، والإخراج،
//    وعدد الاستدعاءات في كل رد. أرقام فقط: لا يُحفظ أي نص من المحادثة.
//
// • أثناء الرد يجمع العدّاد في الذاكرة (لا كتابة في القاعدة مع كل استدعاء فلا يتأخر الرد).
// • flush() يكتب مرة واحدة: صف لكل (يوم، محل، بند، نموذج) + صف الردود لليوم.
// • الكاش: كل مزوّد يسمّيه باسم؛ إن لم يذكره المزوّد أصلاً لا نفترض صفراً (cache_known).

/** usage من أي مزوّد → أرقام موحّدة. */
export function normalizeUsage(usage) {
  const u = usage ?? {};
  const prompt = num(u.prompt_tokens ?? u.input_tokens);
  const completion = num(u.completion_tokens ?? u.output_tokens);
  // OpenAI/DeepInfra/Groq: prompt_tokens_details.cached_tokens — DeepSeek: prompt_cache_hit_tokens
  const raw = u.prompt_tokens_details?.cached_tokens ?? u.prompt_cache_hit_tokens ?? u.cached_tokens ?? u.input_tokens_details?.cached_tokens;
  const cacheKnown = raw != null;
  return { prompt, cached: Math.min(prompt, num(raw)), completion, cacheKnown };
}

const num = (v) => (Number.isFinite(Number(v)) && Number(v) > 0 ? Math.round(Number(v)) : 0);

/** اليوم بتوقيت UTC (مثل جدول spend). */
export const dayOf = (now = Date.now()) => new Date(now).toISOString().slice(0, 10);

export class UsageMeter {
  /** @param {{store: object, shopId: string, item: string}} p */
  constructor({ store, shopId, item }) {
    this.store = store;
    this.shopId = shopId;
    this.item = item;
    this._rows = new Map(); // model → مجاميع لم تُكتب بعد
    this._reply = null; // مجاميع الرد الجاري
  }

  /** يُستدعى بعد كل رد ناجح من النموذج. */
  add(model, usage) {
    const n = normalizeUsage(usage);
    const key = String(model ?? '?').slice(0, 120);
    const r = this._rows.get(key) ?? { calls: 0, prompt: 0, cached: 0, completion: 0, cacheKnown: 0 };
    r.calls++;
    r.prompt += n.prompt;
    r.cached += n.cached;
    r.completion += n.completion;
    if (n.cacheKnown) r.cacheKnown++;
    this._rows.set(key, r);
    if (this._reply) {
      this._reply.calls++;
      this._reply.prompt += n.prompt;
      this._reply.cached += n.cached;
      this._reply.completion += n.completion;
    }
  }

  /** بداية رد على الزبون: استدعاءات ما بعدها تُحسب لهذا الرد. */
  startReply() {
    this._reply = { calls: 0, prompt: 0, cached: 0, completion: 0 };
  }

  /** نهاية الرد: يحفظه كرد مكتمل (الفاشل لا يُحسب رداً، واستدعاءاته تبقى في مجاميع النماذج). */
  endReply() {
    const r = this._reply;
    this._reply = null;
    if (!r?.calls) return;
    const d = this._done ?? { replies: 0, calls: 0, prompt: 0, cached: 0, completion: 0, maxCalls: 0, maxPrompt: 0 };
    d.replies++;
    d.calls += r.calls;
    d.prompt += r.prompt;
    d.cached += r.cached;
    d.completion += r.completion;
    d.maxCalls = Math.max(d.maxCalls, r.calls);
    d.maxPrompt = Math.max(d.maxPrompt, r.prompt);
    this._done = d;
  }

  /** يكتب ما تجمّع مرة واحدة. لا يرمي أبداً: القياس لا يوقف الرد. */
  async flush(now = Date.now()) {
    const rows = [...this._rows.entries()];
    const reply = this._done;
    this._rows.clear();
    this._done = null;
    if (!rows.length && !reply) return;
    try {
      await this.store.addLlmUsage(this.shopId, dayOf(now), this.item, rows, reply);
    } catch {}
  }
}
