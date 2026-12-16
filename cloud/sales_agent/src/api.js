// 🖥️ واجهة برنامج الحاسوب (Authorization: License <ترخيص البرنامج>).
import { ensureVectors } from './semantic.js';

import { authenticateShop, licenseUntil } from './auth.js';
import { think } from './pipeline.js';
import { makeNotifier } from './channels/telegram.js';
import { checkMetaApp, connectChannel } from './channels/connect.js';
import { HttpError, clip, json } from './util.js';
import { originOf } from './oauth.js';
import { handleOwner, metaAppOf } from './server_config.js';
import { PROVIDERS, endpointFor, makeLlm } from './agent/llm.js';
import { NOTES, NoteError, enrichNotes, listNotes, setOwnerNote } from './product_notes.js';
import { COMMENT_MODES, approveComment } from './comments.js';
import { openLive } from './hub.js';
import { refreshCaptions } from './captions.js';
import { LearnError, addByOwner, decide, listLearning } from './learning.js';
import { channelRoom, notePlanFromLicense, shopLlm, usageView } from './billing.js';
import { handlePlanApi } from './plan_api.js';
import { telegramState } from './channels/telegram.js';

const PLATFORMS = new Set(['facebook', 'instagram', 'whatsapp', 'tiktok']);
const MAX_BODY = 2 * 1024 * 1024;

/** الإعدادات المسموح بها (لا يُخزَّن غيرها) وأنواعها. */
const SETTINGS = {
  shopName: 'str', about: 'str', address: 'str', phones: 'str', hours: 'str', delivery: 'str', payment: 'str', extra: 'str', dialect: 'str',
  paused: 'bool', showQty: 'bool', lowStock: 'num', stockMode: 'stock', sellOutOfStock: 'bool', availMonths: 'num', suggestRelated: 'bool', handoffHours: 'num', dailyCap: 'num', debounceMs: 'num',
  comments: 'mode', commentsPerHour: 'num',
};

export function cleanSettings(input) {
  const out = {};
  for (const [k, t] of Object.entries(SETTINGS)) {
    if (!(k in (input ?? {}))) continue;
    const v = input[k];
    if (t === 'mode') out[k] = COMMENT_MODES.includes(v) ? v : 'off';
    else if (t === 'stock') out[k] = v === 'period' ? 'period' : 'qty';
    else if (t === 'str') out[k] = clip(String(v ?? ''), k === 'extra' ? 1200 : 200);
    else if (t === 'bool') out[k] = v === true;
    else if (Number.isFinite(Number(v))) out[k] = Math.max(0, Math.min(Number(v), k === 'dailyCap' ? 100000 : 100000));
  }
  return out;
}

export function cleanAi(ai) {
  const models = (ai?.models ?? []).filter((m) => PROVIDERS[m?.provider] && m?.model).slice(0, 16)
    .map((m) => ({ provider: m.provider, model: String(m.model).slice(0, 120) }));
  const keys = (ai?.keys ?? []).filter((k) => endpointFor(k?.provider, String(k?.key ?? '').trim())).slice(0, 24)
    .map((k) => ({ provider: k.provider, key: String(k.key).trim().slice(0, 300) }));
  return { models, keys };
}

async function body(request) {
  const len = Number(request.headers.get('content-length') || 0);
  if (len > MAX_BODY) throw new HttpError(413, 'الطلب كبير: أرسل الكاتالوج على دفعات');
  try {
    return await request.json();
  } catch {
    throw new HttpError(400, 'JSON غير صالح');
  }
}

