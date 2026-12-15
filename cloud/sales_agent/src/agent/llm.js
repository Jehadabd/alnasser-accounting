// 🤖 عميل نماذج موحّد بصيغة OpenAI (chat/completions + tools) لكل المزوّدين:
//   Gemini (واجهة Google المتوافقة مع OpenAI)، Groq، OpenRouter، Cloudflare Workers AI — كما في إعدادات البرنامج.
// قائمة النماذج بالأولوية؛ عند حد الطلبات (429) أو عطل (5xx) أو مهلة ننتقل للمفتاح/النموذج التالي.
// إضافة مزوّد جديد = سطر واحد في PROVIDERS.

export const PROVIDERS = {
  gemini: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
  groq: 'https://api.groq.com/openai/v1/chat/completions',
  openrouter: 'https://openrouter.ai/api/v1/chat/completions',
  // DeepInfra: مفتاح صاحب البرنامج للباقات المدفوعة (DEEPINFRA_API_KEY)، أو مفتاح المحل نفسه
  deepinfra: 'https://api.deepinfra.com/v1/openai/chat/completions',
  // Cloudflare Workers AI: لكل مستخدم حسابه؛ المفتاح «معرّف الحساب:التوكن» (32 خانة hex ثم توكن API).
  cloudflare: 'https://api.cloudflare.com/client/v4/accounts/{account}/ai/v1/chat/completions',
};

const CF_KEY = /^([0-9a-f]{32}):(\S{20,})$/i;

/** عنوان الطلب والتوكن لمفتاح مزوّد؛ null إن كان المفتاح بصيغة لا يقبلها المزوّد. */
export function endpointFor(provider, key) {
  const base = PROVIDERS[provider];
  if (!base || !key) return null;
  if (provider !== 'cloudflare') return { url: base, token: key };
  const m = CF_KEY.exec(String(key).trim());
  return m ? { url: base.replace('{account}', m[1].toLowerCase()), token: m[2] } : null;
}

/** retryable: فشل عابر (حد الطلبات، عطل المزوّد، مهلة، انقطاع، نفاد وقت الرسالة) قد ينجح بعد قليل؛
 *  لا يُعاد ما سببه الإعداد (مفتاح مرفوض) أو طلب خاطئ (400). */
export class LlmError extends Error {
  constructor(message, { retryable = false } = {}) {
    super(message);
    this.retryable = retryable;
  }
}

/**
 * @param {{models: {provider: string, model: string}[], keys: {provider: string, key: string}[]}} cfg
 * @param {typeof fetch} fetchFn
 */
/**
 * until: لحظة (ms) يجب أن ينتهي عندها كل شيء (وقت الرسالة كلها: بعد الرد على ميتا لا يبقى للخادم إلا 30 ثانية).
 *   بعدها لا تبدأ محاولة جديدة، وكل محاولة تُقطع عندها؛ والخطأ عابر فيُعاد لاحقاً من الطابور.
 */
/**
 * onUsage({provider, model, usage}): بعد كل رد ناجح (لتسجيل الكلفة الحقيقية). لا يوقف الرد إن فشل.
 */
export function makeLlm(cfg, fetchFn = fetch, { timeoutMs = 25000, until, onUsage } = {}) {
  const attempts = [];
  for (const m of cfg?.models ?? []) {
    if (!PROVIDERS[m.provider]) continue;
    for (const k of cfg?.keys ?? []) {
      if (k.provider !== m.provider) continue;
      const ep = endpointFor(m.provider, k.key);
      if (ep) attempts.push({ ...m, url: ep.url, key: ep.token });
    }
  }

  /**
   * @param {{messages: any[], tools?: any[], toolChoice?: any, maxTokens?: number, temperature?: number, deadlineMs?: number}} req
   *   toolChoice: {type:'function', function:{name}} يُلزم النموذج بأداة واحدة (استخراج منظَّم)
   *   deadlineMs: مهلة كلية لكل المحاولات معاً (لطلب مساعد له بديل، كحَكَم البحث الذي يرجع للبحث بالكلمات)
   * @returns {Promise<{message: any, usage?: any, finish?: string, model: string}>}
   */
  async function chat({ messages, tools, toolChoice, maxTokens = 400, temperature = 0.3, deadlineMs, responseFormat }) {
    if (!attempts.length) throw new LlmError('لا يوجد نموذج ذكاء بمفتاح صالح');
    const end = Math.min(deadlineMs ? Date.now() + deadlineMs : Infinity, until ?? Infinity);
    let last;
    let transient = false;
    for (const a of attempts) {
      const left = end - Date.now();
      if (left <= 0) {
        transient = true;
        last = new LlmError(until && Date.now() >= until ? 'انتهى وقت الرسالة' : `انتهت المهلة (${deadlineMs} ms)`);
        break;
      }
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), Math.min(timeoutMs, left));
      try {
        const body = { model: a.model, messages, max_tokens: maxTokens, temperature };
        if (responseFormat) body.response_format = responseFormat;
        if (tools?.length) {
          body.tools = tools;
          body.tool_choice = toolChoice ?? 'auto';
        }
        const r = await fetchFn(a.url, {
          method: 'POST',
          headers: { 'content-type': 'application/json', authorization: `Bearer ${a.key}` },
          body: JSON.stringify(body),
          signal: ctl.signal,
        });
        if (r.status === 429 || r.status >= 500 || r.status === 401 || r.status === 403) {
          if (r.status === 429 || r.status >= 500) transient = true;
          last = new LlmError(`${a.provider}/${a.model}: HTTP ${r.status}`);
          continue;
        }
        const j = await r.json();
        if (!r.ok) {
          last = new LlmError(`${a.provider}/${a.model}: ${JSON.stringify(j).slice(0, 200)}`);
          continue;
        }
        const message = j?.choices?.[0]?.message;
        // نماذج التفكير قد تضع تفكيرها في المحتوى، أو تستهلك الحد كله فيه فتعيد محتوى فارغاً بلا أدوات
        if (message && typeof message.content === 'string') message.content = message.content.replace(/<think>[\s\S]*?(?:<\/think>|$)/gi, '').trim();
        if (!message || (!message.tool_calls?.length && !String(message.content ?? '').trim() && !toolChoice)) {
          transient = true;
          last = new LlmError(`${a.provider}/${a.model}: رد فارغ`);
          continue;
        }
        if (onUsage) {
          try {
            await onUsage({ provider: a.provider, model: a.model, usage: j.usage });
          } catch {}
        }
        return { message, usage: j.usage, finish: j?.choices?.[0]?.finish_reason, model: `${a.provider}/${a.model}` };
      } catch (e) {
        // مهلة (abort) أو انقطاع شبكة أو رد ليس JSON: عابر
        transient = true;
        last = e;
      } finally {
        clearTimeout(timer);
      }
    }
    const err = new LlmError(last?.message ?? 'فشلت كل النماذج', { retryable: transient });
    throw err;
  }

  return { chat, available: attempts.length > 0 };
}
