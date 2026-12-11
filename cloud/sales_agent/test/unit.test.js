import { test } from 'node:test';
import assert from 'node:assert/strict';
import { extractUrls, linkKey, resolveLinkKey } from '../src/links.js';
import { ftsQuery, normalizeArabic } from '../src/util.js';
import { licenseAllows, verifyLicense } from '../src/auth.js';
import { decryptJson, encryptJson } from '../src/secrets.js';
import { parseWebhook, verifySignature } from '../src/channels/meta.js';
import { cleanAi, cleanSettings } from '../src/api.js';
import { ENC_KEY, licenseKit } from './helpers.js';

test('تطبيع عربي واستعلام FTS آمن', () => {
  assert.equal(normalizeArabic('شاحنُ سامسونجْ إلى المكتبة ٢٥ واط'), 'شاحن سامسونج الي المكتبه 25 واط');
  assert.equal(ftsQuery('شاحن "OR" سامسونج'), '"شاحن"* "or"* "سامسونج"*');
  assert.equal(ftsQuery('a'), '');
});

test('مفاتيح الروابط من كل المنصات', () => {
  assert.equal(linkKey('https://www.tiktok.com/@shop/video/7310123456789012345?is_from_webapp=1'), 'tiktok:7310123456789012345');
  assert.equal(linkKey('https://www.instagram.com/reel/Cx1Ab_9z/?igsh=abc'), 'instagram:Cx1Ab_9z');
  assert.equal(linkKey('https://instagram.com/p/DAbCdEf/'), 'instagram:DAbCdEf');
  assert.equal(linkKey('https://www.facebook.com/shop/videos/123456789012/'), 'facebook:123456789012');
  assert.equal(linkKey('https://m.facebook.com/watch/?v=9876543210'), 'facebook:9876543210');
  assert.equal(linkKey('https://example.com/x'), null);
  assert.deepEqual(extractUrls('شوف هذا https://vm.tiktok.com/ZMabc/، بسرعة'), ['https://vm.tiktok.com/ZMabc/']);
});

test('فك الرابط المختصر', async () => {
  const f = async () => new Response(null, { status: 301, headers: { location: 'https://www.tiktok.com/@s/video/7310000000000000001' } });
  assert.equal(await resolveLinkKey('https://vm.tiktok.com/ZMabc/', f), 'tiktok:7310000000000000001');
  assert.equal(await resolveLinkKey('https://vm.tiktok.com/ZMabc/', async () => { throw new Error('net'); }), null);
});

test('الترخيص: التوقيع والصلاحية', async () => {
  const k = await licenseKit();
  const ok = await k.sign({ lic: 'A1', unl: ['ai'], app: 'alnasser' });
  assert.equal((await verifyLicense(ok, k.pubHex)).lic, 'A1');
  const tampered = ok.replace(/^./, (c) => (c === 'e' ? 'f' : 'e'));
  assert.equal(await verifyLicense(tampered, k.pubHex), null);
  assert.equal(licenseAllows({ lic: 'x', unl: ['upload'] }).ok, false);
  assert.equal(licenseAllows({ lic: 'x', own: 1 }).ok, true);
  assert.equal(licenseAllows({ lic: 'x', mode: 'full_sync' }).ok, true);
  assert.equal(licenseAllows({ lic: 'x', unl: ['sync'], app: 'shop_manager' }).ok, false);
  assert.equal(licenseAllows({ lic: 'x', own: 1, exp: 1000 }, 2000).ok, false);
});

test('تشفير الأسرار ذهاباً وإياباً', async () => {
  const box = await encryptJson({ k: 'سر' }, ENC_KEY);
  assert.notEqual(box.includes('سر'), true);
  assert.deepEqual(await decryptJson(box, ENC_KEY), { k: 'سر' });
  await assert.rejects(decryptJson(box, 'b'.repeat(64)));
});

test('توقيع ميتا', async () => {
  const raw = '{"a":1}';
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode('sec'), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = Buffer.from(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(raw))).toString('hex');
  assert.equal(await verifySignature(raw, `sha256=${sig}`, 'sec'), true);
  assert.equal(await verifySignature(raw + ' ', `sha256=${sig}`, 'sec'), false);
  assert.equal(await verifySignature(raw, undefined, 'sec'), false);
});

test('تحليل رسائل ميتا الثلاث', () => {
  const fb = parseWebhook({ object: 'page', entry: [{ id: 'P1', messaging: [
    { sender: { id: 'U1' }, recipient: { id: 'P1' }, message: { mid: 'm1', text: 'شكد سعره', attachments: [{ type: 'image', payload: { url: 'https://cdn/x.jpg' } }, { type: 'ig_reel', payload: { url: 'https://www.instagram.com/reel/AbCdE1/' } }] } },
    { sender: { id: 'P1' }, recipient: { id: 'U1' }, message: { mid: 'm2', text: 'هلا', is_echo: true, app_id: 99 } },
  ] }] });
  assert.equal(fb.length, 2);
  assert.deepEqual([fb[0].platform, fb[0].channelId, fb[0].userId, fb[0].images.length, fb[0].urls[0]], ['facebook', 'P1', 'U1', 1, 'https://www.instagram.com/reel/AbCdE1/']);
  assert.deepEqual([fb[1].echo, fb[1].channelId, fb[1].userId, fb[1].echoAppId], [true, 'P1', 'U1', '99']);
  const wa = parseWebhook({ object: 'whatsapp_business_account', entry: [{ changes: [{ value: {
    metadata: { phone_number_id: 'PN1' }, contacts: [{ wa_id: '9647', profile: { name: 'علي' } }],
    messages: [{ id: 'w1', from: '9647', type: 'image', image: { id: 'MED1', caption: 'هذا' } }],
  } }] }] });
  assert.deepEqual([wa[0].platform, wa[0].channelId, wa[0].userName, wa[0].text, wa[0].images[0].waMediaId], ['whatsapp', 'PN1', 'علي', 'هذا', 'MED1']);
  assert.deepEqual(parseWebhook({ object: 'whatsapp_business_account', entry: [{ changes: [{ value: { statuses: [{}] } }] }] }), []);
});

test('تنظيف الإعدادات والمفاتيح', () => {
  assert.deepEqual(cleanSettings({ shopName: 'محل', paused: 'yes', evil: 1, lowStock: '5' }), { shopName: 'محل', paused: false, lowStock: 5 });
  assert.deepEqual(cleanAi({ models: [{ provider: 'gemini', model: 'gemini-2.5-flash' }, { provider: 'x', model: 'y' }], keys: [{ provider: 'gemini', key: ' K ' }] }),
    { models: [{ provider: 'gemini', model: 'gemini-2.5-flash' }], keys: [{ provider: 'gemini', key: 'K' }] });
});
