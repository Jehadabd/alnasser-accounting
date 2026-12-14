// 📡 الحدث الفوري: Durable Object واحد لكل محل يحفظ اتصالات WebSocket المفتوحة من البرنامج.
//   • البرنامج يفتح GET /api/v1/live (ترخيص موقَّع، مثل باقي الواجهة) ويبقى متصلاً.
//   • عند تسجيل طلب أو تعليق ينتظر، يرسل الخادم {kind} لكل اتصال ← البرنامج يسحب فوراً.
//   • Hibernation API: الاتصال الخامل لا يستهلك وقت تشغيل، و«ping» يُرد عليه «pong» بلا إيقاظ.
// إن لم يُربط HUB (أو تعطل) يبقى الفحص الدوري في البرنامج يعمل كما هو.
//
// ⏳ والغرفة نفسها تحفظ طابور انتظار رسائل المحل التي رفضتها كل النماذج (انظر RETRY_AT في pipeline.js):
//   POST /queue يحفظ الرسالة (واحدة لكل محادثة، والأحدث تغلب) ويضبط المنبّه على أقرب موعد؛
//   alarm() يعيد الرد على ما حان موعده (منبّه Durable Object يتحمل 15 دقيقة، لا 30 ثانية).

import { Store } from './store.js';
import { retryQueued } from './pipeline.js';

const QUEUE_MAX = 200; // سقف رسائل الطابور في المحل الواحد

/** شكل الرسالة المحفوظة في الطابور (لا يُقبل غيره). */
export function validQueueItem(x) {
  const str = (v, n = 300) => typeof v === 'string' && v.length > 0 && v.length <= n;
  return (
    !!x &&
    str(x.convId) &&
    Number.isFinite(Number(x.messageId)) &&
    str(x.platform, 30) &&
    str(x.channelId, 100) &&
    str(x.userId, 100) &&
    (x.mid == null || str(x.mid)) &&
    typeof (x.text ?? '') === 'string' &&
    String(x.text ?? '').length <= 4000 &&
    (x.urls == null || (Array.isArray(x.urls) && x.urls.length <= 3)) &&
    Number.isInteger(x.attempt) &&
    x.attempt >= 0 &&
    Number.isFinite(x.firstAt) &&
    Number.isFinite(x.due)
  );
}

export class InboxHub {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    try {
      state.setWebSocketAutoResponse(new WebSocketRequestResponsePair('ping', 'pong'));
    } catch {}
  }

  broadcast(msg) {
    let n = 0;
    for (const ws of this.state.getWebSockets()) {
      try {
        ws.send(msg);
        n++;
      } catch {}
    }
    return n;
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === '/notify') {
      return new Response(String(this.broadcast(await request.text())));
    }
    if (url.pathname === '/queue' && request.method === 'POST') {
      const item = await request.json().catch(() => null);
      if (!validQueueItem(item)) return new Response('bad item', { status: 400 });
      const key = `q:${item.convId}`;
      if (!(await this.state.storage.get(key))) {
        const n = (await this.state.storage.list({ prefix: 'q:', limit: QUEUE_MAX })).size;
        if (n >= QUEUE_MAX) return new Response('queue full', { status: 503 });
      }
      await this.state.storage.put(key, item);
      await this.schedule();
      return new Response('queued');
    }
    if ((request.headers.get('upgrade') || '').toLowerCase() !== 'websocket') {
      return new Response('expected websocket', { status: 426 });
    }
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server);
    server.send(JSON.stringify({ kind: 'hello' }));
    return new Response(null, { status: 101, webSocket: client });
  }

  /** المنبّه على أقرب موعد في الطابور، أو يُلغى إن فرغ. */
  async schedule() {
    const items = [...(await this.state.storage.list({ prefix: 'q:' })).values()];
    if (!items.length) return this.state.storage.deleteAlarm();
    const at = Math.max(Date.now() + 1000, Math.min(...items.map((i) => Number(i.due))));
    const cur = await this.state.storage.getAlarm();
    if (cur == null || cur > at || cur < Date.now()) await this.state.storage.setAlarm(at);
  }

  /** أدوات الرد داخل الغرفة: نفس Store، والحدث الفوري يُبث مباشرة بلا طلب للغرفة نفسها. */
  deps() {
    const store = new Store(this.env.DB, this.env.ENC_KEY);
    store.onChange = async (_shop, kind) => this.broadcast(JSON.stringify({ kind, at: Date.now() }));
    store.ai = this.env.AI;
    const pending = [];
    store.bg = (p) => pending.push(Promise.resolve(p).catch(() => {}));
    return { store, env: this.env, pending, fetchFn: this.fetchFn ?? fetch };
  }

  async alarm() {
    const items = [...(await this.state.storage.list({ prefix: 'q:' })).values()];
    const now = Date.now();
    const due = items.filter((i) => Number(i.due) <= now + 1000);
    const deps = this.deps();
    await Promise.allSettled(
      due.map(async (item) => {
        const key = `q:${item.convId}`;
        // يُحذف قبل الإعادة: رسالة جديدة فشلت أثناءها تُحفظ مكانه ولا تُمسح
        await this.state.storage.delete(key);
        let r;
        try {
          r = await retryQueued(item, deps);
        } catch (e) {
          // خطأ غير متوقع: تبقى المحاولة التالية بدل أن تضيع الرسالة
          const attempt = item.attempt + 1;
          r = attempt < 4 ? { next: { ...item, attempt, due: Date.now() + 60e3 } } : {};
        }
        if (r?.next && !(await this.state.storage.get(key))) await this.state.storage.put(key, r.next);
      }),
    );
    await Promise.allSettled(deps.pending);
    await this.schedule();
  }

  async webSocketMessage() {}

  async webSocketClose(ws, code) {
    try {
      ws.close(code === 1005 ? 1000 : code, 'bye');
    } catch {}
  }

  async webSocketError(ws) {
    try {
      ws.close(1011, 'error');
    } catch {}
  }
}

/** مُرسل الأحداث لمحل: يُعلَّق على store.onChange. */
export function hubNotifier(env) {
  if (!env?.HUB) return null;
  return async (shopId, kind) => {
    const stub = env.HUB.get(env.HUB.idFromName(String(shopId)));
    await stub.fetch('https://hub/notify', { method: 'POST', body: JSON.stringify({ kind, at: Date.now() }) });
  };
}

/** يحفظ رسالة في طابور انتظار المحل. يرمي إن تعذّر (فيُحوَّل الزبون لموظف بدل أن تضيع رسالته). */
export async function enqueueRetry(env, shopId, item) {
  const stub = env.HUB.get(env.HUB.idFromName(String(shopId)));
  const r = await stub.fetch('https://hub/queue', { method: 'POST', body: JSON.stringify(item) });
  if (!r.ok) throw new Error(`queue ${r.status}: ${await r.text().catch(() => '')}`);
  return true;
}

/** يوصل طلب WebSocket الموثَّق إلى غرفة المحل. */
export function openLive(request, env, shopId) {
  if (!env?.HUB) return new Response(JSON.stringify({ error: 'live_off' }), { status: 501, headers: { 'content-type': 'application/json' } });
  if ((request.headers.get('upgrade') || '').toLowerCase() !== 'websocket') {
    return new Response(JSON.stringify({ error: 'expected_websocket' }), { status: 426, headers: { 'content-type': 'application/json' } });
  }
  return env.HUB.get(env.HUB.idFromName(String(shopId))).fetch(request);
}
