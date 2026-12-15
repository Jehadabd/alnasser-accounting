import { makeD1 } from './d1shim.js';
import { Store } from '../src/store.js';

export const ENC_KEY = 'a'.repeat(64);

export function freshStore() {
  const db = makeD1();
  return { db, store: new Store(db, ENC_KEY) };
}

const b64url = (b) => Buffer.from(b).toString('base64url');

/** زوج مفاتيح Ed25519 ومصنع تراخيص موقَّعة مثل سيرفر الترخيص. */
export async function licenseKit() {
  const kp = await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const pubHex = Buffer.from(await crypto.subtle.exportKey('raw', kp.publicKey)).toString('hex');
  async function sign(payload) {
    const body = b64url(JSON.stringify(payload));
    const sig = await crypto.subtle.sign({ name: 'Ed25519' }, kp.privateKey, new TextEncoder().encode(body));
    return `${body}.${b64url(new Uint8Array(sig))}`;
  }
  return { pubHex, sign };
}

/** fetch مزيف: يسجّل الطلبات ويرد حسب أول مطابقة في [routes]. */
export function fakeFetch(routes) {
  const calls = [];
  const fn = async (url, init = {}) => {
    const u = String(url);
    let body;
    try {
      body = typeof init.body === 'string' ? JSON.parse(init.body) : init.body;
    } catch {
      body = init.body; // نموذج (FormData) أو نص عادي
    }
    calls.push({ url: u, method: init.method ?? 'GET', body, headers: init.headers ?? {} });
    for (const [match, handler] of routes) {
      if (typeof match === 'string' ? u.includes(match) : match.test(u)) {
        const r = await handler({ url: u, body, init });
        return r instanceof Response ? r : new Response(JSON.stringify(r), { status: 200, headers: { 'content-type': 'application/json' } });
      }
    }
    return new Response('{}', { status: 404 });
  };
  fn.calls = calls;
  return fn;
}

const judge = (body) => String(body?.messages?.[0]?.content ?? '').startsWith('أنت محرك بحث في مواد محل');

/** نموذج مزيف: يرد بالتسلسل من [script] (كل عنصر رسالة assistant). */
export function llmScript(script) {
  let i = 0;
  const seen = [];
  const handler = ({ body }) => {
    // مثل Gemini: آخر رسالة غير system لا تكون من المساعد («Requests ending with a model turn are not supported»)
    const turns = (body?.messages ?? []).filter((m) => m.role !== 'system');
    if (turns.at(-1)?.role === 'assistant') {
      return new Response(JSON.stringify([{ error: { code: 400, message: 'Requests ending with a model turn are not supported.' } }]), { status: 400 });
    }
    // البحث الذكي (smart_search.js) له اختباراته: هنا رد غير صالح فيبقى البحث بالكلمات كما كان، ولا يُستهلك النص
    if (judge(body) && !script.judge) return { choices: [{ message: { role: 'assistant', content: 'لا' } }] };
    if (judge(body)) return { choices: [{ message: { role: 'assistant', content: script.judge(body) } }] };
    seen.push(body);
    const msg = script[Math.min(i++, script.length - 1)];
    return { choices: [{ message: typeof msg === 'function' ? msg(body) : msg }] };
  };
  handler.seen = seen;
  return handler;
}

export const toolCall = (name, args, id = 'c1') => ({
  role: 'assistant', content: null,
  tool_calls: [{ id, type: 'function', function: { name, arguments: JSON.stringify(args) } }],
});
