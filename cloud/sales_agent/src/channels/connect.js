// 🔗 الربط اليدوي المُتحقَّق منه: المحل يلصق توكن فقط، والخادم يكتشف الباقي ويفحصه.
//
// لكل محل تطبيق ميتا خاص به (App ID + App Secret محفوظان في meta_apps)، لأن تطبيقاً واحداً
// لا يصل إلى أرقام وصفحات أعمال أخرى إلا بوصول متقدم (App Review + توثيق النشاط التجاري).
//
// الخطوات: صلاحية التوكن (debug_token) ← نوعه وانتهاؤه ← الصلاحيات ← اكتشاف الرقم/الصفحة
// ← تفعيل الرقم (واتساب) ← اشتراك التطبيق (subscribed_apps) ← فحص ويب هوك التطبيق.
// النتيجة: { ok, platform, externalId, label, token, steps:[{key, ok, title, fix?}], warnings, choices? }

export const REQUIRED_SCOPES = {
  whatsapp: ['whatsapp_business_messaging', 'whatsapp_business_management'],
  facebook: ['pages_messaging', 'pages_manage_metadata'],
  instagram: ['instagram_basic', 'instagram_manage_messages', 'pages_manage_metadata'],
};

const WEBHOOK_OBJECT = { whatsapp: 'whatsapp_business_account', facebook: 'page', instagram: 'instagram' };
const WEBHOOK_FIELDS = { whatsapp: ['messages'], facebook: ['messages', 'message_echoes'], instagram: ['messages'] };
const DAY = 86400;

/** طلب Graph API يعيد {ok, status, data, error} ولا يرمي. */
export function makeGraph({ graph = 'v21.0', fetchFn = fetch } = {}) {
  return async function g(path, { token, method = 'GET', query = {}, body } = {}) {
    const u = new URL(`https://graph.facebook.com/${graph}/${String(path).replace(/^\//, '')}`);
    for (const [k, v] of Object.entries(query)) if (v !== undefined) u.searchParams.set(k, String(v));
    const headers = token ? { authorization: `Bearer ${token}` } : {};
    if (body) headers['content-type'] = 'application/json';
    let r;
    try {
      r = await fetchFn(u.toString(), { method, headers, body: body ? JSON.stringify(body) : undefined });
    } catch (e) {
      return { ok: false, status: 0, data: null, error: { message: String(e?.message ?? e) } };
    }
    let data = null;
    try {
      data = await r.json();
    } catch {}
    const error = data?.error ? { code: data.error.code, subcode: data.error.error_subcode, message: data.error.message } : null;
    return { ok: r.ok && !error, status: r.status, data, error: r.ok && !error ? null : error ?? { message: `HTTP ${r.status}` } };
  };
}

const appToken = (app) => `${app.appId}|${app.appSecret}`;
const metaSays = (res) => (res?.error?.message ? ` (رسالة ميتا: ${String(res.error.message).slice(0, 160)})` : '');

/** يتحقق أن App ID و App Secret صحيحان ويعيد اسم التطبيق. */
export async function checkMetaApp({ appId, appSecret }, { graph, fetchFn } = {}) {
  if (!/^\d{5,20}$/.test(String(appId ?? ''))) return { ok: false, why: 'رقم التطبيق App ID أرقام فقط، تجده أعلى لوحة التطبيق' };
  if (!/^[a-f0-9]{32}$/i.test(String(appSecret ?? ''))) return { ok: false, why: 'App Secret هو 32 حرفاً (أرقام وحروف a-f) من الإعدادات ← أساسي ← إظهار' };
  const g = makeGraph({ graph, fetchFn });
  const r = await g(String(appId), { token: `${appId}|${appSecret}`, query: { fields: 'id,name' } });
  if (!r.ok || String(r.data?.id) !== String(appId)) {
    return { ok: false, why: `ميتا رفضت رقم التطبيق أو السرّ. انسخهما من جديد من الإعدادات ← أساسي${metaSays(r)}` };
  }
  return { ok: true, name: r.data?.name ?? '' };
}