/** @param {Request} request @param {URL} url @param {{store: import('./store.js').Store, env: any, fetchFn?: typeof fetch}} deps */
export async function handleApi(request, url, deps) {
  const { store } = deps;
  const who = await authenticateShop(request, deps.env);
  const { shopId } = who;
  // العدّاد بعد التحقق: طلب بلا ترخيص صالح لا يكتب في القاعدة (لا يُستنزف حد الكتابة اليومي)
  deps.waitUntil?.(store.bumpUsage('api'));
  await store.ensureShop(shopId);
  // نهاية الترخيص تُحفظ ليتوقف الرد على الزبائن تلقائياً حين تنتهي (الويب هوك لا يحمل ترخيصاً)
  await store.noteLicense(shopId, licenseUntil(who.payload)).catch(() => {});
  // الباقة موقَّعة داخل الترخيص (pl): تُحفظ إن كانت أحدث مما عندنا
  await notePlanFromLicense(store, shopId, who.payload).catch(() => {});
  const route = `${request.method} ${url.pathname.replace(/^\/api\/v1/, '')}`;
  const planRes = await handlePlanApi(request, route, shopId, deps);
  if (planRes) return planRes;
  // 👑 شاشة «الخادم»: للمالك فقط، والتحقق هنا على الخادم لا في البرنامج
  if (route.split(' ')[1].startsWith('/owner/')) return handleOwner(request, url, route, who, deps);

  switch (route) {
    case 'GET /status': {
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      return json({
        shop: shopId,
        settings: shop.settings,
        catalogSyncedAt: shop.catalogSyncedAt,
        counts: await store.catalogCounts(shopId),
        channels: await store.listChannels(shopId),
        ai: { models: (secrets.ai?.models ?? []).length, keys: (secrets.ai?.keys ?? []).length },
        telegram: !!(secrets.telegramBotToken && secrets.telegramChatId) || !!secrets.tgChat,
        telegramState: telegramState(secrets, deps.env),
        usage: await usageView(store, shop),
        webhook: `${url.origin}/webhooks/meta`,
        metaApp: await metaAppView(store, shopId, url),
        fbLogin: !!(await metaAppOf(deps.env)),
      });
    }
    case 'POST /fb-login/start': {
      // الطريقة الثالثة: رابط لمرة واحدة يفتحه البرنامج في المتصفح (صالح 15 دقيقة)
      if (!(await metaAppOf(deps.env))) throw new HttpError(503, 'زر الربط بفيسبوك لم يُفعَّل بعد على الخادم. يفعّله صاحب البرنامج من شاشة «الخادم».', 'fb_login_off');
      if (Math.random() < 0.1) await store.pruneFbLogins();
      const id = await store.createFbLogin(shopId);
      return json({ url: `${originOf(deps.env, url)}/oauth/meta/begin?s=${id}`, expiresInSec: 900 });
    }
    case 'PUT /meta-app': {
      // تطبيق ميتا الخاص بالمحل: نتحقق من الرقم والسرّ عند ميتا قبل الحفظ
      const b = await body(request);
      const appId = String(b.appId ?? '').trim();
      const appSecret = String(b.appSecret ?? '').trim();
      const chk = await checkMetaApp({ appId, appSecret }, { graph: graphOf(deps), fetchFn: deps.fetchFn });
      if (!chk.ok) throw new HttpError(400, chk.why);
      await store.putMetaApp(shopId, { appId, appSecret, name: clip(chk.name, 120) });
      return json({ ok: true, metaApp: await metaAppView(store, shopId, url) });
    }
    case 'POST /channels/connect': {
      // الربط المُتحقَّق منه: توكن (+ اختيارياً المعرّف ورمز PIN لواتساب) → تقرير خطوة بخطوة
      const b = await body(request);
      return json(await connectAndSave(shopId, b, url, deps));
    }
    case 'PUT /settings': {
      const b = await body(request);
      const secrets = {};
      if (b.ai) secrets.ai = cleanAi(b.ai);
      if (b.telegram) {
        secrets.telegramBotToken = clip(String(b.telegram.botToken ?? ''), 100);
        secrets.telegramChatId = clip(String(b.telegram.chatId ?? ''), 40);
      }
      await store.updateShop(shopId, {
        settings: b.settings ? cleanSettings(b.settings) : undefined,
        secrets: Object.keys(secrets).length ? secrets : undefined,
      });
      return json({ ok: true });
    }
    case 'PUT /channels': {
      // الواجهة القديمة (منصة + معرّف + رمز): صارت تمر بالفحص نفسه، والمعرّف يجب أن يملكه التوكن
      const b = await body(request);
      const platform = String(b.platform ?? '');
      const externalId = String(b.externalId ?? '').trim();
      if (!PLATFORMS.has(platform) || !/^[\w.@-]{3,64}$/.test(externalId) || String(b.token ?? '').trim().length < 10) {
        throw new HttpError(400, 'بيانات القناة ناقصة: المنصة، المعرّف، والرمز');
      }
      const r = await connectAndSave(shopId, { ...b, platform, externalId }, url, deps);
      if (!r.ok) {
        const bad = r.steps.find((x) => !x.ok);
        throw new HttpError(r.conflict ? 409 : 400, bad ? `${bad.title}. ${bad.fix ?? ''}`.trim() : 'تعذّر الربط');
      }
      return json(r);
    }
    case 'DELETE /channels': {
      await store.deleteChannel(shopId, url.searchParams.get('platform') ?? '', url.searchParams.get('externalId') ?? '');
      return json({ ok: true });
    }
    case 'PUT /catalog': {
      const b = await body(request);
      const products = Array.isArray(b.products) ? b.products.slice(0, 2000) : [];
      const deleted = Array.isArray(b.deleted) ? b.deleted.map(Number).filter(Number.isInteger).slice(0, 5000) : [];
      const links = Array.isArray(b.links) ? b.links.slice(0, 2000) : [];
      await store.syncCatalog(shopId, { products, deleted, links, full: b.full === true });
      // في الخلفية: وصف المواد الجديدة أو التي تغيّر اسمها، ثم متجهات البحث بالمعنى بعده (لتشمل الوصف)
      if (store.bg) store.bg(runNotes(store, shopId, deps).finally(() => ensureVectors(store, shopId, { force: true })));
      else ensureVectors(store, shopId, { force: true });
      // نص المنشورات المربوطة (دفعة صغيرة في كل رفع): ليعرف الموظف المادة إن نسخ الزبون شرح المنشور
      const captions = await refreshCaptions({ store, shopId, graph: deps.env?.GRAPH_VERSION, fetchFn: deps.fetchFn }).catch(() => 0);
      return json({ ok: true, counts: await store.catalogCounts(shopId), captions });
    }
    case 'GET /live':
      return openLive(request, deps.env, shopId);
    case 'GET /inbox': {
      return json(await store.inbox(shopId));
    }
    case 'GET /orders': {
      return json({ orders: await store.listOrders(shopId, Number(url.searchParams.get('after') ?? 0)) });
    }
    case 'POST /orders/ack': {
      const b = await body(request);
      await store.ackOrders(shopId, (b.ids ?? []).map(Number).filter(Number.isInteger).slice(0, 500));
      return json({ ok: true });
    }
    case 'POST /orders/close': {
      // صار الطلب فاتورة أو رُفض: تُفك الكمية المحجوزة له
      const b = await body(request);
      await store.closeOrders(shopId, (b.ids ?? []).map(Number).filter(Number.isInteger).slice(0, 500), String(b.status ?? 'invoiced'));
      return json({ ok: true });
    }
    case 'GET /comments': {
      const status = url.searchParams.get('status') || undefined;
      if (status && !['pending', 'sent', 'partial', 'skipped', 'failed'].includes(status)) throw new HttpError(400, 'حالة غير معروفة');
      return json({ comments: await store.listComments(shopId, { status }) });
    }
    case 'POST /comments/approve': {
      // صاحب المحل وافق (وربما عدّل النصين): نرسل الرد العلني والرسالة الخاصة الآن
      const b = await body(request);
      const platform = String(b.platform ?? '');
      if (!['facebook', 'instagram'].includes(platform) || !b.commentId) throw new HttpError(400, 'طلب غير صالح');
      const r = await approveComment(deps, shopId, {
        platform, commentId: String(b.commentId),
        publicText: b.public == null ? undefined : String(b.public), privateText: b.private == null ? undefined : String(b.private),
      });
      if (r.status === 'not_found') throw new HttpError(404, 'التعليق غير موجود');
      if (r.status === 'empty') throw new HttpError(400, 'الرد العلني والرسالة الخاصة كلاهما فارغ');
      if (r.status === 'no_channel') throw new HttpError(409, 'القناة لم تعد مربوطة');
      return json(r);
    }
    case 'POST /comments/dismiss': {
      const b = await body(request);
      const row = await store.moveComment(shopId, String(b.platform ?? ''), String(b.commentId ?? ''), 'pending', { status: 'skipped', note: 'تجاهله صاحب المحل' });
      return json({ ok: !!row });
    }
    case 'GET /conversations': {
      return json({ conversations: await store.listConversations(shopId, { state: url.searchParams.get('state') || undefined }) });
    }
    case 'POST /conversations/state': {
      const b = await body(request);
      const id = String(b.id ?? '');
      if (!id.startsWith(`${shopId}|`) || !['bot', 'human'].includes(b.state)) throw new HttpError(400, 'طلب غير صالح');
      await store.setState(id, b.state, null);
      return json({ ok: true });
    }
    case 'GET /learning':
      // 🧠 ما تعلّمه الموظف وما ينتظر موافقة صاحب المحل (learning.js)
      return json(await listLearning(store, shopId));
    case 'POST /learning/add':
      return json(await learnStep(async () => addByOwner(store, shopId, await body(request))));
    case 'POST /learning/decide':
      return json(await learnStep(async () => decide(store, shopId, await body(request))));
    case 'GET /product-notes':
      // 📝 وصف المواد وأسماؤها الشائعة للمراجعة (product_notes.js)
      return json(await listNotes(store, shopId));
    case 'PUT /product-notes': {
      // تعديل صاحب المحل يغلب المولَّد. null = رجوع للمولَّد، وحقل غائب = بلا تغيير
      const b = await body(request);
      const note = await noteStep(() => setOwnerNote(store, shopId, {
        pid: b.pid, desc: 'desc' in b ? b.desc : undefined, names: 'names' in b ? b.names : undefined,
      }));
      ensureVectors(store, shopId, { force: true });
      return json({ ok: true, note });
    }
    case 'POST /product-notes/generate': {
      // «ولّد الآن» من البرنامج: جولة واحدة (حتى 40 مادة)، ويكمل الباقي مع المزامنة كل 5 دقائق
      const r = await runNotes(store, shopId, deps);
      if (r.done) ensureVectors(store, shopId, { force: true });
      return json({ ...r, stats: (await listNotes(store, shopId)).stats });
    }
    case 'POST /test-chat': {
      // 🧪 تجربة الموظف من داخل البرنامج بلا فيسبوك ولا واتساب
      const b = await body(request);
      const text = clip(String(b.text ?? '').trim(), 1000);
      if (!text) throw new HttpError(400, 'اكتب رسالة');
      const convId = `${shopId}|test|desktop`;
      if (b.reset) await store.compact(convId, '', Number.MAX_SAFE_INTEGER);
      await store.recordInbound({ shopId, platform: 'test', channelId: 'desktop', userId: 'desktop', userName: 'تجربة', text });
      await store.setState(convId, 'bot');
      const shop = await store.getShop(shopId);
      const secrets = await store.shopSecrets(shop);
      const conv = await store.getConversation(convId);
      const out = await think({
        store, env: deps.env, conv, settings: shop.settings, secrets,
        notify: makeNotifier(secrets, deps.fetchFn, deps.env), fetchFn: deps.fetchFn, urls: [...text.matchAll(/https?:\/\/\S+/g)].map((m) => m[0]), text,
      });
      await store.addMessage(convId, 'assistant', out.text);
      if (out.after) (deps.waitUntil ?? ((x) => x))(out.after());
      return json({ reply: out.text, status: out.status });
    }
    default:
      throw new HttpError(404, 'مسار غير معروف');
  }
}

