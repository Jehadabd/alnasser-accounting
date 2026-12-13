import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { finishDraft, handleComment, isEmptyish, parseComments, parseDraft, skipReason } from '../src/comments.js';
import { makeHandler } from '../src/index.js';
import { linkPage } from '../src/channels/fblogin.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'groq', model: 'q' }], keys: [{ provider: 'groq', key: 'K' }] };
const NOW = Date.UTC(2026, 11, 12, 12);
const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '99' };

async function setup({ settings = {}, ai = AI } = {}) {
  const { store, db } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', comments: 'auto', ...settings }, secrets: { ai, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', {
    products: [{ id: 1052, name: 'سماعة بلوتوث X9', retail: 15000, qty: 25 }],
    links: [{ key: 'facebook:4444', pid: 1052, url: 'u' }, { key: 'instagram:CxAbC12', pid: 1052, url: 'u' }],
    full: true,
  });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PAGE_TOKEN' });
  await store.putChannel('S1', { platform: 'instagram', externalId: 'IG1', token: 'PAGE_TOKEN' });
  return { store, db };
}

const draft = (o) => ({ role: 'assistant', content: JSON.stringify(o) });

function graph(llm, extra = []) {
  return fakeFetch([
    ['api.groq.com', llm],
    ...extra,
    [/\/C\d+\/(comments|replies)\?/, () => ({ id: 'R1' })],
    [/\/(P1|me)\/messages/, () => ({ recipient_id: 'U', message_id: 'M' })],
    ['IGMEDIA1?fields=permalink', () => ({ permalink: 'https://www.instagram.com/p/CxAbC12/' })],
    ['api.telegram.org', () => ({ ok: true })],
  ]);
}

const fbBody = (v) => ({ object: 'page', entry: [{ id: 'P1', time: NOW / 1000, changes: [{ field: 'feed', value: { item: 'comment', verb: 'add', post_id: 'P1_4444', parent_id: 'P1_4444', comment_id: 'C1', from: { id: 'U9', name: 'علي' }, message: 'بيش هاي؟', created_time: NOW / 1000 - 60, ...v } }] }] });
const igBody = (v) => ({ object: 'instagram', entry: [{ id: 'IG1', time: NOW, changes: [{ field: 'comments', value: { from: { id: 'IGU', username: 'ali' }, id: 'C2', text: 'السعر؟', media: { id: 'IGMEDIA1' }, ...v } }] }] });

test('تحليل التعليقات: فيسبوك feed وإنستغرام comments، والرسائل لا تُخلط', () => {
  const [fb] = parseComments(fbBody({}));
  assert.deepEqual([fb.platform, fb.channelId, fb.commentId, fb.postId, fb.fromName, fb.text, fb.createdAt], ['facebook', 'P1', 'C1', 'P1_4444', 'علي', 'بيش هاي؟', NOW - 60000]);
  const [ig] = parseComments(igBody({}));
  assert.deepEqual([ig.platform, ig.channelId, ig.commentId, ig.postId, ig.fromName], ['instagram', 'IG1', 'C2', 'IGMEDIA1', 'ali']);
  assert.equal(parseComments(fbBody({ item: 'reaction' })).length, 0, 'إعجاب ليس تعليقاً');
  assert.equal(parseComments({ object: 'page', entry: [{ id: 'P1', messaging: [{ message: { mid: 'm', text: 'x' } }] }] }).length, 0);
});

test('الفلاتر: تعليقنا، رد داخل نقاش، إيموجي، قديم، تعديل', () => {
  const base = { platform: 'facebook', channelId: 'P1', postId: 'P1_4', parentId: 'P1_4', fromId: 'U', text: 'كم السعر', createdAt: NOW, verb: 'add' };
  assert.equal(skipReason(base, NOW), null);
  assert.equal(skipReason({ ...base, fromId: 'P1' }, NOW), 'own');
  assert.equal(skipReason({ ...base, parentId: 'C0' }, NOW), 'reply_thread');
  assert.equal(skipReason({ ...base, platform: 'instagram', parentId: 'C0' }, NOW), 'reply_thread');
  assert.equal(skipReason({ ...base, text: '😍🔥 !!' }, NOW), 'emoji_only');
  assert.equal(skipReason({ ...base, createdAt: NOW - 25 * 3600e3 }, NOW), 'too_old');
  assert.equal(skipReason({ ...base, verb: 'edited' }, NOW), 'not_new');
  assert.ok(isEmptyish('@ali_9 ❤️') && !isEmptyish('حلو'));
});