/**
 * @param {{platform:'whatsapp'|'facebook'|'instagram', token:string, externalId?:string, pin?:string}} input
 * @param {{appId:string, appSecret:string, verifyToken?:string, webhookUrl:string, own:boolean}} app
 *   own = تطبيق المحل الخاص (نفحص ويب هوكه)، false = تطبيق الخادم العام (META_APP_*)
 */
export async function connectChannel(input, app, { graph, fetchFn, now = Date.now() } = {}) {
  const g = makeGraph({ graph, fetchFn });
  const platform = String(input.platform ?? '');
  const token = String(input.token ?? '').trim();
  const wantId = String(input.externalId ?? '').trim();
  const steps = [];
  const warnings = [];
  const out = (extra = {}) => ({ ok: false, platform, steps, warnings, ...extra });
  const pass = (key, title) => steps.push({ key, ok: true, title });
  const fail = (key, title, fix) => {
    steps.push({ key, ok: false, title, fix });
    return out();
  };

  if (!REQUIRED_SCOPES[platform]) return fail('platform', 'المنصة غير مدعومة للربط التلقائي', 'اختر واتساب أو فيسبوك أو إنستغرام');
  if (!app?.appId || !app?.appSecret) {
    return fail('app', 'لم يُضبط تطبيق ميتا بعد', 'أدخل App ID و App Secret لتطبيقك أولاً، ثم أعد الربط');
  }
  if (token.length < 20 || /\s/.test(token)) return fail('token', 'التوكن غير مكتمل', 'انسخ التوكن كاملاً من صفحة المستخدم النظامي ← إنشاء رمز، دون مسافات');

  // 1) صلاحية التوكن ولمن صدر
  const dbg = await g('debug_token', { token: appToken(app), query: { input_token: token } });
  const d = dbg.data?.data;
  if (!dbg.ok || !d) return fail('token', 'تعذّر فحص التوكن عند ميتا', `تأكد من الاتصال ومن App Secret${metaSays(dbg)}`);
  if (!d.is_valid) return fail('token', 'التوكن غير صالح أو انتهى أو أُلغي', 'أنشئ توكن جديداً من مستخدم النظام والصقه');
  if (String(d.app_id) !== String(app.appId)) {
    return fail('token', 'هذا التوكن صادر لتطبيق آخر', `أنشئ التوكن من التطبيق نفسه (رقمه ${app.appId}) عند اختيار التطبيق في نافذة إنشاء الرمز`);
  }
  pass('token', 'التوكن صالح وصادر لتطبيقك');

  // 2) نوعه وانتهاؤه
  const exp = Number(d.expires_at ?? 0);
  const type = String(d.type ?? '');
  if (exp > 0 && exp - now / 1000 < DAY) {
    return fail('expiry', 'هذا توكن مؤقت ينتهي خلال ساعات', 'من إعدادات الأعمال ← المستخدمون ← مستخدمو النظام ← إنشاء رمز، اختر مدة «أبداً» (Never)');
  }
  if (exp > 0) {
    const days = Math.max(1, Math.round((exp - now / 1000) / DAY));
    warnings.push(`التوكن ينتهي بعد ${days} يوماً تقريباً وسيتوقف الرد حينها. الأفضل توكن مستخدم نظام بمدة «أبداً»`);
  } else pass('expiry', 'التوكن دائم لا ينتهي');
  if (type && type !== 'SYSTEM_USER' && type !== 'PAGE') warnings.push('التوكن ليس من «مستخدم نظام»؛ قد يتوقف إن غيّر صاحب الحساب كلمة المرور');

  // 3) الصلاحيات
  const scopes = new Set(d.scopes ?? []);
  const missing = REQUIRED_SCOPES[platform].filter((s) => !scopes.has(s));
  if (missing.length) return fail('scopes', `ينقص التوكن صلاحيات: ${missing.join('، ')}`, 'أعد إنشاء التوكن وضع علامة على هذه الصلاحيات في نافذة إنشاء الرمز');
  pass('scopes', 'الصلاحيات المطلوبة موجودة');
  const targets = (scope) => (d.granular_scopes ?? []).find((x) => x.scope === scope)?.target_ids?.map(String) ?? null;

  if (platform === 'whatsapp') return whatsapp({ g, token, wantId, pin: input.pin, app, d, targets, steps, warnings, pass, fail, out });
  return pageBased({ g, platform, token, wantId, app, d, targets, steps, warnings, pass, fail, out });
}

