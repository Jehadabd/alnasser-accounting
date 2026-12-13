// 🎤 البصمة الصوتية: تُحمَّل من ميتا وتُحوَّل إلى نص بنموذج Gemini (بمفتاح المحل نفسه)،
// ثم تُعامل كرسالة مكتوبة تبدأ بـ «[بصمة صوتية]». إن فشل التحويل تُحوَّل المحادثة لإنسان.
// Gemini يقبل: ogg/opus (واتساب)، m4a/aac/mp4 (ماسنجر وإنستغرام)، mp3، wav، webm. الكلفة ≈ 32 توكن لكل ثانية.

export const VOICE_TAG = '[بصمة صوتية]';
const FALLBACK_MODELS = ['gemini-2.5-flash', 'gemini-2.0-flash'];
const MAX_TRIES = 4;

const PROMPT =
  'هذه بصمة صوتية من زبون يراسل محلاً تجارياً في العراق. اكتب ما يقوله المتحدث حرفياً بنفس لهجته وكلماته، بالحروف العربية، ' +
  'وأسماء المواد والماركات كما نطقها. لا تترجم ولا تشرح ولا تضف شيئاً. إن لم يكن فيها كلام مفهوم فاكتب فقط: [لا كلام]';

/** نوع الملف كما يقبله Gemini. */
export function audioMime(type, url = '') {
  const t = String(type || '').toLowerCase();
  if (/ogg|opus/.test(t)) return 'audio/ogg';
  if (/mpeg|mp3/.test(t)) return 'audio/mp3';
  if (/wav/.test(t)) return 'audio/wav';
  if (/webm/.test(t)) return 'audio/webm';
  if (/aac/.test(t)) return 'audio/aac';
  if (/mp4|m4a/.test(t)) return 'audio/m4a';
  const u = String(url).toLowerCase();
  if (/\.ogg|\.opus/.test(u)) return 'audio/ogg';
  if (/\.mp3/.test(u)) return 'audio/mp3';
  if (/\.wav/.test(u)) return 'audio/wav';
  if (/\.aac/.test(u)) return 'audio/aac';
  return 'audio/m4a'; // بصمات ماسنجر وإنستغرام: audioclip-...mp4
}

/** نماذج Gemini المضبوطة في البرنامج أولاً، ثم نموذجان احتياطيان. */
export function voiceAttempts(ai) {
  const keys = (ai?.keys ?? []).filter((k) => k?.provider === 'gemini' && k.key).map((k) => k.key);
  const models = [...new Set([...(ai?.models ?? []).filter((m) => m?.provider === 'gemini' && /^gemini-/.test(m.model)).map((m) => m.model), ...FALLBACK_MODELS])];
  const out = [];
  for (const model of models) for (const key of keys) out.push({ model, key });
  return out.slice(0, MAX_TRIES);
}

/**
 * يحوّل البصمة إلى نص. يعيد {text} أو {error}. لا يرمي.
 * @param {{type: string, b64: string}} audio
 */
export async function transcribe(audio, ai, { fetchFn = fetch, url = '', timeoutMs = 25000 } = {}) {
  const attempts = voiceAttempts(ai);
  if (!attempts.length) return { error: 'لا يوجد مفتاح Gemini لسماع البصمة' };
  const mime = audioMime(audio.type, url);
  let last = 'تعذّر سماع البصمة';
  for (const a of attempts) {
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), timeoutMs);
    try {
      const r = await fetchFn(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(a.model)}:generateContent`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-goog-api-key': a.key },
        body: JSON.stringify({
          contents: [{ role: 'user', parts: [{ text: PROMPT }, { inline_data: { mime_type: mime, data: audio.b64 } }] }],
          generationConfig: { temperature: 0, maxOutputTokens: 600 },
        }),
        signal: ctl.signal,
      });
      const j = await r.json().catch(() => null);
      if (!r.ok) {
        last = `Gemini ${a.model}: HTTP ${r.status}`;
        continue;
      }
      const text = (j?.candidates?.[0]?.content?.parts ?? []).map((p) => p?.text ?? '').join(' ').replace(/\s+/g, ' ').trim();
      if (!text) {
        last = 'رد فارغ';
        continue;
      }
      if (/^\[?لا كلام\]?$/.test(text)) return { error: 'لا كلام مفهوم في البصمة' };
      return { text: text.slice(0, 1500), model: a.model };
    } catch (e) {
      last = e?.name === 'AbortError' ? 'انتهت المهلة' : String(e?.message ?? e).slice(0, 100);
    } finally {
      clearTimeout(timer);
    }
  }
  return { error: last };
}