test('المسودة: الرد العلني بلا أرقام ولا روابط، والخاصة بلا روابط', () => {
  assert.deepEqual(parseDraft('```json\n{"public":"تدلل","private":"سعرها 15,000 دينار، تريدها؟"}\n```'), { skip: false, public: 'تدلل', private: 'سعرها 15,000 دينار، تريدها؟', about: 'post', query: '' });
  assert.equal(parseDraft('{"public":"سعرها 15000","private":"تفاصيل"}').public, 'تم الرد عليك على الخاص 🌹');
  assert.equal(parseDraft('{"public":"زورونا www.x.com","private":""}').public, 'شكراً لك 🌹');
  assert.equal(parseDraft('{"public":"تدلل","private":"اضغط https://evil.x"}').private, '');
  assert.equal(parseDraft('{"skip":true}').skip, true);
  assert.equal(parseDraft('ما أدري'), null);
});

test('فيسبوك تلقائي: رد علني + رسالة خاصة بسعر المادة المربوطة بالمنشور، ومرة واحدة فقط', async () => {
  const { store } = await setup();
  const llm = llmScript([draft({ public: 'أرسلنا لك التفاصيل بالخاص', private: 'سماعة X9 بـ 15,000 دينار ومتوفرة، تحب نحجزها؟' })]);
  const f = graph(llm);
  const [ev] = parseComments(fbBody({}));
  const r = await handleComment(ev, { store, env, fetchFn: f, now: NOW });
  assert.equal(r.status, 'sent');
  assert.match(JSON.stringify(llm.seen[0].messages[0].content), /15000/, 'النموذج يرى سعر المادة');
  const pub = f.calls.find((c) => c.url.includes('/C1/comments'));
  assert.equal(new URL(pub.url).searchParams.get('message'), 'أرسلنا لك التفاصيل بالخاص');
  assert.equal(pub.headers.authorization, 'Bearer PAGE_TOKEN');
  const dm = f.calls.find((c) => c.url.includes('/P1/messages'));
  assert.deepEqual(dm.body.recipient, { comment_id: 'C1' });
  const row = await store.getComment('S1', 'facebook', 'C1');
  assert.equal(row.status, 'sent');
  assert.equal(row.product_pid, 1052);
  assert.equal((await handleComment(ev, { store, env, fetchFn: f, now: NOW })).status, 'duplicate');
  assert.equal(llm.seen.length, 1, 'لا يُدفع ثمن النموذج مرتين');
});

test('إنستغرام: replies + الرسالة الخاصة عبر الصفحة، والمادة من الرابط الدائم', async () => {
  const { store } = await setup();
  const f = graph(llmScript([draft({ public: 'تدلل', private: 'سعرها 15,000' })]));
  const [ev] = parseComments(igBody({}));
  assert.equal((await handleComment(ev, { store, env, fetchFn: f, now: NOW })).status, 'sent');
  assert.ok(f.calls.some((c) => c.url.includes('/C2/replies?message=')));
  assert.deepEqual(f.calls.find((c) => c.url.includes('/me/messages')).body.recipient, { comment_id: 'C2' });
  assert.equal((await store.getComment('S1', 'instagram', 'C2')).product_pid, 1052);
});

test('الافتراضي مطفأ، ووضع الموافقة لا يرسل شيئاً حتى يوافق صاحب المحل', async () => {
  const off = await setup({ settings: { comments: undefined } });
  const f0 = graph(llmScript([draft({ public: 'x', private: 'y' })]));
  const [ev] = parseComments(fbBody({}));
  assert.equal((await handleComment(ev, { store: off.store, env, fetchFn: f0, now: NOW })).status, 'comments_off');
  assert.equal(f0.calls.length, 0);

  const { store } = await setup({ settings: { comments: 'approve' } });
  const f = graph(llmScript([draft({ public: 'تدلل', private: 'سعرها 15,000' })]));
  assert.equal((await handleComment(ev, { store, env, fetchFn: f, now: NOW })).status, 'pending');
  assert.ok(!f.calls.some((c) => /comments\?|messages/.test(c.url)), 'لا إرسال لميتا');
  assert.ok(f.calls.some((c) => c.url.includes('api.telegram.org')), 'تنبيه لصاحب المحل');
  assert.equal((await store.getComment('S1', 'facebook', 'C1')).reply_private, 'سعرها 15,000');
});