// ───────────────────────── واتساب ─────────────────────────

async function whatsapp({ g, token, wantId, pin, app, targets, steps, warnings, pass, fail, out }) {
  const wabas = targets('whatsapp_business_management') ?? [];
  if (!wabas.length) {
    return fail('discover', 'التوكن لا يصل إلى أي حساب واتساب أعمال', 'في إعدادات الأعمال ← مستخدمو النظام ← إضافة أصول: أضف حساب واتساب للمستخدم النظامي بتحكم كامل، ثم أنشئ توكن جديداً');
  }
  const numbers = [];
  for (const waba of wabas.slice(0, 10)) {
    const r = await g(`${waba}/phone_numbers`, {
      token,
      query: { fields: 'id,display_phone_number,verified_name,status,code_verification_status,quality_rating' },
    });
    if (!r.ok) return fail('discover', 'تعذّرت قراءة أرقام حساب واتساب', `تأكد أن المستخدم النظامي مضاف لحساب واتساب${metaSays(r)}`);
    for (const n of r.data?.data ?? []) numbers.push({ ...n, id: String(n.id), waba: String(waba) });
  }
  if (!numbers.length) return fail('discover', 'لا يوجد رقم هاتف في حساب واتساب أعمال', 'أضف رقم المحل في WhatsApp Manager ← أرقام الهواتف، وتحقق منه بالرمز، ثم أعد الربط');
  let num;
  if (wantId) {
    num = numbers.find((n) => n.id === wantId || digits(n.display_phone_number) === digits(wantId));
    if (!num) return fail('discover', 'هذا الرقم ليس ضمن ما يملكه التوكن', 'اختر رقماً من القائمة، أو أضف الرقم للمستخدم النظامي');
  } else if (numbers.length === 1) num = numbers[0];
  else {
    return out({ needChoice: true, choices: numbers.map((n) => ({ id: n.id, label: `${n.display_phone_number} · ${n.verified_name ?? ''}`.trim() })) });
  }
  pass('discover', `الرقم: ${num.display_phone_number}${num.verified_name ? ` (${num.verified_name})` : ''}`);
  if (num.quality_rating === 'RED') warnings.push('تقييم جودة الرقم أحمر عند ميتا: قد تُحدّ الرسائل');

  // تفعيل الرقم على Cloud API (حالة CONNECTED مطلوبة للإرسال والاستقبال)
  if (String(num.status ?? '').toUpperCase() !== 'CONNECTED') {
    const p = String(pin ?? '').trim();
    if (!/^\d{6}$/.test(p)) {
      return fail('register', 'الرقم غير مفعّل بعد للإرسال عبر الـ API',
        'اكتب رمز PIN من 6 أرقام: إن كان للرقم «تحقق بخطوتين» فاكتب رمزه نفسه، وإلا اختر 6 أرقام جديدة تحفظها. ثم اضغط ربط مرة أخرى');
    }
    const reg = await g(`${num.id}/register`, { token, method: 'POST', body: { messaging_product: 'whatsapp', pin: p } });
    if (!reg.ok) {
      const tooMany = reg.error?.code === 133016;
      return fail('register', tooMany ? 'محاولات تفعيل كثيرة: ميتا أوقفت التفعيل 72 ساعة' : 'رفضت ميتا تفعيل الرقم',
        tooMany ? 'انتظر 3 أيام ثم أعد المحاولة مرة واحدة' : `تأكد من رمز PIN (التحقق بخطوتين) وأن الرقم متحقق منه في WhatsApp Manager${metaSays(reg)}`);
    }
    pass('register', 'فُعّل الرقم على Cloud API');
  } else pass('register', 'الرقم مفعّل');

  // اشتراك التطبيق في حساب واتساب (بدونه لا تصل الرسائل)
  const sub = await g(`${num.waba}/subscribed_apps`, { token, method: 'POST' });
  if (!sub.ok) return fail('subscribe', 'تعذّر اشتراك تطبيقك في حساب واتساب', `تأكد أن للمستخدم النظامي تحكماً كاملاً بحساب واتساب${metaSays(sub)}`);
  pass('subscribe', 'اشترك تطبيقك في رسائل حساب واتساب');

  const hook = await checkAppWebhook(g, app, 'whatsapp');
  if (hook.fail) return fail('webhook', hook.title, hook.fix);
  if (hook.warn) warnings.push(hook.warn);
  else pass('webhook', 'رابط الويب هوك مضبوط في تطبيقك');

  return { ok: true, platform: 'whatsapp', externalId: num.id, label: `واتساب ${num.display_phone_number}`, token, steps, warnings };
}