/** جولة توليد وصف المواد بنموذج المحل، ضمن حصة من الحد اليومي تترك الباقي لردود الزبائن. */
async function runNotes(store, shopId, deps) {
  try {
    const shop = await store.getShop(shopId);
    const secrets = await store.shopSecrets(shop);
    const llm = shopLlm({ store, env: deps.env, shop, secrets, fetchFn: deps.fetchFn ?? fetch, item: 'other' });
    const cap = Math.floor(Number(shop?.settings?.dailyCap ?? deps.env?.DAILY_LLM_CAP ?? 1500) * NOTES.QUOTA_SHARE);
    try {
      return await enrichNotes({ store, llm, shopId, quota: () => store.takeLlmQuota(shopId, cap) });
    } finally {
      await llm.meter.flush();
    }
  } catch {
    return { done: 0, failed: 0 };
  }
}

async function noteStep(fn) {
  try {
    return await fn();
  } catch (e) {
    if (e instanceof NoteError) throw new HttpError(e.status, e.message);
    throw e;
  }
}

/** أخطاء الإدخال في شاشة التعلّم تصل لصاحب المحل كما هي. */
async function learnStep(fn) {
  try {
    return await fn();
  } catch (e) {
    if (e instanceof LearnError) throw new HttpError(e.status, e.message);
    throw e;
  }
}

