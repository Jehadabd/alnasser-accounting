// 📄 صفحتا سياسة الخصوصية والشروط: عامة، HTML، بلا بيانات من القاعدة.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, freshStore } from './helpers.js';

async function get(path, method = 'GET') {
  const { db } = freshStore();
  const app = makeHandler({ fetchFn: async () => { throw new Error('no network'); } });
  return app.fetch(new Request(`https://x.workers.dev${path}`, { method }), { DB: db, ENC_KEY }, { waitUntil() {} });
}

test('GET /privacy: صفحة HTML عربية وإنجليزية مع طريقة الحذف', async () => {
  const r = await get('/privacy');
  assert.equal(r.status, 200);
  assert.match(r.headers.get('content-type'), /text\/html/);
  const t = await r.text();
  assert.match(t, /سياسة الخصوصية/);
  assert.match(t, /Privacy Policy/);
  assert.match(t, /Data deletion/);
  assert.match(t, /mailto:/);
});

test('GET /terms: صفحة الشروط', async () => {
  const r = await get('/terms');
  assert.equal(r.status, 200);
  const t = await r.text();
  assert.match(t, /شروط الخدمة/);
  assert.match(t, /Terms of Service/);
});

test('POST /privacy لا يعيد الصفحة', async () => {
  const r = await get('/privacy', 'POST');
  assert.equal(r.status, 404);
});