const digits = (s) => String(s ?? '').replace(/\D/g, '');

// ───────────────────────── فيسبوك وإنستغرام (عبر الصفحة) ─────────────────────────

async function pageBased({ g, platform, token, wantId, app, d, targets, steps, warnings, pass, fail, out }) {
  const ig = platform === 'instagram';
  // توكن صفحة ملصوق مباشرة: الصفحة معروفة
  let pageIds = d.type === 'PAGE' && d.profile_id ? [String(d.profile_id)] : targets('pages_messaging') ?? targets('pages_manage_metadata') ?? [];
  if (!pageIds.length) {
    const me = await g('me/accounts', { token, query: { fields: 'id', limit: 50 } });
    pageIds = (me.data?.data ?? []).map((p) => String(p.id));
  }
  if (!pageIds.length) {
    return fail('discover', 'التوكن لا يصل إلى أي صفحة فيسبوك', 'في إعدادات الأعمال ← مستخدمو النظام ← إضافة أصول: أضف الصفحة بتحكم كامل، ثم أنشئ توكن جديداً');
  }
  const pages = [];
  for (const id of pageIds.slice(0, 25)) {
    const r = await g(id, { token, query: { fields: 'id,name,access_token,instagram_business_account{id,username}' } });
    if (r.ok && r.data?.id) pages.push(r.data);
  }
  const pageToken = (p) => (d.type === 'PAGE' ? token : p.access_token);
  const usable = pages.filter((p) => pageToken(p) && (!ig || p.instagram_business_account?.id));
  if (!usable.length) {
    return fail('discover', ig ? 'لا توجد صفحة مرتبط بها حساب إنستغرام احترافي' : 'التوكن لا يملك إدارة أي صفحة',
      ig ? 'حوّل حساب إنستغرام إلى احترافي (أعمال) واربطه بصفحة فيسبوك من إعدادات الصفحة، ثم أعد الربط'
        : 'أعط المستخدم النظامي تحكماً كاملاً بالصفحة (وليس صلاحية جزئية)، ثم أنشئ توكن جديداً');
  }
  const idOf = (p) => String(ig ? p.instagram_business_account.id : p.id);
  const nameOf = (p) => (ig ? `@${p.instagram_business_account.username ?? p.instagram_business_account.id}` : p.name);
  let page;
  if (wantId) {
    page = usable.find((p) => idOf(p) === wantId || (ig && p.instagram_business_account?.username === wantId.replace(/^@/, '')));
    if (!page) return fail('discover', ig ? 'حساب إنستغرام هذا ليس ضمن ما يملكه التوكن' : 'هذه الصفحة ليست ضمن ما يملكه التوكن', 'اختر من القائمة، أو أضفها للمستخدم النظامي');
  } else if (usable.length === 1) page = usable[0];
  else return out({ needChoice: true, choices: usable.map((p) => ({ id: idOf(p), label: ig ? `${nameOf(p)} · ${p.name}` : p.name })) });
  pass('discover', ig ? `حساب إنستغرام: ${nameOf(page)} (صفحة ${page.name})` : `الصفحة: ${page.name}`);

  const pt = pageToken(page);
  const fields = ig ? 'messages' : 'messages,message_echoes';
  const sub = await g(`${page.id}/subscribed_apps`, { token: pt, method: 'POST', query: { subscribed_fields: fields } });
  if (!sub.ok) return fail('subscribe', 'تعذّر اشتراك تطبيقك في رسائل الصفحة', `يلزم تحكم كامل بالصفحة وصلاحيتا pages_messaging و pages_manage_metadata${metaSays(sub)}`);
  pass('subscribe', 'اشترك تطبيقك في رسائل الصفحة');

  const hook = await checkAppWebhook(g, app, platform);
  if (hook.fail) return fail('webhook', hook.title, hook.fix);
  if (hook.warn) warnings.push(hook.warn);
  else pass('webhook', 'رابط الويب هوك مضبوط في تطبيقك');

  warnings.push('رسائل الزبائن العاديين تصل فقط إذا كان التطبيق «منشوراً» (Live) ونال الوصول المتقدم لصلاحيات الرسائل. جرّب من حساب ليس مديراً في التطبيق');
  return { ok: true, platform, externalId: idOf(page), label: ig ? `إنستغرام ${nameOf(page)}` : `فيسبوك ${page.name}`, token: pt, steps, warnings };
}