const graphOf = (deps) => deps.env.GRAPH_VERSION || 'v21.0';

async function metaAppView(store, shopId, url) {
  const a = await store.getMetaApp(shopId);
  if (!a) return null;
  // رمز التحقق ليس سراً حساساً: يلصقه صاحب المحل في لوحة تطبيقه
  return { appId: a.appId, name: a.name, webhook: `${url.origin}/webhooks/meta/s/${a.hookId}`, verifyToken: a.verifyToken };
}

/** يختار التطبيق (الخاص بالمحل أولاً، ثم العام إن وُجد)، يفحص، ويحفظ القناة عند النجاح. لا يعيد التوكن أبداً. */
async function connectAndSave(shopId, b, url, deps) {
  const { store, env } = deps;
  const own = await store.getMetaApp(shopId);
  const global = own ? null : await metaAppOf(env);
  const app = own
    ? { appId: own.appId, appSecret: own.appSecret, verifyToken: own.verifyToken, webhookUrl: `${url.origin}/webhooks/meta/s/${own.hookId}`, own: true }
    : global
      ? { appId: global.appId, appSecret: global.appSecret, webhookUrl: `${url.origin}/webhooks/meta`, own: false }
      : null;
  const r = await connectChannel(
    { platform: String(b.platform ?? ''), token: String(b.token ?? ''), externalId: clip(String(b.externalId ?? ''), 64), pin: b.pin },
    app,
    { graph: graphOf(deps), fetchFn: deps.fetchFn },
  );
  const { token, ...view } = r;
  if (!r.ok) return view;
  const room = await channelRoom(store, shopId, r.platform, r.externalId);
  if (room) {
    view.ok = false;
    view.steps = [...view.steps, { key: 'plan', ok: false, title: room }];
    return view;
  }
  const saved = await store.putChannel(shopId, { platform: r.platform, externalId: r.externalId, token, label: clip(r.label, 80), appId: app.appId });
  if (!saved.ok) {
    view.ok = false;
    view.conflict = true;
    view.steps = [...view.steps, { key: 'save', ok: false, title: saved.why, fix: 'إن كانت القناة لك فعلاً فافكك ربطها من البرنامج الآخر أولاً' }];
    return view;
  }
  view.steps = [...view.steps, { key: 'save', ok: true, title: 'تم الربط' }];
  return view;
}
