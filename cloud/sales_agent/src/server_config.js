// 👑 إعداد الخادم لحساب المالك فقط: تطبيق ميتا العام (App ID / Secret / Config ID) ورمز تحقق الويب هوك،
// يُدخلها المالك من شاشة «الخادم» في البرنامج بدل أوامر wrangler.
//
// الترتيب: أسرار Cloudflare (META_APP_ID + META_APP_SECRET) إن وُجدت تغلب، وإلا ما حفظه المالك في القاعدة (مشفّراً).
// رمز التحقق يُنشأ تلقائياً أول مرة، فلا يحتاج المالك أن يخترعه.
//
// من هو المالك؟ ترخيص موقَّع فيه own=1. وحتى لا يتحكم بالخادم كل من أُعطي «حساب مالك»:
//   • إن وُضع OWNER_LIC (قائمة أرقام تراخيص مفصولة بفواصل) فهو وحده المسموح.
//   • وإلا فأول محل مالك يحفظ الإعداد يصير صاحبه، ولا يقرأه أو يغيّره مالك آخر بعده.
// السرّ (App Secret) لا يُعاد أبداً في أي رد، حتى للمالك.

import { checkMetaApp } from './channels/connect.js';
import { Store, randomId } from './store.js';
import { HttpError, clip, json } from './util.js';
import { clearErrors, errorReport } from './agent_errors.js';

const TTL_MS = 60_000;
const cacheByDb = new WeakMap(); // env.DB → {at, cfg}

/** حدود الخطة المجانية (من developers.cloudflare.com، قُرئت 2026-12-13). */
export const FREE_LIMITS = {
  checkedAt: '2026-12-13',
  workers: { requestsPerDay: 100_000, cpuMsPerRequest: 10, memoryMb: 128, subrequestsPerRequest: 50, resetsAt: '00:00 UTC' },
  d1: { rowsReadPerDay: 5_000_000, rowsWrittenPerDay: 100_000, storageGb: 5, perDatabaseMb: 500, resetsAt: '00:00 UTC' },
  sources: [
    'https://developers.cloudflare.com/workers/platform/limits/',
    'https://developers.cloudflare.com/d1/platform/pricing/',
  ],
};

/** حقول الاشتراك التي يضعها المالك في لوحة ميتا. */
export const WEBHOOK_FIELDS = {
  page: ['messages', 'message_echoes', 'feed'],
  instagram: ['messages', 'comments'],
};

async function loadCfg(env) {
  const hit = env.DB && cacheByDb.get(env.DB);
  if (hit && Date.now() - hit.at < TTL_MS) return hit.cfg;
  let cfg = {};
  try {
    if (env.DB && env.ENC_KEY) {
      cfg = (await new Store(env.DB, env.ENC_KEY).getServerConfig('meta')) ?? {};
    }
  } catch {
    cfg = {};
  }
  if (env.DB) cacheByDb.set(env.DB, { at: Date.now(), cfg });
  return cfg;
}

function forget(env) {
  if (env.DB) cacheByDb.delete(env.DB);
}

/**
 * تطبيق ميتا العام الذي يعمل به الخادم، أو null إن لم يُضبط.
 * @returns {Promise<{appId:string, appSecret:string, configId:string|null, verifyToken:string|null, source:'env'|'owner'}|null>}
 */
export async function metaAppOf(env) {
  const cfg = await loadCfg(env);
  if (env.META_APP_ID && env.META_APP_SECRET) {
    return {
      appId: String(env.META_APP_ID),
      appSecret: String(env.META_APP_SECRET),
      configId: env.META_LOGIN_CONFIG_ID ? String(env.META_LOGIN_CONFIG_ID) : cfg.configId || null,
      verifyToken: env.META_VERIFY_TOKEN ? String(env.META_VERIFY_TOKEN) : cfg.verifyToken || null,
      source: 'env',
    };
  }
  if (cfg.appId && cfg.appSecret) {
    return { appId: cfg.appId, appSecret: cfg.appSecret, configId: cfg.configId || null, verifyToken: cfg.verifyToken || null, source: 'owner' };
  }
  return null;
}

/** ما يحتاجه الويب هوك العام: السرّ (للتوقيع) ورمز التحقق (لتسجيل الرابط في ميتا). */
export async function webhookAuthOf(env) {
  const app = await metaAppOf(env);
  const cfg = await loadCfg(env);
  return { secret: app?.appSecret, verifyToken: env.META_VERIFY_TOKEN || cfg.verifyToken || undefined };
}

const isOwnerLicense = (p) => p?.own === 1 || p?.own === true;

const ownerAllowList = (env) => String(env.OWNER_LIC ?? '').split(',').map((x) => x.trim()).filter(Boolean);

