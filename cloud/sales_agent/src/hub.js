// 📡 الحدث الفوري: Durable Object واحد لكل محل يحفظ اتصالات WebSocket المفتوحة من البرنامج.
//   • البرنامج يفتح GET /api/v1/live (ترخيص موقَّع، مثل باقي الواجهة) ويبقى متصلاً.
//   • عند تسجيل طلب أو تعليق ينتظر، يرسل الخادم {kind} لكل اتصال ← البرنامج يسحب فوراً.
//   • Hibernation API: الاتصال الخامل لا يستهلك وقت تشغيل، و«ping» يُرد عليه «pong» بلا إيقاظ.
// إن لم يُربط HUB (أو تعطل) يبقى الفحص الدوري في البرنامج يعمل كما هو.

export class InboxHub {
  constructor(state) {
    this.state = state;
    try {
      state.setWebSocketAutoResponse(new WebSocketRequestResponsePair('ping', 'pong'));
    } catch {}
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === '/notify') {
      const msg = await request.text();
      let n = 0;
      for (const ws of this.state.getWebSockets()) {
        try {
          ws.send(msg);
          n++;
        } catch {}
      }
      return new Response(String(n));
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

/** يوصل طلب WebSocket الموثَّق إلى غرفة المحل. */
export function openLive(request, env, shopId) {
  if (!env?.HUB) return new Response(JSON.stringify({ error: 'live_off' }), { status: 501, headers: { 'content-type': 'application/json' } });
  if ((request.headers.get('upgrade') || '').toLowerCase() !== 'websocket') {
    return new Response(JSON.stringify({ error: 'expected_websocket' }), { status: 426, headers: { 'content-type': 'application/json' } });
  }
  return env.HUB.get(env.HUB.idFromName(String(shopId))).fetch(request);
}
