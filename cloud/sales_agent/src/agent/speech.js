// 🎙️ الصوت في الباقات المدفوعة:
//   • سماع البصمة: Whisper large-v3 على DeepInfra (مفتاح صاحب البرنامج) — أرخص بكثير من نموذج دردشة.
//   • الرد ببصمة (VIP): ElevenLabs بصوت بشري. الملف يُحفظ مؤقتاً ساعة ويُرسل رابطه لماسنجر/إنستغرام/واتساب.
//
// الأسرار: DEEPINFRA_API_KEY، ELEVENLABS_API_KEY. متغيرات اختيارية: ELEVENLABS_VOICE_ID، ELEVENLABS_MODEL،
// ELEVENLABS_USD_PER_1K (سعر 1000 حرف لتسجيل المصروف)، WHISPER_MODEL.

import { DEFAULT_MODELS, WHISPER_USD_PER_MIN } from '../plans.js';
import { audioMime } from './voice.js';

const EXT = { 'audio/ogg': 'ogg', 'audio/mp3': 'mp3', 'audio/wav': 'wav', 'audio/webm': 'webm', 'audio/aac': 'aac', 'audio/m4a': 'm4a' };

function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/**
 * بصمة → نص عبر DeepInfra Whisper. {text, seconds, usd} أو {error}. لا يرمي.
 * @param {{type:string, b64:string}} audio
 */
export async function whisper(audio, { key, model, fetchFn = fetch, url = '', timeoutMs = 25000 }) {
  if (!key) return { error: 'مفتاح DeepInfra غير مضبوط' };
  const mime = audioMime(audio.type, url);
  const form = new FormData();
  form.append('file', new Blob([b64ToBytes(audio.b64)], { type: mime }), `voice.${EXT[mime] ?? 'm4a'}`);
  form.append('model', model || DEFAULT_MODELS.whisper);
  form.append('language', 'ar');
  form.append('response_format', 'verbose_json');
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    const r = await fetchFn('https://api.deepinfra.com/v1/openai/audio/transcriptions', {
      method: 'POST',
      headers: { authorization: `Bearer ${key}` },
      body: form,
      signal: ctl.signal,
    });
    const j = await r.json().catch(() => null);
    if (!r.ok) return { error: `Whisper: HTTP ${r.status}` };
    const text = String(j?.text ?? '').replace(/\s+/g, ' ').trim();
    const seconds = Math.max(1, Math.ceil(Number(j?.duration) || audio.b64.length * 0.75 / 4000)); // بلا مدة: ~32kbps
    if (!text) return { error: 'لا كلام مفهوم في البصمة', seconds, usd: (seconds / 60) * WHISPER_USD_PER_MIN };
    return { text: text.slice(0, 1500), seconds, usd: (seconds / 60) * WHISPER_USD_PER_MIN };
  } catch (e) {
    return { error: e?.name === 'AbortError' ? 'انتهت المهلة' : String(e?.message ?? e).slice(0, 100) };
  } finally {
    clearTimeout(timer);
  }
}

/** نص الرد كما يُنطق: بلا روابط ولا رموز تعبيرية ولا تنسيق. */
export function speakable(text) {
  return String(text ?? '')
    .replace(/https?:\/\/\S+/g, ' ')
    .replace(/[*_#>`~|]/g, ' ')
    .replace(/\p{Extended_Pictographic}/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 900);
}

/**
 * نص → بصمة mp3 عبر ElevenLabs. {b64, type, chars, usd} أو {error}. لا يرمي.
 */
export async function elevenTts(text, env, { fetchFn = fetch, timeoutMs = 20000 } = {}) {
  const key = String(env?.ELEVENLABS_API_KEY ?? '').trim();
  if (!key) return { error: 'مفتاح ElevenLabs غير مضبوط' };
  const say = speakable(text);
  if (!say) return { error: 'لا نص يُقرأ' };
  const voice = env?.ELEVENLABS_VOICE_ID || 'pNInz6obpgDQGcFmaJgB'; // يُغيَّر من أسرار الخادم لصوت عربي تختاره
  const model = env?.ELEVENLABS_MODEL || 'eleven_flash_v2_5';
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    const r = await fetchFn(`https://api.elevenlabs.io/v1/text-to-speech/${encodeURIComponent(voice)}?output_format=mp3_44100_64`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'xi-api-key': key, accept: 'audio/mpeg' },
      body: JSON.stringify({ text: say, model_id: model, language_code: 'ar' }),
      signal: ctl.signal,
    });
    if (!r.ok) return { error: `ElevenLabs: HTTP ${r.status}` };
    const buf = new Uint8Array(await r.arrayBuffer());
    if (!buf.byteLength) return { error: 'ملف صوت فارغ' };
    let bin = '';
    for (let i = 0; i < buf.length; i += 0x8000) bin += String.fromCharCode(...buf.subarray(i, i + 0x8000));
    const per1k = Number(env?.ELEVENLABS_USD_PER_1K ?? 0.1) || 0.1;
    return { b64: btoa(bin), type: 'audio/mpeg', chars: say.length, usd: (say.length / 1000) * per1k };
  } catch (e) {
    return { error: e?.name === 'AbortError' ? 'انتهت المهلة' : String(e?.message ?? e).slice(0, 100) };
  } finally {
    clearTimeout(timer);
  }
}
