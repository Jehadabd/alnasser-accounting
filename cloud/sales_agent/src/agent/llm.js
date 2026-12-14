// 🤖 عميل نماذج موحّد بصيغة OpenAI (chat/completions + tools) لكل المزوّدين:
//   Gemini (واجهة Google المتوافقة مع OpenAI)، Groq، OpenRouter — كما في إعدادات البرنامج.
// قائمة النماذج بالأولوية؛ عند حد الطلبات (429) أو عطل (5xx) أو مهلة ننتقل للمفتاح/النموذج التالي.
// إضافة مزوّد جديد = سطر واحد في PROVIDERS.

export const PROVIDERS = {
  gemini: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
  groq: 'https://api.groq.com/openai/v1/chat/completions',
  openrouter: 'https://openrouter.ai/api/v1/chat/completions',
};

export class LlmError extends Error {}

/**
 * @param {{models: {provider: string, model: string}[], keys: {provider: string, key: string}[]}} cfg
 * @param {typeof fetch} fetchFn
 */
export function makeLlm(cfg, fetchFn = fetch, { timeoutMs = 25000 } = {}) {
  const attempts = [];
  for (const m of cfg?.models ?? []) {
    if (!PROVIDERS[m.provider]) continue;
    for (const k of cfg?.keys ?? []) if (k.provider === m.provider && k.key) attempts.push({ ...m, key: k.key });
  }

  /**
   * @param {{messages: any[], tools?: any[], toolChoice?: any, maxTokens?: number, temperature?: number, deadlineMs?: number}} req
   *   toolChoice: {type:'function', function:{name}} يُلزم النموذج بأداة واحدة (استخراج منظَّم)
   *   deadlineMs: مهلة كلية لكل المحاولات معاً (لطلب مساعد له بديل، كحَكَم البحث الذي يرجع للبحث بالكلمات)
   * @returns {Promise<{message: any, usage?: any, finish?: string, model: string}>}
   */
  async function chat({ messages, tools, toolChoice, maxTokens = 400, temperature = 0.3, deadlineMs }) {
    if (!attempts.length) throw new LlmError('لا يوجد نموذج ذكاء بمفتاح صالح');
    const end = deadlineMs ? Date.now() + deadlineMs : Infinity;
    let last;
    for (const a of attempts) {
      const left = end - Date.now();
      if (left <= 0) {
        last = new LlmError(`انتهت المهلة (${deadlineMs} ms)`);
        break;
      }
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), Math.min(timeoutMs, left));
      try {
        const body = { model: a.model, messages, max_tokens: maxTokens, temperature };
        if (tools?.length) {
          body.tools = tools;
          body.tool_choice = toolChoice ?? 'auto';
        }
        const r = await fetchFn(PROVIDERS[a.provider], {
          method: 'POST',
          headers: { 'content-type': 'application/json', authorization: `Bearer ${a.key}` },
          body: JSON.stringify(body),
          signal: ctl.signal,
        });
        if (r.status === 429 || r.status >= 500 || r.status === 401 || r.status === 403) {
          last = new LlmError(`${a.provider}/${a.model}: HTTP ${r.status}`);
          continue;
        }
        const j = await r.json();
        if (!r.ok) {
          last = new LlmError(`${a.provider}/${a.model}: ${JSON.stringify(j).slice(0, 200)}`);
          continue;
        }
        const message = j?.choices?.[0]?.message;
        if (!message) {
          last = new LlmError(`${a.provider}/${a.model}: رد فارغ`);
          continue;
        }
        return { message, usage: j.usage, finish: j?.choices?.[0]?.finish_reason, model: `${a.provider}/${a.model}` };
      } catch (e) {
        last = e;
      } finally {
        clearTimeout(timer);
      }
    }
    throw last ?? new LlmError('فشلت كل النماذج');
  }

  return { chat, available: attempts.length > 0 };
}