test('النموذج يرى إساءة: يتخطى بلا إرسال', async () => {
  const { store } = await setup();
  const f = graph(llmScript([draft({ skip: true })]));
  const [ev] = parseComments(fbBody({ message: 'كلام مسيء' }));
  assert.equal((await handleComment(ev, { store, env, fetchFn: f, now: NOW })).status, 'skipped');
  assert.ok(!f.calls.some((c) => /graph\.facebook\.com.*(comments|messages)/.test(c.url)));
  assert.equal((await store.getComment('S1', 'facebook', 'C1')).status, 'skipped');
});

test('حد الساعة: بعد الحد يتحول التلقائي إلى انتظار موافقة', async () => {
  const { store } = await setup({ settings: { commentsPerHour: 1 } });
  const f = graph(llmScript([draft({ public: 'تدلل', private: 'تفضل' })]));
  const [a] = parseComments(fbBody({ comment_id: 'C1' }));
  const [b] = parseComments(fbBody({ comment_id: 'C2' }));
  assert.equal((await handleComment(a, { store, env, fetchFn: f, now: NOW })).status, 'sent');
  const r = await handleComment(b, { store, env, fetchFn: f, now: NOW });
  assert.equal(r.status, 'pending');
  assert.match(r.note, /حد 1/);
});

test('ويب هوك + واجهة البرنامج: قائمة الانتظار، تعديل وموافقة، تجاهل، ولا موافقة مرتين', async () => {
  const { store, db } = await setup({ settings: { comments: 'approve' } });
  const kit = await licenseKit();
  const SECRET = 's'.repeat(32);
  const f = graph(llmScript([draft({ public: 'تدلل', private: 'سعرها 15,000' })]));
  const app = makeHandler({ fetchFn: f });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  const E = { ...env, DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, META_APP_SECRET: SECRET };
  const lic = await kit.sign({ lic: 'S1', own: 1, app: 'alnasser' });
  const auth = { authorization: `License ${lic}`, 'content-type': 'application/json' };
  const call = (m, p, b) => app.fetch(new Request(`https://w.dev${p}`, { method: m, headers: auth, body: b ? JSON.stringify(b) : undefined }), E, ctx);

  // created_time حديث (الاختبار يعمل بالوقت الحقيقي هنا)
  const raw = JSON.stringify(fbBody({ created_time: Math.floor(Date.now() / 1000) }));
  const sig = 'sha256=' + createHmac('sha256', SECRET).update(raw).digest('hex');
  const hook = await app.fetch(new Request('https://w.dev/webhooks/meta', { method: 'POST', headers: { 'x-hub-signature-256': sig }, body: raw }), E, ctx);
  assert.equal(hook.status, 200);
  await Promise.all(waits);

  const list = await (await call('GET', '/api/v1/comments?status=pending')).json();
  assert.equal(list.comments.length, 1);
  assert.equal(list.comments[0].text, 'بيش هاي؟');
  assert.equal(list.comments[0].from_id, undefined, 'لا نعيد معرّف المعلّق للبرنامج');

  const ok = await (await call('POST', '/api/v1/comments/approve', { platform: 'facebook', commentId: 'C1', public: 'هلا بيك', private: 'سعرها 15,000 تحب نحجزها؟' })).json();
  assert.equal(ok.status, 'sent');
  assert.equal(new URL(f.calls.find((c) => c.url.includes('/C1/comments')).url).searchParams.get('message'), 'هلا بيك', 'النص المعدَّل هو المرسل');
  const again = await (await call('POST', '/api/v1/comments/approve', { platform: 'facebook', commentId: 'C1' })).json();
  assert.equal(again.ok, false, 'لا رسالة خاصة ثانية');
  assert.equal(f.calls.filter((c) => c.url.includes('/P1/messages')).length, 1);

  assert.equal((await call('POST', '/api/v1/comments/dismiss', { platform: 'facebook', commentId: 'C1' })).status, 200);
  assert.equal((await call('GET', '/api/v1/comments?status=bogus')).status, 400);

  // إعداد وضع التعليقات يُنظَّف
  await call('PUT', '/api/v1/settings', { settings: { comments: 'yolo', commentsPerHour: 5 } });
  const st = await (await call('GET', '/api/v1/status')).json();
  assert.equal(st.settings.comments, 'off');
  assert.equal(st.settings.commentsPerHour, 5);
});

