// 📣 تنبيهات تيليغرام.
//
// طريقتان، والأولى تغلب إن ضُبطت:
//   1) بوت المحل نفسه (توكن + رقم محادثة يكتبهما في البرنامج) — كما كان.
//   2) بوت البرنامج الموحّد (TELEGRAM_BOT_TOKEN في أسرار الخادم): صاحب المحل يضغط «ربط تيليغرام» في البرنامج،
//      يفتح الرابط t.me/<البوت>?start=<رمز>، يضغط «ابدأ» — وانتهى. لا توكن ولا رقم يكتبه.
//
// صاحب البرنامج يربط نفسه بالطريقة نفسها من أداة الأدمن (تنبيهات الرصيد والأخطاء).

export const OWNER_SHOP = '*owner*';

async function tgSend(token, chat, text, fetchFn) {
  try {
    const r = await fetchFn(`https://api.telegram.org/bot${token}/sendMessage`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ chat_id: chat, text: String(text).slice(0, 4000), disable_web_page_preview: true }),
    });
    return r.ok;
  } catch {
    return false;
  }
}

/**
 * يعيد دالة تنبيه async (text) → bool. لا ترمي أبداً.
 * env: لبوت البرنامج (TELEGRAM_BOT_TOKEN)، وsecrets.tgChat رقم محادثة صاحب المحل معه.
 */
export function makeNotifier(secrets, fetchFn = fetch, env = null) {
  const own = secrets?.telegramBotToken && secrets?.telegramChatId;
  if (own) return (text) => tgSend(secrets.telegramBotToken, secrets.telegramChatId, text, fetchFn);
  const bot = env?.TELEGRAM_BOT_TOKEN;
  if (bot && secrets?.tgChat) return (text) => tgSend(bot, secrets.tgChat, text, fetchFn);
  return async () => false;
}

/** حالة التنبيهات للبرنامج. */
export function telegramState(secrets, env) {
  return {
    ownBot: !!(secrets?.telegramBotToken && secrets?.telegramChatId),
    linked: !!secrets?.tgChat,
    linkedName: secrets?.tgName ?? null,
    platformBot: !!env?.TELEGRAM_BOT_TOKEN && !!env?.TELEGRAM_BOT_NAME,
  };
}

/** رابط الربط بضغطة. */
export function linkUrl(env, code) {
  const name = String(env?.TELEGRAM_BOT_NAME ?? '').replace(/^@/, '');
  return name ? `https://t.me/${name}?start=${code}` : null;
}

/** تنبيه صاحب البرنامج (رصيد منخفض، خطأ متكرر). */
export async function notifyOwner(store, env, text, fetchFn = fetch) {
  if (!env?.TELEGRAM_BOT_TOKEN) return false;
  const cfg = (await store.getServerConfig('owner_tg').catch(() => null)) ?? {};
  if (!cfg.chat) return false;
  return tgSend(env.TELEGRAM_BOT_TOKEN, cfg.chat, text, fetchFn);
}

/**
 * ويب هوك بوت البرنامج: POST /webhooks/telegram/<TELEGRAM_WEBHOOK_SECRET>
 * يفهم «/start <رمز>» فقط: يربط المحادثة بالمحل صاحب الرمز. كل ما سواه يُرد عليه بشرح قصير.
 */
export async function telegramWebhook(request, { store, env, fetchFn = fetch }) {
  if (request.method !== 'POST') return new Response('method', { status: 405 });
  // تيليغرام يرسل الرمز السري في هذا الرأس (secret_token عند setWebhook)
  const want = String(env.TELEGRAM_WEBHOOK_SECRET ?? '');
  if (!want || request.headers.get('x-telegram-bot-api-secret-token') !== want) return new Response('forbidden', { status: 403 });
  let u;
  try {
    u = await request.json();
  } catch {
    return new Response('ok');
  }
  const msg = u?.message;
  const chat = msg?.chat?.id;
  if (!chat || msg.chat.type !== 'private') return new Response('ok');
  const bot = env.TELEGRAM_BOT_TOKEN;
  const m = String(msg.text ?? '').match(/^\/start\s+([A-Za-z0-9_-]{6,40})/);
  if (!m) {
    await tgSend(bot, chat, 'أهلاً 👋 هذا بوت تنبيهات «الموظف الذكي». للربط افتح البرنامج ← الموظف الذكي ← التنبيهات ← «ربط تيليغرام».', fetchFn);
    return new Response('ok');
  }
  const shopId = await store.takeTgLink(m[1]);
  if (!shopId) {
    await tgSend(bot, chat, 'انتهت صلاحية رابط الربط. اضغط «ربط تيليغرام» في البرنامج مرة أخرى.', fetchFn);
    return new Response('ok');
  }
  const name = [msg.from?.first_name, msg.from?.last_name].filter(Boolean).join(' ') || msg.from?.username || '';
  if (shopId === OWNER_SHOP) {
    await store.putServerConfig('owner_tg', { chat: String(chat), name, at: Date.now() });
    await tgSend(bot, chat, '✅ تم الربط. ستصلك هنا تنبيهات الخادم (الرصيد، الأخطاء، طلبات واتساب).', fetchFn);
    return new Response('ok');
  }
  const shop = await store.getShop(shopId);
  if (!shop) return new Response('ok');
  const secrets = await store.shopSecrets(shop);
  await store.updateShop(shopId, { secrets: { ...secrets, tgChat: String(chat), tgName: name } });
  await tgSend(bot, chat, `✅ تم ربط تنبيهات «${shop.settings?.shopName || 'محلك'}». ستصلك هنا الطلبات الجديدة، والزبائن الذين ينتظرون ردك، وتنبيهات الاستهلاك.`, fetchFn);
  return new Response('ok');
}