/** يرمي 403 ما لم يكن الطالب هو مالك هذا الخادم. */
export function assertServerOwner({ shopId, payload }, env, cfg) {
  if (!isOwnerLicense(payload)) throw new HttpError(403, 'هذه الشاشة لحساب المالك فقط', 'not_owner');
  const allow = ownerAllowList(env);
  if (allow.length && !allow.includes(shopId)) throw new HttpError(403, 'هذا الخادم مسجّل لحساب مالك آخر', 'not_owner');
  if (!allow.length && cfg?.ownerShop && cfg.ownerShop !== shopId) throw new HttpError(403, 'هذا الخادم مسجّل لحساب مالك آخر', 'not_owner');
}

/** رمز تحقق موجود أو جديد (يُحفظ مرة واحدة). */
async function ensureVerifyToken(store, env, cfg, shopId) {
  if (env.META_VERIFY_TOKEN) return { cfg, token: String(env.META_VERIFY_TOKEN) };
  if (cfg.verifyToken) return { cfg, token: cfg.verifyToken };
  const next = { ...cfg, verifyToken: randomId(24), ownerShop: cfg.ownerShop || shopId };
  await store.putServerConfig('meta', next);
  forget(env);
  return { cfg: next, token: next.verifyToken };
}

const originOf = (env, url) => String(env.PUBLIC_ORIGIN || url.origin).replace(/\/+$/, '');

async function view(store, env, url, cfg, token) {
  const app = await metaAppOf(env);
  const origin = originOf(env, url);
  const usage = await store.usageSummary(7);
  const today = usage.days.find((d) => d.day === usage.today)?.total ?? 0;
  return {
    origin,
    host: 'cloudflare-workers',
    meta: {
      ready: !!app,
      source: app?.source ?? null,
      appId: app?.appId ?? null,
      hasSecret: !!app?.appSecret,
      configId: app?.configId ?? null,
      fbLogin: !!app,
    },
    paste: {
      callbackUrl: `${origin}/webhooks/meta`,
      verifyToken: token,
      verifyTokenSource: env.META_VERIFY_TOKEN ? 'env' : 'owner',
      fields: WEBHOOK_FIELDS,
      oauthRedirectUri: `${origin}/oauth/meta/callback`,
      dataDeletionUrl: `${origin}/oauth/meta/data-deletion`,
      deauthorizeUrl: `${origin}/oauth/meta/deauthorize`,
    },
    checks: {
      encKey: /^[0-9a-f]{64}$/i.test(String(env.ENC_KEY ?? '')),
      database: true,
      licenseKey: !!env.LICENSE_PUBLIC_KEY_HEX,
    },
    usage: { ...usage, requestsToday: today },
    limits: FREE_LIMITS,
    dailyLlmCap: Number(env.DAILY_LLM_CAP ?? 0) || null,
    updatedAt: cfg.updatedAt ?? null,
  };
}

/**
 * /api/v1/owner/* — يُستدعى من api.js بعد التحقق من الترخيص.
 * @param {{shopId:string, payload:any}} who
 */
