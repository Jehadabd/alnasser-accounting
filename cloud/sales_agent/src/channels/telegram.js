// 📣 تنبيه صاحب المحل على تيليجرام (طلب جديد، زبون يطلب موظفاً). بوت المحل نفسه ومحادثته.

export function makeNotifier(secrets, fetchFn = fetch) {
  const token = secrets?.telegramBotToken;
  const chat = secrets?.telegramChatId;
  if (!token || !chat) return async () => false;
  return async (text) => {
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
  };
}
