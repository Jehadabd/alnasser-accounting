// ☁️ Cloudflare Workers AI مزوّداً: مفتاح كل مستخدم «معرّف الحساب:التوكن»، والترتيب كما في البرنامج.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { endpointFor, makeLlm } from '../src/agent/llm.js';
import { cleanAi } from '../src/api.js';

const ACC = '0123456789abcdef0123456789abcdef';
const TOKEN = 'cfTokenAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

test('endpointFor: عنوان حساب المستخدم وتوكنه، وترفض الصيغة الخاطئة', () => {
  assert.deepEqual(endpointFor('cloudflare', `${ACC}:${TOKEN}`), {
    url: `https://api.cloudflare.com/client/v4/accounts/${ACC}/ai/v1/chat/completions`,
    token: TOKEN,
  });
  assert.equal(endpointFor('cloudflare', TOKEN), null); // بلا معرّف حساب
  assert.equal(endpointFor('cloudflare', `xyz:${TOKEN}`), null);
  assert.equal(endpointFor('cloudflare', `${ACC}:short`), null);
  assert.equal(endpointFor('cloudflare', `${ACC}/../x:${TOKEN}`), null);
  assert.deepEqual(endpointFor('groq', 'K'), { url: 'https://api.groq.com/openai/v1/chat/completions', token: 'K' });
  assert.equal(endpointFor('nope', 'K'), null);
});

test('cleanAi: يقبل Cloudflare بمفتاح صحيح، ويُسقط المفتاح الناقص، ويحفظ الترتيب حتى 16 نموذجاً', () => {
  const models = Array.from({ length: 20 }, (_, i) => ({ provider: i % 2 ? 'cloudflare' : 'gemini', model: `m${i}` }));
  const out = cleanAi({ models, keys: [{ provider: 'cloudflare', key: ` ${ACC}:${TOKEN} ` }, { provider: 'cloudflare', key: TOKEN }, { provider: 'gemini', key: 'G' }] });
  assert.equal(out.models.length, 16);
  assert.deepEqual(out.models.map((m) => m.model), models.slice(0, 16).map((m) => m.model));
  assert.deepEqual(out.keys, [{ provider: 'cloudflare', key: `${ACC}:${TOKEN}` }, { provider: 'gemini', key: 'G' }]);
});

test('makeLlm: Cloudflare بعد Gemini في الترتيب، بتوكن المستخدم على عنوان حسابه', async () => {
  const calls = [];
  const fetchFn = async (url, init) => {
    calls.push({ url, auth: init.headers.authorization, model: JSON.parse(init.body).model, tools: JSON.parse(init.body).tools });
    if (url.includes('googleapis')) return new Response('{}', { status: 429 });
    return new Response(JSON.stringify({ choices: [{ message: { role: 'assistant', content: 'أهلاً' } }] }));
  };
  const llm = makeLlm({
    models: [{ provider: 'gemini', model: 'g' }, { provider: 'cloudflare', model: '@cf/qwen/qwen3.8-27b' }],
    keys: [{ provider: 'gemini', key: 'G' }, { provider: 'cloudflare', key: `${ACC}:${TOKEN}` }],
  }, fetchFn);
  const r = await llm.chat({ messages: [{ role: 'user', content: 'هلا' }], tools: [{ type: 'function', function: { name: 'search', parameters: { type: 'object' } } }] });
  assert.equal(r.model, 'cloudflare/@cf/qwen/qwen3.8-27b');
  assert.equal(r.message.content, 'أهلاً');
  assert.equal(calls.length, 2);
  assert.ok(calls[0].url.includes('googleapis'));
  assert.equal(calls[1].url, `https://api.cloudflare.com/client/v4/accounts/${ACC}/ai/v1/chat/completions`);
  assert.equal(calls[1].auth, `Bearer ${TOKEN}`);
  assert.equal(calls[1].tools.length, 1);
});

test('makeLlm: مفتاح Cloudflare بلا معرّف حساب لا يُجرَّب', async () => {
  const llm = makeLlm({ models: [{ provider: 'cloudflare', model: 'x' }], keys: [{ provider: 'cloudflare', key: TOKEN }] }, async () => assert.fail('لا طلب'));
  assert.equal(llm.available, false);
});

test('رد فارغ بلا أدوات (نموذج تفكير استهلك الحد) ← النموذج التالي، و<think> يُحذف', async () => {
  const { makeLlm } = await import('../src/agent/llm.js');
  const seen = [];
  const fetchFn = async (url, init) => {
    const m = JSON.parse(init.body).model;
    seen.push(m);
    const content = m === 'a' ? '' : m === 'b' ? '<think>أفكر…</think>' : '<think>x</think>هلا بيك';
    return new Response(JSON.stringify({ choices: [{ message: { role: 'assistant', content }, finish_reason: 'length' }] }), { status: 200 });
  };
  const llm = makeLlm({ models: [{ provider: 'groq', model: 'a' }, { provider: 'groq', model: 'b' }, { provider: 'groq', model: 'c' }], keys: [{ provider: 'groq', key: 'gsk_x' }] }, fetchFn);
  const r = await llm.chat({ messages: [{ role: 'user', content: 'هلا' }] });
  assert.deepEqual(seen, ['a', 'b', 'c']);
  assert.equal(r.message.content, 'هلا بيك');
  assert.equal(r.model, 'groq/c');
});