test('الموافقة بعد 7 أيام: الرد العلني فقط، والسبب مكتوب', async () => {
  const { store } = await setup({ settings: { comments: 'approve' } });
  const f = graph(llmScript([draft({ public: 'تدلل', private: 'تفضل' })]));
  const [ev] = parseComments(fbBody({}));
  await handleComment(ev, { store, env, fetchFn: f, now: NOW });
  const { approveComment } = await import('../src/comments.js');
  // نُرجع وقت التعليق 8 أيام
  await store.db.prepare('UPDATE comment_replies SET created_at = ?').bind(Date.now() - 8 * 24 * 3600e3).run();
  const r = await approveComment({ store, env, fetchFn: f }, 'S1', { platform: 'facebook', commentId: 'C1' });
  assert.equal(r.status, 'sent');
  assert.equal(r.privateOk, null);
  assert.ok(!f.calls.some((c) => c.url.includes('/messages')));
  assert.match((await store.getComment('S1', 'facebook', 'C1')).note, /7 أيام/);
});

test('ربط فيسبوك: feed يُضاف فقط إن مُنحت صلاحيات التعليقات، والرسائل تعمل بدونها', async () => {
  const page = { id: 'P1', name: 'ص', token: 'T', canManage: true, ig: { id: 'IG1', username: 'shop' } };
  const msgScopes = ['pages_messaging', 'pages_manage_metadata', 'instagram_basic', 'instagram_manage_messages'];
  const all = [...msgScopes, 'pages_read_engagement', 'pages_read_user_content', 'pages_manage_engagement', 'instagram_manage_comments'];
  for (const [scopes, feed] of [[msgScopes, false], [all, true]]) {
    const f = fakeFetch([['/P1/subscribed_apps', () => ({ success: true })]]);
    const r = await linkPage({ page, scopes, wantFacebook: true, wantInstagram: true }, { fetchFn: f });
    assert.equal(r.ok, true);
    assert.equal(new URL(f.calls[0].url).searchParams.get('subscribed_fields').includes('feed'), feed);
    assert.deepEqual(r.comments, { facebook: feed, instagram: feed });
    assert.equal(r.steps.some((s) => s.warn), !feed);
  }
});

test('تعليق يسأل عن مادة أخرى: علني «تم الرد على الخاص» وخاص بقائمة مطابقة بأسعارها وروابطها', async () => {
  const { store } = await setup();
  await store.syncCatalog('S1', {
    products: [
      { id: 7, name: 'شاحن ايفون 20 واط', retail: 18000, qty: 4 },
      { id: 8, name: 'شاحن ايفون سلك', retail: 6000, qty: 0 },
    ],
    links: [{ key: 'instagram:Ch7', pid: 7, url: 'https://www.instagram.com/reel/Ch7/' }],
  });
  const llm = llmScript([draft({ about: 'other', query: 'شاحن ايفون', public: 'هلا بيك', private: 'هلا بيك عيوني 🌹' })]);
  const f = graph(llm);
  const [ev] = parseComments(fbBody({ message: 'عدكم شاحن ايفون؟' }));
  const r = await handleComment(ev, { store, env, fetchFn: f, now: NOW });
  assert.equal(r.status, 'sent');
  const pub = f.calls.find((c) => c.url.includes('/C1/comments'));
  assert.equal(new URL(pub.url).searchParams.get('message'), 'تم الرد عليك على الخاص 🌹');
  const text = f.calls.find((c) => c.url.includes('/P1/messages')).body.message.text;
  assert.match(text, /^هلا بيك عيوني 🌹\n/);
  assert.match(text, /1\) «شاحن ايفون 20 واط» بـ 18,000 دينار\nhttps:\/\/www\.instagram\.com\/reel\/Ch7\//, 'المتوفر وذو المنشور أولاً، والرابط من قاعدة المحل');
  assert.match(text, /2\) «شاحن ايفون سلك» \(غير متوفرة حالياً\)/);
  assert.match(text, /يا وحدة تريد؟/);
});

test('مادة أخرى غير موجودة: سؤال بالخاص بلا سعر', async () => {
  const { store } = await setup();
  const d = await finishDraft(parseDraft('{"about":"other","query":"مكنسة","public":"","private":""}'), { store, shopId: 'S1' });
  assert.match(d.private, /«مكنسة» ما لكيته/);
  assert.equal(d.public, 'تم الرد عليك على الخاص 🌹');
  const g = await finishDraft(parseDraft('{"about":"general","public":"شكراً الك 🌹","private":""}'), { store, shopId: 'S1' });
  assert.equal(g.public, 'شكراً الك 🌹', 'مدح بلا خاص: الرد العلني كما هو');
});