export async function handleOwner(request, url, route, who, deps) {
  const { store, env } = deps;
  let cfg = (await store.getServerConfig('meta')) ?? {};
  assertServerOwner(who, env, cfg);
  // أول مالك يفتح أي جزء من الشاشة يُسجَّل صاحباً للخادم فوراً (لا عند الحفظ فقط):
  // وإلا استطاع مالك آخر قراءة قائمة المحلات أو حذف بياناتها قبل أن يحفظ صاحبه شيئاً.
  if (!ownerAllowList(env).length && !cfg.ownerShop) {
    cfg = { ...cfg, ownerShop: who.shopId };
    await store.putServerConfig('meta', cfg);
    forget(env);
  }

  switch (route) {
    case 'GET /owner/server': {
      const r = await ensureVerifyToken(store, env, cfg, who.shopId);
      return json(await view(store, env, url, r.cfg, r.token));
    }
    case 'PUT /owner/meta-app': {
      if (env.META_APP_ID && env.META_APP_SECRET) {
        throw new HttpError(409, 'مفاتيح ميتا مضبوطة في لوحة Cloudflare وتغلب على هذه الشاشة. احذفها هناك أولاً إن أردت إدارتها من هنا.', 'env_wins');
      }
      let b;
      try {
        b = await request.json();
      } catch {
        throw new HttpError(400, 'JSON غير صالح');
      }
      const appId = String(b.appId ?? '').trim();
      // السرّ اختياري عند التحديث: فارغ = يبقى السرّ المحفوظ (الشاشة لا تعرضه أبداً)
      const typed = String(b.appSecret ?? '').trim();
      const appSecret = typed || (cfg.appId === appId ? cfg.appSecret : '');
      if (!appSecret) throw new HttpError(400, 'الصق App Secret (من لوحة التطبيق ← الإعدادات ← أساسي ← إظهار)');
      const configId = String(b.configId ?? '').trim();
      if (configId && !/^\d{5,25}$/.test(configId)) throw new HttpError(400, 'Configuration ID أرقام فقط، تجده في Facebook Login for Business ← Configurations');
      const chk = await checkMetaApp({ appId, appSecret }, { graph: env.GRAPH_VERSION || 'v21.0', fetchFn: deps.fetchFn });
      if (!chk.ok) throw new HttpError(400, chk.why);
      const next = {
        ...cfg,
        appId,
        appSecret,
        configId: configId || null,
        appName: clip(chk.name ?? '', 120),
        verifyToken: cfg.verifyToken || randomId(24),
        ownerShop: cfg.ownerShop || who.shopId,
        updatedAt: new Date().toISOString(),
      };
      await store.putServerConfig('meta', next);
      forget(env);
      return json({ ok: true, appName: next.appName, ...(await view(store, env, url, next, env.META_VERIFY_TOKEN || next.verifyToken)) });
    }
    case 'POST /owner/verify-token/rotate': {
      if (env.META_VERIFY_TOKEN) throw new HttpError(409, 'رمز التحقق مضبوط في لوحة Cloudflare، غيّره هناك', 'env_wins');
      const next = { ...cfg, verifyToken: randomId(24), ownerShop: cfg.ownerShop || who.shopId, updatedAt: new Date().toISOString() };
      await store.putServerConfig('meta', next);
      forget(env);
      return json({ ok: true, verifyToken: next.verifyToken });
    }
    case 'GET /owner/shops': {
      const now = Date.now();
      const shops = (await store.ownerShops()).map((x) => ({ ...x, ...licenseView(x.licenseUntil, now), self: x.id === who.shopId }));
      return json({
        shops,
        graceDays: PURGE_GRACE_DAYS,
        dbBytes: await store.dbSize().catch(() => null),
        dbLimitBytes: FREE_LIMITS.d1.perDatabaseMb * 1e6,
      });
    }
    case 'POST /owner/shops/purge': {
      let b;
      try {
        b = await request.json();
      } catch {
        throw new HttpError(400, 'JSON غير صالح');
      }
      const shopId = String(b.shopId ?? '');
      if (!shopId || String(b.confirm ?? '') !== shopId) throw new HttpError(400, 'أكّد رقم الحساب قبل الحذف');
      if (shopId === who.shopId) throw new HttpError(400, 'لا يمكن حذف بيانات حساب المالك');
      const row = (await store.ownerShops()).find((x) => x.id === shopId);
      if (!row) throw new HttpError(404, 'لا توجد بيانات لهذا الحساب على الخادم');
      const v = licenseView(row.licenseUntil, Date.now());
      if (!v.purgeable) throw new HttpError(409, v.why, 'not_purgeable');
      await store.purgeShop(shopId);
      return json({ ok: true, freedBytes: row.bytes });
    }
    case 'GET /owner/errors': {
      // 🧯 أخطاء الموظف الذكي في كل المحلات: لهذه الشاشة فقط (لا تيليغرام ولا برنامج المحل)
      const shopId = url.searchParams.get('shop') ?? '';
      return json(await errorReport(store, { days: url.searchParams.get('days'), shopId: clip(shopId, 80), limit: url.searchParams.get('limit') }));
    }
    case 'POST /owner/errors/clear': {
      let b = {};
      try {
        b = await request.json();
      } catch {}
      await clearErrors(store, clip(String(b?.shopId ?? ''), 80));
      return json({ ok: true });
    }
    default:
      throw new HttpError(404, 'مسار غير معروف');
  }
}

/** بعد كم يوم من انتهاء الاشتراك يُسمح بحذف بيانات المحل. */
export const PURGE_GRACE_DAYS = 30;

/** حالة ترخيص محل كما يراها المالك، ومتى يجوز حذف بياناته. */
export function licenseView(until, now = Date.now()) {
  const u = Number(until ?? 0);
  if (until == null) return { license: 'unknown', purgeable: false, why: 'لم يفتح برنامج هذا المحل الخادم منذ التحديث، فلا يُعرف موعد انتهاء اشتراكه' };
  if (u === 0) return { license: 'forever', purgeable: false, why: 'اشتراك بلا انتهاء' };
  if (now <= u) return { license: 'active', purgeable: false, why: 'الاشتراك فعّال' };
  const purgeAt = u + PURGE_GRACE_DAYS * 86400e3;
  if (now < purgeAt) {
    const days = Math.ceil((purgeAt - now) / 86400e3);
    return { license: 'expired', purgeable: false, purgeAt, why: `انتهى الاشتراك، ويُسمح بالحذف بعد ${days} يوم` };
  }
  return { license: 'expired', purgeable: true, purgeAt, why: '' };
}

/** للاختبارات فقط. */
export const _forgetCache = forget;