// ───────────────────────── ويب هوك التطبيق ─────────────────────────

/**
 * يقرأ اشتراكات التطبيق (GET /{app}/subscriptions بتوكن التطبيق).
 * صفحة فيسبوك: إن لم يكن مضبوطاً نضبطه بالـ API (ميتا ترسل GET للتحقق من رابطنا).
 * واتساب وإنستغرام: يُضبطان من لوحة التطبيق فقط، فنفحص ونشرح.
 */
export async function checkAppWebhook(g, app, platform) {
  if (!app.own) return {}; // تطبيق الخادم العام: ضبطه مرة واحدة من صاحب الخادم
  const object = WEBHOOK_OBJECT[platform];
  const need = WEBHOOK_FIELDS[platform];
  const read = async () => {
    const r = await g(`${app.appId}/subscriptions`, { token: appToken(app) });
    return r.ok ? (r.data?.data ?? []).find((s) => s.object === object) : undefined;
  };
  const isGood = (s) => s && s.active !== false && s.callback_url === app.webhookUrl && need.every((f) => (s.fields ?? []).some((x) => (x.name ?? x) === f));
  let s = await read();
  if (isGood(s)) return {};
  if (platform === 'facebook') {
    await g(`${app.appId}/subscriptions`, {
      token: appToken(app),
      method: 'POST',
      query: { object, callback_url: app.webhookUrl, verify_token: app.verifyToken, fields: need.join(','), include_values: 'true' },
    });
    s = await read();
    if (isGood(s)) return {};
  }
  const where = platform === 'whatsapp' ? 'واتساب ← الإعداد (Configuration)' : platform === 'instagram' ? 'Messenger ← إعدادات إنستغرام ← Webhooks' : 'Messenger ← إعدادات فيسبوك ← Webhooks';
  const fix = `في لوحة تطبيقك ← ${where}: الصق رابط الويب هوك ورمز التحقق كما يظهران في البرنامج، اضغط «تحقق وحفظ»، ثم فعّل الحقل ${need.join(' و ')}`;
  if (!s) return { warn: `لم أستطع التأكد من ضبط الويب هوك في لوحة التطبيق. ${fix}` };
  if (s.callback_url !== app.webhookUrl) return { fail: true, title: 'رابط الويب هوك في تطبيقك ليس رابط الموظف الذكي', fix };
  return { fail: true, title: `الويب هوك غير مفعّل أو ينقصه الحقل ${need.join(' و ')}`, fix };
}
