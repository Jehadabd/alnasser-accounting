// رسائل المالك — تطبيق الآيفون (ويب يُضاف إلى الشاشة الرئيسية)
// المحادثات والوسائط تُحفظ هنا في IndexedDB. الخادم مجرد ممر.

const VERSION = '1.10.0';

// المحرك: الخادم نفسه، أو عنوان آخر حين تُستضاف الواجهة وحدها (config.js)
const ENGINE = String(window.OC_ENGINE || '').replace(/\/+$/, '') || location.origin;
const engineUrl = (p) => `${ENGINE}${p}`;

// ───────────────────────── أدوات عامة ─────────────────────────
const $ = (sel, el = document) => el.querySelector(sel);
const app = $('#app');

/** عنصر DOM بنص آمن (لا innerHTML لأي محتوى قادم من واتساب). */
function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'html') el.innerHTML = v; // لثوابتنا فقط (الأيقونات)
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'style') el.style.cssText = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) el.append(c instanceof Node ? c : String(c));
  return el;
}

const svg = (body, box = '0 0 24 24', extra = '') =>
  `<svg viewBox="${box}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" ${extra}>${body}</svg>`;
const I = {
  back: svg('<path d="M9 5l7 7-7 7"/>'),
  gear: svg('<circle cx="12" cy="12" r="3.2"/><path d="M19.4 13.5a7.6 7.6 0 0 0 0-3l2-1.6-2-3.4-2.4 1a7.7 7.7 0 0 0-2.6-1.5L14 2.5h-4l-.4 2.5A7.7 7.7 0 0 0 7 6.5l-2.4-1-2 3.4 2 1.6a7.6 7.6 0 0 0 0 3l-2 1.6 2 3.4 2.4-1a7.7 7.7 0 0 0 2.6 1.5l.4 2.5h4l.4-2.5a7.7 7.7 0 0 0 2.6-1.5l2.4 1 2-3.4z"/>', '0 0 24 24', 'stroke-width="1.7"'),
  chats: svg('<path d="M21 11.5a8.5 8.5 0 0 1-12.4 7.6L3 20.5l1.5-5.1A8.5 8.5 0 1 1 21 11.5z"/>', '0 0 24 24', 'stroke-width="1.7"'),
  search: svg('<circle cx="11" cy="11" r="7"/><path d="M20 20l-3.5-3.5"/>'),
  plus: svg('<path d="M12 5v14M5 12h14"/>'),
  edit: svg('<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M14 6l4 4"/>'),
  camera: svg('<path d="M3 8h3.2l2-3h7.6l2 3H21v12H3z"/><circle cx="12" cy="13.5" r="3.8"/>', '0 0 24 24', 'stroke-width="1.8"'),
  mic: svg('<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21"/>', '0 0 24 24', 'stroke-width="1.8"'),
  send: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3.4 12L20.6 3.5l-3.3 8.5 3.3 8.5z" fill="currentColor"/></svg>',
  trash: svg('<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/>'),
  play: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4.5l13 7.5-13 7.5z" fill="currentColor"/></svg>',
  pause: '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="6" y="4.5" width="4" height="15" rx="1" fill="currentColor"/><rect x="14" y="4.5" width="4" height="15" rx="1" fill="currentColor"/></svg>',
  down: svg('<path d="M12 4v11M7 10l5 5 5-5M5 20h14"/>'),
  doc: svg('<path d="M6 2.5h8l5 5V21.5H6z"/><path d="M14 2.5v5h5"/>', '0 0 24 24', 'stroke-width="1.6"'),
  close: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  reply: svg('<path d="M14 7l5 5-5 5"/><path d="M19 12H9a5 5 0 0 0-5 5v1"/>'),
  person: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="8.5" r="4.5" fill="currentColor"/><path d="M3.5 21a8.5 8.5 0 0 1 17 0z" fill="currentColor"/></svg>',
  group: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="9" cy="8.5" r="3.6" fill="currentColor"/><circle cx="16.5" cy="9.5" r="2.8" fill="currentColor"/><path d="M2 20a7 7 0 0 1 14 0z" fill="currentColor"/><path d="M15.5 20a6.5 6.5 0 0 0-2-4.6 5.5 5.5 0 0 1 8.5 4.6z" fill="currentColor"/></svg>',
  tick: '<svg viewBox="0 0 16 11" aria-hidden="true"><path d="M1.5 6l3 3 7-7.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  ticks: '<svg viewBox="0 0 16 11" aria-hidden="true"><path d="M.8 6l3 3 7-7.5M6 8.6l.6.4 7-7.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  clock: '<svg viewBox="0 0 16 11" aria-hidden="true"><circle cx="8" cy="5.5" r="4.3" fill="none" stroke="currentColor" stroke-width="1.3"/><path d="M8 3.2v2.5h1.8" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>',
  share: svg('<path d="M12 3v12M7 8l5-5 5 5"/><path d="M5 13v7h14v-7"/>'),
  // سهم واتساب المقوّس للتوجيه — يتجه يساراً لأن الواجهة عربية
  fwd: svg('<path d="M10 5L3 11.5l7 6.5"/><path d="M3.5 11.5H13a8 8 0 0 1 8 8v.5"/>'),
  copy: svg('<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>'),
  check: svg('<path d="M5 12.5l4.5 4.5L19 7.5"/>', '0 0 24 24', 'stroke-width="2.6"'),
};

const latinDigits = (s) =>
  String(s || '')
    .replace(/[٠-٩]/g, (d) => d.charCodeAt(0) - 0x660)
    .replace(/[۰-۹]/g, (d) => d.charCodeAt(0) - 0x6f0);
const rid = () => (crypto.randomUUID ? crypto.randomUUID() : Math.random().toString(36).slice(2) + Date.now().toString(36)).replace(/-/g, '');
const hash = (s) => [...String(s)].reduce((a, c) => (a * 31 + c.charCodeAt(0)) | 0, 7) >>> 0;
const COLORS = ['#e17076', '#7bc862', '#65aadd', '#a695e7', '#ee7aae', '#6ec9cb', '#faa774', '#c9a25b', '#5b9bd5', '#d38b5d'];
const colorOf = (s) => COLORS[hash(s) % COLORS.length];
const isGroup = (jid) => String(jid).endsWith('@g.us');
const numOf = (jid) => String(jid || '').split('@')[0].split(':')[0];
const fmtNum = (n) => (n ? `+${n}` : '');

const tf = new Intl.DateTimeFormat('ar', { hour: 'numeric', minute: '2-digit', numberingSystem: 'latn' });
const df = new Intl.DateTimeFormat('ar', { day: 'numeric', month: 'long', year: 'numeric', numberingSystem: 'latn' });
const wf = new Intl.DateTimeFormat('ar', { weekday: 'long' });
const sf = new Intl.DateTimeFormat('ar', { day: 'numeric', month: 'numeric', year: '2-digit', numberingSystem: 'latn' });
const dayStart = (t) => new Date(new Date(t).toDateString()).getTime();
function dayLabel(ts) {
  const d = (dayStart(Date.now()) - dayStart(ts)) / 86400000;
  if (d < 1) return 'اليوم';
  if (d < 2) return 'أمس';
  if (d < 7) return wf.format(ts);
  return df.format(ts);
}
function listTime(ts) {
  const d = (dayStart(Date.now()) - dayStart(ts)) / 86400000;
  if (d < 1) return tf.format(ts);
  if (d < 2) return 'أمس';
  if (d < 7) return wf.format(ts);
  return sf.format(ts);
}
const secs = (n) => `${Math.floor((n || 0) / 60)}:${String(Math.floor(n || 0) % 60).padStart(2, '0')}`;

let toastT = null;
function toast(text, ms = 2600) {
  document.querySelector('.toast')?.remove();
  const el = h('div', { class: 'toast', role: 'status' }, text);
  document.body.append(el);
  clearTimeout(toastT);
  toastT = setTimeout(() => el.remove(), ms);
}

// ───────────────────────── IndexedDB ─────────────────────────
const P = (req) => new Promise((res, rej) => {
  req.onsuccess = () => res(req.result);
  req.onerror = () => rej(req.error);
});

const db = {
  d: null,
  open() {
    return new Promise((res, rej) => {
      const r = indexedDB.open('owner-chat', 1);
      r.onupgradeneeded = () => {
        const d = r.result;
        d.createObjectStore('chats', { keyPath: 'jid' });
        d.createObjectStore('msgs', { keyPath: 'k' }).createIndex('chat_ts', ['chat', 'ts']);
        d.createObjectStore('media', { keyPath: 'k' });
        d.createObjectStore('kv', { keyPath: 'k' });
      };
      r.onsuccess = () => {
        this.d = r.result;
        res();
      };
      r.onerror = () => rej(r.error);
      r.onblocked = () => toast('أغلق النسخ الأخرى من التطبيق');
    });
  },
  /** معاملة واحدة؛ fn تستلم المخازن وتعيد قيمة. */
  async tx(stores, mode, fn) {
    const t = this.d.transaction(stores, mode);
    const done = new Promise((res, rej) => {
      t.oncomplete = res;
      t.onerror = () => rej(t.error);
      t.onabort = () => rej(t.error || new Error('abort'));
    });
    const s = Object.fromEntries([].concat(stores).map((n) => [n, t.objectStore(n)]));
    const out = await fn(s);
    await done;
    return out;
  },
  get: (st, k) => db.tx(st, 'readonly', (s) => P(s[st].get(k))),
  put: (st, v) => db.tx(st, 'readwrite', (s) => void s[st].put(v)),
  del: (st, k) => db.tx(st, 'readwrite', (s) => void s[st].delete(k)),
  all: (st) => db.tx(st, 'readonly', (s) => P(s[st].getAll())),
  count: (st) => db.tx(st, 'readonly', (s) => P(s[st].count())),
  async kv(k, d) {
    const r = await db.get('kv', k);
    return r ? r.v : d;
  },
  setKv: (k, v) => db.put('kv', { k, v }),
  /** آخر limit رسالة في المحادثة قبل beforeTs (بالترتيب الزمني). */
  recent(chat, beforeTs, limit) {
    return db.tx('msgs', 'readonly', (s) => new Promise((res, rej) => {
      const out = [];
      const range = IDBKeyRange.bound([chat, -Infinity], [chat, beforeTs], false, true);
      const r = s.msgs.index('chat_ts').openCursor(range, 'prev');
      r.onsuccess = () => {
        const c = r.result;
        if (!c || out.length >= limit) return res(out.reverse());
        out.push(c.value);
        c.continue();
      };
      r.onerror = () => rej(r.error);
    }));
  },
};

// ───────────────────────── الحالة ─────────────────────────
const S = {
  key: '',
  seq: 0,
  st: {}, // حالة الخادم
  ws: null,
  wsOpen: false,
  synced: false,
  retry: 0,
  chats: new Map(), // jid ⇒ chat
  view: 'home', // home | settings
  open: null, // jid المحادثة المفتوحة
  thread: new Map(), // k ⇒ msg (المحادثة المفتوحة)
  oldest: Infinity,
  hasMore: true,
  filter: 'all',
  q: '',
  reply: null,
  inbox: [],
  chain: Promise.resolve(),
  pendingAck: new Map(),
  urls: new Map(), // k ⇒ objectURL
  loading: new Set(),
  qr: null,
  pairCode: null,
  linking: false,
  backupRev: 0,
  backupAt: 0,
  restoring: false,
  push: 'off',
  elCache: new Map(),
  presence: new Map(), // jid ⇒ { state, lastSeen, who, at }
};

// ───────────────────────── المفتاح والخادم ─────────────────────────
const LOAD_HASH = location.hash; // الرابط كما حُمّلت به الصفحة (قبل أي تعديل)
const standalone = () => window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
const isIOS = () => /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);

function readKey() {
  const m = location.hash.match(/[#&]k=([^&]+)/);
  if (m) {
    const k = decodeURIComponent(m[1]).trim();
    try {
      localStorage.setItem('oc_key', k);
    } catch {
      // التخزين ممنوع ⇒ يبقى في الذاكرة
    }
    // في Safari نُبقي المفتاح في الرابط حتى تحمله «إضافة إلى الشاشة الرئيسية»؛ داخل التطبيق نحذفه
    if (standalone()) history.replaceState(null, '', location.pathname + location.search);
    return k;
  }
  try {
    return localStorage.getItem('oc_key') || '';
  } catch {
    return '';
  }
}

async function api(path, opts = {}) {
  const r = await fetch(engineUrl(path), { ...opts, headers: { 'x-key': S.key, ...(opts.headers || {}) }, cache: 'no-store', referrerPolicy: 'no-referrer' });
  if (r.status === 401) {
    showKeyScreen('المفتاح غير صحيح أو تغيّر في الخادم.');
    throw new Error('bad_key');
  }
  return r;
}
const apiJson = async (path, opts) => (await api(path, opts)).json();

// ───────────────────────── الاتصال الحي ─────────────────────────
function connect() {
  if (!S.key || S.ws) return;
  const u = new URL(ENGINE);
  const ws = new WebSocket(`${u.protocol === 'https:' ? 'wss' : 'ws'}://${u.host}/ws?k=${encodeURIComponent(S.key)}`);
  S.ws = ws;
  S.synced = false;
  ws.onopen = () => {
    S.wsOpen = true;
    S.retry = 0;
    wsSend({ t: 'hello', after: S.seq });
    wsSend({ t: 'vis', v: document.visibilityState === 'visible', dev: deviceId() });
    if (S.open) wsSend({ t: 'watch', jid: S.open });
    render();
  };
  ws.onmessage = (e) => {
    if (S.ws === ws) S.lastMsgAt = Date.now();
    let m;
    try {
      m = JSON.parse(e.data);
    } catch {
      return;
    }
    onServer(m);
  };
  ws.onclose = () => {
    if (S.ws !== ws) return; // اتصال قديم استُبدل عمداً (resume)
    S.ws = null;
    S.wsOpen = false;
    S.synced = false;
    render();
    const wait = [800, 1500, 3000, 6000, 10000][Math.min(S.retry++, 4)];
    setTimeout(() => document.visibilityState === 'visible' && connect(), wait);
  };
  ws.onerror = () => ws.close();
}

// نبضة «أشاهد الآن» كل 8 ثوانٍ: الخادم لا يرسل إشعاراً ما دامت تصله، ويرسله بعد 20 ثانية من انقطاعها
// (الآيفون يجمّد التطبيق فور الخروج، أحياناً قبل أن يصل «أُغلق»).
setInterval(() => {
  if (document.visibilityState === 'visible') wsSend({ t: 'vis', v: true, dev: deviceId() });
}, 8000);
// الخروج من التطبيق: نخبر الخادم فوراً ليبدأ الإشعارات دون انتظار
window.addEventListener('pagehide', () => wsSend({ t: 'vis', v: false, dev: deviceId() }));

function wsSend(o) {
  if (S.ws && S.wsOpen) {
    S.ws.send(JSON.stringify(o));
    return true;
  }
  return false;
}

function onServer(m) {
  switch (m.t) {
    case 'status':
      onStatus(m);
      break;
    case 'batch':
      S.inbox.push(...m.items);
      flushSoon();
      break;
    case 'synced':
      // الخادم رجع لرقم تسلسل أقل مما عندنا (أُعيد تشغيله من نسخة أقدم): نطلب سجله كله من جديد.
      // المكرر لا يُضاف مرتين (كل رسالة بمفتاحها)، وما فاتنا يصل.
      if (typeof m.seq === 'number' && m.seq < S.seq) {
        S.seq = 0;
        db.setKv('seq', 0);
        wsSend({ t: 'hello', after: 0 });
        break;
      }
      S.synced = true;
      flushOutbox();
      render();
      break;
    case 'msg':
    case 'ack':
    case 'name':
    case 'alias':
    case 'read':
      if (S.synced) {
        S.inbox.push(m);
        flushSoon();
      }
      break;
    case 'rev':
      maybeBackup(m.rev);
      break;
    case 'presence':
      S.presence.set(m.jid, { state: m.state, lastSeen: m.lastSeen, who: m.who, at: Date.now() });
      if (S.open === m.jid) paintPresence();
      break;
    case 'sent':
      S.chain = S.chain.then(() => onSent(m)).catch(console.error);
      break;
    case 'forwarded':
      toast(m.ok
        ? `وُجّهت ${m.ok} ${m.ok === 1 ? 'رسالة' : 'رسائل'}${m.failed ? ` — تعذّر ${m.failed}` : ''}${m.skipped ? ` — تُجوهل ${m.skipped} غير متاح` : ''}`
        : 'تعذّر التوجيه — أعد المحاولة');
      break;
    case 'pair':
      S.pairCode = m.code || null;
      if (m.error) toast(m.error === 'bad_phone' ? 'الرقم غير صحيح — اكتبه مع رمز الدولة' : 'تعذّر طلب الرمز');
      render();
      break;
    case 'error':
      S.chain = S.chain.then(() => onOpError(m)).catch(console.error);
      break;
    default:
      break;
  }
}

let flushT = null;
function flushSoon() {
  if (flushT) return;
  flushT = setTimeout(() => {
    flushT = null;
    const items = S.inbox.splice(0).sort((a, b) => a.seq - b.seq);
    if (items.length) S.chain = S.chain.then(() => applyBatch(items)).catch((e) => {
      console.error(e);
      toast('هنا وقع خطأ في حفظ الرسائل على الجهاز — أعد فتح التطبيق');
    });
  }, 40);
}

// ───────────────────────── تطبيق الأحداث ─────────────────────────
function previewOf(m) {
  if (m.deleted) return '🚫 حُذفت هذه الرسالة';
  switch (m.type) {
    case 'text': return m.text || '';
    case 'image': return `📷 ${m.caption || 'صورة'}`;
    case 'video': return `🎥 ${m.caption || 'فيديو'}`;
    case 'ptt': return `🎤 رسالة صوتية${m.seconds ? ` (${secs(m.seconds)})` : ''}`;
    case 'audio': return '🎵 ملف صوتي';
    case 'sticker': return '🩷 ملصق';
    case 'document': return `📄 ${m.fileName || 'ملف'}`;
    default: return '';
  }
}

function chatOf(jid) {
  let c = S.chats.get(jid);
  if (!c) {
    c = { jid, name: null, ts: 0, last: null, unread: 0 };
    S.chats.set(jid, c);
  }
  return c;
}

function touchChat(c, m, { countUnread }) {
  if (m.ts >= (c.ts || 0)) {
    c.ts = m.ts;
    c.last = { id: m.id, text: previewOf(m), fromMe: m.fromMe, status: m.status || 0, author: m.authorName || null };
  }
  if (countUnread) c.unread = (c.unread || 0) + 1;
}

const viewingChat = (jid) => S.open === jid && document.visibilityState === 'visible';

async function applyBatch(items) {
  let last = S.seq;
  const touched = new Set();
  const autoDl = [];
  let banner = null;
  await db.tx(['msgs', 'chats'], 'readwrite', async ({ msgs, chats }) => {
    for (const ev of items) {
      if (!(ev.seq > last)) continue;
      last = ev.seq;
      if (ev.t === 'alias') {
        // محادثة وصلت بمعرّف LID ثم عُرف رقمها: ننقل رسائلها إلى محادثة الرقم
        const { from, to } = ev;
        if (!from || !to || from === to) continue;
        const moved = await P(msgs.index('chat_ts').getAll(IDBKeyRange.bound([from, -Infinity], [from, Infinity])));
        for (const r of moved) {
          msgs.delete(r.k);
          const k2 = `${to}|${r.id}`;
          if (!(await P(msgs.count(k2)))) msgs.put({ ...r, chat: to, k: k2 });
        }
        const fc = S.chats.get(from);
        if (fc) {
          const tc = chatOf(to);
          if (fc.last && (fc.ts || 0) >= (tc.ts || 0)) {
            tc.last = fc.last;
            tc.ts = fc.ts;
          }
          tc.unread = (tc.unread || 0) + (fc.unread || 0);
          if (!tc.name && fc.name) tc.name = fc.name;
          chats.put(tc);
          chats.delete(from);
          S.chats.delete(from);
        }
        if (S.open === from) S.reopen = to;
        touched.add(to);
        continue;
      }
      if (ev.t === 'read') {
        // قُرئت على جهاز آخر أو على الهاتف: نعلّم رسائلها مقروءة ونعيد عدّ ما بعد آخر ما قُرئ
        const c = S.chats.get(ev.chat);
        let upTo = ev.all ? Infinity : Number(ev.upTo) || 0;
        for (const id of (ev.ids || []).slice(0, 300)) {
          const k = `${ev.chat}|${id}`;
          const m = S.thread.get(k) || (await P(msgs.get(k)));
          if (!m || m.fromMe) continue;
          if (m.ts > upTo) upTo = m.ts;
          if (!m.rd) {
            m.rd = true;
            msgs.put(m);
            if (S.open === ev.chat) S.thread.set(k, m);
          }
        }
        if (!c || !c.unread || !upTo) continue;
        if (upTo >= (c.ts || 0)) c.unread = 0;
        else {
          const after = await P(msgs.index('chat_ts').getAll(IDBKeyRange.bound([ev.chat, upTo], [ev.chat, Infinity], true, false)));
          c.unread = Math.min(c.unread, after.filter((m) => !m.fromMe && !m.rd).length);
        }
        chats.put(c);
        touched.add(ev.chat);
        continue;
      }
      if (ev.t === 'name') {
        const c = chatOf(ev.jid);
        c.name = ev.name;
        chats.put(c);
        touched.add(ev.jid);
      } else if (ev.t === 'ack') {
        const k = `${ev.chat}|${ev.id}`;
        const m = S.thread.get(k) || (await P(msgs.get(k)));
        if (!m) {
          S.pendingAck.set(k, Math.max(ev.s, S.pendingAck.get(k) || 0));
          continue;
        }
        if ((m.status || 0) >= ev.s) continue;
        m.status = ev.s;
        msgs.put(m);
        if (S.open === m.chat) S.thread.set(k, m);
        const c = S.chats.get(m.chat);
        if (c?.last?.id === m.id) {
          c.last.status = ev.s;
          chats.put(c);
        }
        touched.add(m.chat);
      } else if (ev.t === 'msg') {
        const m = ev.m;
        if (m.type === 'reaction' || m.type === 'revoke') {
          const k = `${m.chat}|${m.target}`;
          const t = S.thread.get(k) || (await P(msgs.get(k)));
          if (!t) continue;
          if (m.type === 'reaction') {
            t.reacts = { ...(t.reacts || {}) };
            const who = m.fromMe ? 'me' : m.author || m.chat;
            if (m.emoji) t.reacts[who] = m.emoji;
            else delete t.reacts[who];
          } else {
            Object.assign(t, { deleted: true, text: '', caption: '', media: false });
            if (S.urls.has(k)) URL.revokeObjectURL(S.urls.get(k)), S.urls.delete(k);
            const c = S.chats.get(t.chat);
            if (c?.last?.id === t.id) {
              c.last.text = previewOf(t);
              chats.put(c);
            }
          }
          msgs.put(t);
          if (S.open === t.chat) S.thread.set(k, t);
          touched.add(t.chat);
          continue;
        }
        const k = `${m.chat}|${m.id}`;
        if (S.thread.has(k) || (await P(msgs.count(k)))) continue;
        // ما أرسله هذا الجهاز نفسه: عنده نسخته المؤقتة، و«sent» يحوّلها (لا نكررها)
        if (m.sentTemp && (S.thread.has(`${m.chat}|${m.sentTemp}`) || (await P(msgs.count(`${m.chat}|${m.sentTemp}`))))) continue;
        const rec = { ...m, k, status: m.fromMe ? Math.max(1, S.pendingAck.get(k) || 0) : 0, rd: !!ev.history || m.fromMe };
        S.pendingAck.delete(k);
        msgs.put(rec);
        const c = chatOf(m.chat);
        touchChat(c, rec, { countUnread: !m.fromMe && !ev.history && !viewingChat(m.chat) });
        if (!m.fromMe && !c.name && m.authorName && !m.author) c.name = m.authorName;
        chats.put(c);
        if (S.open === m.chat) S.thread.set(k, rec);
        touched.add(m.chat);
        if (!ev.history && rec.media && ['image', 'ptt', 'audio', 'sticker'].includes(rec.type)) autoDl.push(rec);
        if (!ev.history && !m.fromMe && S.open !== m.chat) banner = rec;
      }
    }
  });
  S.seq = last;
  await db.setKv('seq', last);
  wsSend({ t: 'ackq', upTo: last });
  if (S.reopen) {
    const j = S.reopen;
    S.reopen = null;
    S.open = null;
    openChat(j);
  }
  if (S.open && touched.has(S.open)) markRead();
  render();
  badge();
  if (banner && S.open && document.visibilityState === 'visible') inAppBanner(banner);
  for (const m of autoDl) loadMedia(m).catch(() => {});
}

/** إشعار داخل التطبيق حين تصل رسالة لمحادثة أخرى (كما في واتساب). */
function inAppBanner(m) {
  document.querySelector('.in-banner')?.remove();
  const el = h('button', { class: 'in-banner', onclick: () => { el.remove(); openChat(m.chat); } },
    avatarEl(m.chat, 'sm'),
    h('span', { class: 'in-banner-t' },
      h('b', {}, displayName(m.chat)),
      h('span', {}, `${isGroup(m.chat) && m.authorName ? `${m.authorName}: ` : ''}${previewOf(m)}`)));
  document.body.append(el);
  navigator.vibrate?.(15);
  setTimeout(() => el.remove(), 4000);
}

async function onSent({ temp, id, ts, chat }) {
  await dropOutbox(temp);
  const tk = `${chat}|${temp}`;
  const k = `${chat}|${id}`;
  const old = S.thread.get(tk) || (await db.get('msgs', tk));
  if (!old) return;
  const m = { ...old, k, id, ts: ts || old.ts, status: Math.max(1, S.pendingAck.get(k) || 0), temp: false };
  S.pendingAck.delete(k);
  await db.tx(['msgs', 'chats'], 'readwrite', async ({ msgs, chats }) => {
    msgs.delete(tk);
    msgs.put(m);
    const c = chatOf(chat);
    if (c.last?.id === temp) c.last = { ...c.last, id, status: m.status };
    chats.put(c);
  });
  if (S.thread.has(tk)) {
    S.thread.delete(tk);
    S.thread.set(k, m);
    S.elCache.delete(tk);
  }
  render();
}

async function onOpError(m) {
  if (m.op === 'send' && m.temp) {
    await dropOutbox(m.temp);
    await setStatus(m.temp, -1);
    toast(errText(m.error));
  } else if (m.op === 'link' || m.op === 'pair') {
    S.linking = false;
    toast(errText(m.error));
    render();
  } else {
    toast(errText(m.error));
  }
}

function errText(e) {
  return (
    {
      not_linked: 'الحساب غير مرتبط بعد',
      not_connected: 'واتساب غير متصل حالياً — أعد المحاولة بعد قليل',
      bad_chat: 'رقم المحادثة غير صحيح',
      bad_text: 'الرسالة فارغة أو طويلة جداً',
      nothing_to_forward: 'هذه الرسائل لا يمكن توجيهها (وسائط قديمة لم يعد الخادم يعرفها)',
      no_targets: 'اختر محادثة واحدة على الأقل',
      too_large: 'الملف أكبر من 64 ميغابايت',
      ffmpeg_missing: 'محوّل الصوت غير موجود على الخادم',
    }[e] || `تعذّر التنفيذ (${e || 'خطأ'})`
  );
}

async function setStatus(temp, s) {
  for (const [k, m] of S.thread) {
    if (m.id === temp) {
      m.status = s;
      await db.put('msgs', m);
      S.elCache.delete(k);
    }
  }
  render();
}

// ───────────────────────── الإرسال ─────────────────────────
async function outbox() {
  return db.kv('outbox', []);
}
async function dropOutbox(temp) {
  const o = await outbox();
  const n = o.filter((x) => x.temp !== temp);
  if (n.length !== o.length) await db.setKv('outbox', n);
}
async function flushOutbox() {
  for (const x of await outbox()) wsSend({ t: 'send', chat: x.chat, text: x.text, temp: x.temp, quoted: x.quoted || undefined });
}

function quoteOf(m) {
  if (!m) return null;
  return { id: m.id, fromMe: m.fromMe, author: m.author || undefined, text: previewOf(m).slice(0, 200) };
}

async function addLocal(m) {
  const k = `${m.chat}|${m.id}`;
  const rec = { ...m, k, fromMe: true, ts: Date.now(), status: 0, temp: true, rd: true };
  const c = chatOf(m.chat);
  touchChat(c, rec, { countUnread: false });
  await db.tx(['msgs', 'chats'], 'readwrite', ({ msgs, chats }) => {
    msgs.put(rec);
    chats.put(c);
  });
  if (S.open === m.chat) S.thread.set(k, rec);
  stickBottom = true;
  render();
  return rec;
}

async function sendText(text) {
  const chat = S.open;
  text = text.replace(/\s+$/, '');
  if (!chat || !text.trim()) return;
  const temp = `t${rid()}`;
  const quoted = quoteOf(S.reply);
  S.reply = null;
  await addLocal({ id: temp, chat, type: 'text', text, quoted: quoted?.id || null });
  const o = await outbox();
  o.push({ temp, chat, text, quoted });
  await db.setKv('outbox', o);
  wsSend({ t: 'send', chat, text, temp, quoted: quoted || undefined });
}

async function sendFile(type, blob, { caption = '', name = '', seconds = 0 } = {}) {
  const chat = S.open;
  if (!chat) return;
  if (blob.size > 64 * 1024 * 1024) return toast('الملف أكبر من 64 ميغابايت');
  const temp = `t${rid()}`;
  const mime = blob.type || 'application/octet-stream';
  const tk = `${chat}|${temp}`;
  await db.put('media', { k: tk, blob, at: Date.now() });
  await addLocal({ id: temp, chat, type, caption, mime, media: true, fileName: name, seconds, size: blob.size });
  await uploadFile(tk);
}

async function uploadFile(tk) {
  const m = S.thread.get(tk) || (await db.get('msgs', tk));
  const media = await db.get('media', tk);
  if (!m || !media) return;
  if (m.status === -1) {
    m.status = 0;
    await db.put('msgs', m);
    S.elCache.delete(tk);
    render();
  }
  try {
    const qs = new URLSearchParams({ chat: m.chat, type: m.type, temp: m.id, caption: m.caption || '', name: m.fileName || '' });
    const r = await api(`/api/send?${qs}`, { method: 'POST', body: media.blob, headers: { 'content-type': media.blob.type || 'application/octet-stream' } });
    const j = await r.json();
    if (!j.ok) throw new Error(j.error);
    const k = `${m.chat}|${j.id}`;
    await db.put('media', { ...media, k });
    await db.del('media', tk);
    if (S.urls.has(tk)) S.urls.set(k, S.urls.get(tk)), S.urls.delete(tk);
    await onSent({ temp: m.id, id: j.id, ts: j.ts, chat: m.chat });
    mediaDone([j.id]);
  } catch (e) {
    if (e.message === 'bad_key') return;
    await setStatus(m.id, -1);
    toast(errText(e.message));
  }
}

let doneIds = [];
let doneT = null;
function mediaDone(ids) {
  doneIds.push(...ids);
  clearTimeout(doneT);
  doneT = setTimeout(() => {
    const ids2 = doneIds.splice(0);
    api('/api/media-done', { method: 'POST', body: JSON.stringify({ ids: ids2 }), headers: { 'content-type': 'application/json' } }).catch(() => doneIds.push(...ids2));
  }, 1500);
}

/** الصور تُصغّر قبل الرفع (كما يفعل واتساب): أقصى ضلع 1600 وجودة 0.82. */
async function shrinkImage(file) {
  if (!/^image\/(jpeg|png|heic|heif|webp)$/i.test(file.type) || file.size < 350 * 1024) return file;
  try {
    const bmp = await createImageBitmap(file, { imageOrientation: 'from-image' });
    const scale = Math.min(1, 1600 / Math.max(bmp.width, bmp.height));
    const c = document.createElement('canvas');
    c.width = Math.round(bmp.width * scale);
    c.height = Math.round(bmp.height * scale);
    c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
    const out = await new Promise((r) => c.toBlob(r, 'image/jpeg', 0.82));
    return out && out.size < file.size ? out : file;
  } catch {
    return file;
  }
}

// ───────────────────────── الوسائط ─────────────────────────
async function mediaUrl(m) {
  if (S.urls.has(m.k)) return S.urls.get(m.k);
  const rec = await db.get('media', m.k);
  if (!rec) return null;
  const u = URL.createObjectURL(rec.blob);
  S.urls.set(m.k, u);
  return u;
}

async function loadMedia(m) {
  const have = await mediaUrl(m);
  if (have || m.deleted || !m.media || m.temp) return have;
  if (S.loading.has(m.k)) return null;
  S.loading.add(m.k);
  S.elCache.delete(m.k);
  render();
  try {
    // المرجع المحفوظ مع الرسالة يسمح بإعادة التنزيل بعد أن ينساها الخادم أو بعد حذف الملف من الجهاز
    const r = m.ref
      ? await api('/api/media', { method: 'POST', body: JSON.stringify({ id: m.id, ref: m.ref }), headers: { 'content-type': 'application/json' } })
      : await api(`/api/media?id=${encodeURIComponent(m.id)}`);
    if (r.status === 404) {
      m.gone = true;
      await db.put('msgs', m);
      return null;
    }
    if (m.gone) {
      m.gone = false;
      await db.put('msgs', m);
    }
    if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || r.status);
    const blob = await r.blob();
    await db.put('media', { k: m.k, blob, at: Date.now() });
    mediaDone([m.id]);
    return await mediaUrl(m);
  } catch (e) {
    if (e.message !== 'bad_key') toast(`تعذّر تنزيل الوسائط (${errText(e.message)})`);
    return null;
  } finally {
    S.loading.delete(m.k);
    S.elCache.delete(m.k);
    render();
  }
}

// صوت واحد يعمل في كل وقت (كما في واتساب)
const player = { audio: new Audio(), k: null, rate: 1 };
player.audio.preload = 'auto';
player.audio.addEventListener('timeupdate', () => paintVoice());
player.audio.addEventListener('ended', () => {
  const was = player.k;
  player.k = null;
  paintVoice();
  playNextVoice(was);
});
player.audio.addEventListener('pause', () => paintVoice());
player.audio.addEventListener('play', () => paintVoice());

async function toggleVoice(m) {
  if (player.k === m.k) {
    if (player.audio.paused) player.audio.play();
    else player.audio.pause();
    return;
  }
  const u = (await mediaUrl(m)) || (await loadMedia(m));
  if (!u) return;
  player.k = m.k;
  player.audio.src = u;
  player.audio.playbackRate = player.rate;
  try {
    await player.audio.play();
  } catch {
    toast('لم يبدأ التشغيل — تأكد أن زر الصامت في الآيفون مطفأ');
  }
}

function playNextVoice(prevK) {
  const list = sortedThread();
  const i = list.findIndex((m) => m.k === prevK);
  const next = list[i + 1];
  if (next && next.type === 'ptt' && !next.fromMe) toggleVoice(next);
}

function paintVoice() {
  for (const el of document.querySelectorAll('.voice[data-k]')) {
    const on = el.dataset.k === player.k;
    const playing = on && !player.audio.paused;
    const btn = el.querySelector('.play');
    const want = playing ? 'pause' : 'play';
    if (btn.dataset.i !== want) {
      btn.dataset.i = want;
      btn.innerHTML = I[want];
      btn.setAttribute('aria-label', playing ? 'إيقاف مؤقت' : 'تشغيل');
    }
    const d = player.audio.duration;
    const p = on && d ? player.audio.currentTime / d : 0;
    const bars = el.querySelectorAll('.track i');
    bars.forEach((b, i) => b.classList.toggle('on', i / bars.length < p));
    const sec = el.querySelector('.secs');
    if (on && d) sec.textContent = secs(player.audio.currentTime || d);
    else sec.textContent = secs(Number(el.dataset.s) || 0);
  }
}

// ───────────────────────── تسجيل البصمة ─────────────────────────
// MediaRecorder أولاً (AAC في الآيفون). في التطبيق المضاف للشاشة الرئيسية عطل معروف في iOS
// يمنعه أحياناً من البدء بعد إعادة الفتح، فنسجّل احتياطياً بـ Web Audio إلى WAV والخادم يحوّل.
class Recorder {
  constructor() {
    this.chunks = [];
    this.pcm = [];
    this.mode = null;
    this.t0 = 0;
    this.AC = window.AudioContext || window.webkitAudioContext;
    this.ctx = this.AC ? new this.AC() : null; // يُنشأ داخل لمسة المستخدم (شرط iOS)
  }

  async start() {
    this.stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } });
    this.t0 = Date.now();
    const type = ['audio/mp4;codecs=mp4a.40.2', 'audio/mp4', 'audio/webm;codecs=opus', 'audio/webm', 'audio/ogg;codecs=opus'].find(
      (t) => window.MediaRecorder && MediaRecorder.isTypeSupported(t),
    );
    if (type) {
      try {
        this.rec = new MediaRecorder(this.stream, { mimeType: type, audioBitsPerSecond: 48000 });
        this.type = type.split(';')[0];
        this.rec.ondataavailable = (e) => e.data?.size && this.chunks.push(e.data);
        this.rec.start(250);
        this.mode = 'mr';
        // إن لم تصل بيانات خلال ثانية ونصف ⇒ المسار الاحتياطي
        setTimeout(() => {
          if (this.mode === 'mr' && !this.chunks.length && this.rec.state !== 'inactive') {
            try {
              this.rec.stop();
            } catch {
              // لا شيء
            }
            this.rec = null;
            this.startWav();
          }
        }, 1500);
        return;
      } catch {
        this.rec = null;
      }
    }
    this.startWav();
  }

  startWav() {
    if (!this.ctx) throw new Error('no_audio');
    this.mode = 'wav';
    this.ctx.resume?.();
    this.src = this.ctx.createMediaStreamSource(this.stream);
    this.proc = this.ctx.createScriptProcessor(4096, 1, 1);
    this.proc.onaudioprocess = (e) => this.pcm.push(new Float32Array(e.inputBuffer.getChannelData(0)));
    this.src.connect(this.proc);
    this.proc.connect(this.ctx.destination);
  }

  get seconds() {
    return Math.round((Date.now() - this.t0) / 1000);
  }

  async stop() {
    let blob;
    if (this.mode === 'mr' && this.rec) {
      await new Promise((res) => {
        this.rec.onstop = res;
        this.rec.stop();
      });
      blob = new Blob(this.chunks, { type: this.type });
    } else if (this.mode === 'wav') {
      blob = this.wav();
    }
    this.cleanup();
    if (!blob || blob.size < 1200) throw new Error('empty');
    return blob;
  }

  wav() {
    const rate = this.ctx.sampleRate;
    const target = 16000;
    const total = this.pcm.reduce((a, b) => a + b.length, 0);
    const ratio = rate / target;
    const n = Math.floor(total / ratio);
    const buf = new ArrayBuffer(44 + n * 2);
    const v = new DataView(buf);
    const w = (o, s) => [...s].forEach((c, i) => v.setUint8(o + i, c.charCodeAt(0)));
    w(0, 'RIFF');
    v.setUint32(4, 36 + n * 2, true);
    w(8, 'WAVEfmt ');
    v.setUint32(16, 16, true);
    v.setUint16(20, 1, true);
    v.setUint16(22, 1, true);
    v.setUint32(24, target, true);
    v.setUint32(28, target * 2, true);
    v.setUint16(32, 2, true);
    v.setUint16(34, 16, true);
    w(36, 'data');
    v.setUint32(40, n * 2, true);
    const flat = new Float32Array(total);
    let o = 0;
    for (const c of this.pcm) flat.set(c, o), (o += c.length);
    for (let i = 0; i < n; i++) {
      const s = Math.max(-1, Math.min(1, flat[Math.floor(i * ratio)]));
      v.setInt16(44 + i * 2, s < 0 ? s * 0x8000 : s * 0x7fff, true);
    }
    return new Blob([buf], { type: 'audio/wav' });
  }

  cleanup() {
    try {
      this.proc?.disconnect();
      this.src?.disconnect();
    } catch {
      // لا شيء
    }
    this.stream?.getTracks().forEach((t) => t.stop()); // ضروري في iOS حتى يعمل الميكروفون في المرة التالية
    this.ctx?.close?.().catch(() => {});
    this.mode = null;
  }
}

let recorder = null;
let recTimer = null;

async function startRecording() {
  if (recorder) return;
  if (!navigator.mediaDevices?.getUserMedia) return toast('هذا الجهاز لا يسمح بالتسجيل هنا');
  const r = new Recorder();
  recorder = r;
  try {
    await r.start();
  } catch (e) {
    r.cleanup();
    recorder = null;
    toast(
      e?.name === 'NotAllowedError'
        ? 'اسمح بالميكروفون: الإعدادات ← Safari ← الميكروفون'
        : 'الميكروفون لا يستجيب — أغلق التطبيق من مبدّل التطبيقات وافتحه من جديد (عطل معروف في iOS)',
      5000,
    );
    return;
  }
  navigator.vibrate?.(30);
  setTyping('recording');
  render();
  recTimer = setInterval(() => {
    const t = $('.rec .t');
    if (t && recorder) t.textContent = secs(recorder.seconds);
  }, 250);
}

async function stopRecording(send) {
  const r = recorder;
  recorder = null;
  clearInterval(recTimer);
  setTyping(null);
  if (!r) return;
  const seconds = r.seconds;
  if (!send) {
    r.cleanup();
    render();
    return;
  }
  render();
  try {
    const blob = await r.stop();
    if (seconds < 1) return toast('التسجيل قصير جداً');
    await sendFile('ptt', blob, { seconds });
  } catch {
    toast('لم يُسجَّل صوت — أعد المحاولة');
  }
}

// ───────────────────────── القراءة والإشعار والشارة ─────────────────────────
async function markRead() {
  const jid = S.open;
  if (!jid || document.visibilityState !== 'visible') return;
  const items = [];
  let upTo = 0;
  for (const m of S.thread.values()) {
    if (!m.fromMe && !m.rd) {
      items.push({ id: m.id, author: m.author || undefined });
      if (m.ts > upTo) upTo = m.ts;
      m.rd = true;
      db.put('msgs', m);
    }
  }
  const c = S.chats.get(jid);
  const had = !!c?.unread;
  if (c && c.unread) {
    c.unread = 0;
    await db.put('chats', c);
    badge();
  }
  // يصل الخادمَ فيعلّمها مقروءة في واتساب، ويخبر بقية أجهزة الحساب فتزول «غير مقروءة» عندها أيضاً
  if (items.length || had) wsSend({ t: 'read', chat: jid, items, upTo: upTo || c?.ts || 0 });
}

function badge() {
  const n = [...S.chats.values()].reduce((a, c) => a + (c.unread ? 1 : 0), 0);
  try {
    if (n) navigator.setAppBadge?.(n);
    else navigator.clearAppBadge?.();
  } catch {
    // غير مدعوم
  }
}

const b64u = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (s.length % 4)) % 4)), (c) => c.charCodeAt(0));

async function loadLogs() {
  try {
    const r = await apiJson('/api/logs');
    S.logs = (r.lines || []).slice(-150).reverse().join('\n') || 'السجل فارغ';
  } catch (e) {
    S.logs = `تعذّر جلب السجل (${e.message || e})`;
  }
  render(true);
}

/** إشعار تجريبي من الخادم: يثبت أن السلسلة كلها تعمل (الخادم ← Apple ← الآيفون). */
async function testPush() {
  try {
    await enablePush(false); // يجدّد الاشتراك إن تغيّر
    const r = await apiJson('/api/push-test?delay=6', { method: 'POST' });
    if (!r.ok) return toast(r.error === 'no_subs' ? 'لا اشتراك على الخادم — اضغط تفعيل الإشعارات' : 'تعذّر الاختبار', 5000);
    toast('اخرج إلى الشاشة الرئيسية الآن — يصل الإشعار بعد 6 ثوانٍ', 5000);
  } catch (e) {
    toast(`تعذّر الاختبار (${e.message || e})`);
  }
}

function lsGet(k) {
  try {
    return localStorage.getItem(k);
  } catch {
    return null;
  }
}
function lsSet(k, v) {
  try {
    localStorage.setItem(k, v);
  } catch {}
}
function deviceId() {
  let d = lsGet('oc_dev');
  if (!d) {
    d = Array.from(crypto.getRandomValues(new Uint8Array(9)), (b) => b.toString(16).padStart(2, '0')).join('');
    lsSet('oc_dev', d);
  }
  return d;
}

/** مفتاح الإشعارات العام للخادم، يُحفظ قبل أن يحتاجه زر التفعيل. */
async function prefetchVapid() {
  try {
    const { key } = await apiJson('/api/vapid');
    if (key) lsSet('oc_vapid_pub', key);
    return key;
  } catch {
    return lsGet('oc_vapid_pub');
  }
}

async function enablePush(fromTap) {
  if (!('serviceWorker' in navigator) || !('PushManager' in window) || !window.Notification) {
    if (fromTap) toast(isIOS() && !standalone() ? 'أضف التطبيق إلى الشاشة الرئيسية أولاً، ثم افتحه من أيقونته' : 'هذا المتصفح لا يدعم الإشعارات');
    S.push = 'unsupported';
    return render();
  }
  try {
    // آبل: الاشتراك يجب أن يأتي مباشرة من لمسة المستخدم — فلا ننتظر الشبكة قبله.
    // مفتاح الخادم محفوظ مسبقاً (prefetchVapid عند الفتح)؛ يُجلب هنا فقط إن لم يكن محفوظاً.
    if (fromTap && Notification.permission === 'default') await Notification.requestPermission();
    if (Notification.permission !== 'granted') {
      S.push = Notification.permission === 'denied' ? 'denied' : 'off';
      if (fromTap && S.push === 'denied') toast('الإشعارات ممنوعة: الإعدادات ← الإشعارات ← رسائل المالك', 4500);
      return render();
    }
    const reg = await navigator.serviceWorker.ready;
    // من اللمسة: المحفوظ فوراً · عند الفتح (بلا لمسة): الأحدث من الخادم
    const key = fromTap ? lsGet('oc_vapid_pub') || (await prefetchVapid()) : (await prefetchVapid()) || lsGet('oc_vapid_pub');
    let sub = await reg.pushManager.getSubscription();
    // مفتاح الخادم تغيّر (خادم جديد/استضافة جديدة) ⇒ الاشتراك القديم يُرفض بصمت: نجدّده
    if (sub && lsGet('oc_vapid') && lsGet('oc_vapid') !== key) {
      await sub.unsubscribe().catch(() => {});
      sub = null;
    }
    if (!sub) sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64u(key) });
    lsSet('oc_vapid', key);
    // نرسله في كل فتح: الآيفون يبدّل عنوان الاشتراك أحياناً، والخادم يستبدل القديم لنفس الجهاز
    await api('/api/push-sub', { method: 'POST', body: JSON.stringify({ sub, dev: deviceId(), origin: location.origin }), headers: { 'content-type': 'application/json' } });

    S.push = 'on';
    if (fromTap) toast('تم تفعيل الإشعارات');
  } catch (e) {
    S.push = 'error';
    if (fromTap) toast(`تعذّر تفعيل الإشعارات (${e.message || e})`);
  }
  render();
}

// ───────────────────────── نسخة الربط على الآيفون ─────────────────────────
let backupT = null;
function maybeBackup(rev) {
  if (!S.st.linked || !(rev > S.backupRev)) return;
  clearTimeout(backupT);
  const wait = Math.max(0, 60000 - (Date.now() - S.backupAt));
  backupT = setTimeout(async () => {
    try {
      const j = await apiJson('/api/state');
      if (j.ok && j.blob) {
        await db.setKv('session', { blob: j.blob, rev: j.rev, at: Date.now() });
        S.backupRev = j.rev;
        S.backupAt = Date.now();
        render();
      }
    } catch {
      // نعيد في التحديث التالي
    }
  }, S.backupRev ? wait : 1500);
}

async function maybeRestore() {
  // خادم جديد فارغ (مسحت الاستضافة القرص) + عندنا نسخة ⇒ نعيدها دون ربط جديد
  if (S.restoring || S.st.linked || S.st.rev !== 0) return;
  const saved = await db.kv('session', null);
  if (!saved?.blob) return;
  S.restoring = true;
  render();
  try {
    const r = await api('/api/state', { method: 'POST', body: JSON.stringify({ blob: saved.blob }), headers: { 'content-type': 'application/json' } });
    const j = await r.json();
    if (j.ok) toast('أُعيد الربط من النسخة المحفوظة على الآيفون');
  } catch {
    // يظهر زر الربط
  } finally {
    S.restoring = false;
    render();
  }
}

function onStatus(st) {
  const was = S.st;
  S.st = st;
  // الخادم أحدث من الواجهة المفتوحة (الآيفون يُبقي النسخة القديمة في الذاكرة): نحدّث مرة واحدة لكل إصدار
  if (st.v && st.v !== VERSION) {
    let done = null;
    try {
      done = sessionStorage.getItem('oc_upd');
    } catch {}
    if (done !== st.v) {
      try {
        sessionStorage.setItem('oc_upd', st.v);
      } catch {}
      navigator.serviceWorker?.getRegistration().then((r) => r?.update()).catch(() => {}).finally(() => setTimeout(() => location.reload(), 600));
    }
  }
  if (st.qr) S.qr = st.qr;
  if (st.linked) {
    if (!was.linked && S.linking) toast('تم الربط ✓');
    if (!was.linked) checkMerge();
    S.qr = null;
    S.pairCode = null;
    S.linking = false;
    maybeBackup(st.rev);
  } else if (st.error === 'logged_out') {
    db.setKv('session', null);
    S.backupRev = 0;
  } else {
    maybeRestore();
  }
  render();
}

// ───────────────────────── التنقل ─────────────────────────
let stickBottom = true;

async function openChat(jid) {
  if (S.open !== jid) {
    S.open = jid;
    S.thread = new Map();
    S.elCache = new Map();
    S.oldest = Infinity;
    S.hasMore = true;
    S.reply = null;
    S.sel = null;
    stickBottom = true;
    if (history.state?.chat !== jid) history.pushState({ chat: jid }, '');
    wsSend({ t: 'watch', jid });
    await loadOlder();
  }
  render(true);
  markRead();
}

const reduceMotion = () => window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;
function closeChat() {
  if (recorder) stopRecording(false);
  const scr = document.querySelector('.chat-screen');
  if (S.typing) setTyping(null);
  wsSend({ t: 'watch', jid: null });
  const finish = () => {
    S.open = null;
    S.sel = null;
    S.thread = new Map();
    S.elCache = new Map();
    render(true);
  };
  if (!scr || reduceMotion()) return finish();
  // الشاشة تنزلق خارجة كما في واتساب، والقائمة تظهر تحتها
  if (scr.style.transform) scr.style.transform = 'translateX(-100%)'; // يكمل من حيث تركه السحب
  else scr.classList.add('slide-out');
  setTimeout(finish, 190);
}

/** سحب من حافة الشاشة للرجوع (كإيماءة الآيفون؛ الحافة اليمنى لأن الواجهة عربية). */
function edgeSwipeBack(scr) {
  let x0 = null;
  let y0 = 0;
  let dx = 0;
  let locked = false;
  scr.addEventListener('touchstart', (e) => {
    const t = e.touches[0];
    x0 = t.clientX > window.innerWidth - 28 ? t.clientX : null;
    y0 = t.clientY;
    dx = 0;
    locked = false;
  }, { passive: true });
  scr.addEventListener('touchmove', (e) => {
    if (x0 == null) return;
    const t = e.touches[0];
    const mx = t.clientX - x0;
    if (!locked) {
      if (Math.abs(t.clientY - y0) > Math.abs(mx)) return void (x0 = null); // تمرير عمودي
      locked = true;
      scr.classList.add('dragging');
    }
    dx = Math.min(0, mx);
    scr.style.transform = `translateX(${dx}px)`;
  }, { passive: true });
  scr.addEventListener('touchend', () => {
    if (x0 == null) return;
    x0 = null;
    scr.classList.remove('dragging');
    if (-dx > window.innerWidth * 0.3) history.back();
    else scr.style.transform = '';
  });
}

async function loadOlder() {
  const list = await db.recent(S.open, S.oldest, 60);
  for (const m of list) S.thread.set(m.k, m);
  if (list.length) S.oldest = list[0].ts;
  S.hasMore = list.length === 60;
}

window.addEventListener('popstate', () => {
  if (S.open && history.state?.chat !== S.open) closeChat();
});

/** العودة إلى التطبيق: الآيفون يجمّد الاتصال في الخلفية فيبقى «مفتوحاً» شكلاً وهو ميت، فلا تصل
 *  الرسائل الجديدة حتى يُكتشف موته (كان سبب «المحادثة غير محدّثة» — بينما فتحه من الإشعار يبدأ
 *  اتصالاً جديداً فيظهر كل شيء). نطلب ما فاتنا فوراً؛ إن لم يرد الخادم خلال 3 ثوانٍ نفتح اتصالاً جديداً. */
function resume() {
  if (document.visibilityState !== 'visible' || !S.key || Date.now() - (S.resumeAt || 0) < 1000) return;
  S.resumeAt = Date.now();
  if (!S.ws || !S.wsOpen) {
    S.retry = 0;
    return connect();
  }
  const t0 = Date.now();
  wsSend({ t: 'hello', after: S.seq });
  wsSend({ t: 'vis', v: true, dev: deviceId() });
  setTimeout(() => {
    if ((S.lastMsgAt || 0) >= t0 || document.visibilityState !== 'visible') return; // الاتصال حي
    const old = S.ws;
    S.ws = null;
    S.wsOpen = false;
    S.synced = false;
    try {
      old?.close();
    } catch {}
    S.retry = 0;
    connect();
  }, 3000);
}
window.addEventListener('pageshow', (e) => e.persisted && resume());
window.addEventListener('focus', () => resume());

document.addEventListener('visibilitychange', () => {
  const v = document.visibilityState === 'visible';
  wsSend({ t: 'vis', v, dev: deviceId() });
  if (v) {
    resume();
    markRead();
  } else if (recorder) {
    stopRecording(false);
  }
});

navigator.serviceWorker?.addEventListener('message', (e) => {
  if (e.data?.open) openChat(e.data.open);
});

// ───────────────────────── الرسم ─────────────────────────
let raf = 0;
let fullNext = false;
function render(full) {
  if (full) fullNext = true;
  if (raf) return;
  raf = requestAnimationFrame(() => {
    raf = 0;
    const f = fullNext;
    fullNext = false;
    draw(f);
  });
}

let mounted = null; // 'home' | 'settings' | 'chat' | 'key' | 'install'
function draw(full) {
  if (!S.key) return;
  // حساب غير مربوط: «الدردشات» تصير صفحة الربط مباشرة (كأول تشغيل لواتساب ويب)
  const linkMode = !S.open && S.view === 'home' && S.st.linked === false && !S.restoring;
  const want = S.open ? 'chat' : linkMode ? 'link' : S.view;
  if (want !== mounted || full) {
    mounted = want;
    const keep = document.activeElement?.matches?.('textarea, input') ? document.activeElement : null;
    if (want === 'chat') app.replaceChildren(chatScreen());
    else app.replaceChildren(want === 'settings' ? settingsScreen() : want === 'link' ? linkScreen() : homeScreen());
    if (keep && want === 'chat') $('textarea')?.focus();
  }
  if (want === 'home') paintHome();
  else if (want === 'link') paintLink();
  else if (want === 'settings') paintSettings();
  else paintChat();
}

function displayName(jid) {
  const c = S.chats.get(jid);
  if (c?.name) return c.name;
  if (jid === myJid()) return 'أنا';
  return isGroup(jid) ? 'مجموعة' : fmtNum(numOf(jid));
}
const myJid = () => (S.st.me ? `${S.st.me}@s.whatsapp.net` : '');

// صور الحسابات: تُجلب مرة كل 3 أيام وتُحفظ هنا
const avQueue = [];
let avBusy = 0;
function avatarEl(jid, cls = '') {
  const el = h('div', { class: `avatar ${cls}`, style: `background-color:${colorOf(jid)}`, 'aria-hidden': 'true' });
  const name = S.chats.get(jid)?.name;
  if (isGroup(jid)) el.innerHTML = I.group;
  else if (name && /\p{L}/u.test(name[0])) el.textContent = name.trim()[0];
  else el.innerHTML = I.person;
  const u = S.urls.get(`av|${jid}`);
  if (u) {
    el.style.backgroundImage = `url("${u}")`;
    el.textContent = '';
  } else if (!S.loading.has(`av|${jid}`)) {
    S.loading.add(`av|${jid}`);
    avQueue.push(jid);
    pumpAvatars();
  }
  return el;
}
async function pumpAvatars() {
  while (avBusy < 3 && avQueue.length) {
    const jid = avQueue.shift();
    avBusy++;
    (async () => {
      const k = `av|${jid}`;
      try {
        let rec = await db.get('media', k);
        const fresh = rec && Date.now() - rec.at < (rec.blob ? 3 : 1) * 86400000;
        if (!fresh && S.st.connected) {
          const r = await api(`/api/avatar?jid=${encodeURIComponent(jid)}`);
          rec = { k, blob: r.status === 200 ? await r.blob() : null, at: Date.now() };
          await db.put('media', rec);
        }
        if (rec?.blob) {
          S.urls.set(k, URL.createObjectURL(rec.blob));
          render();
        }
      } catch {
        // بلا صورة
      } finally {
        avBusy--;
        pumpAvatars();
      }
    })();
  }
}

function banners() {
  const out = [];
  if (isIOS() && !standalone())
    out.push(h('div', { class: 'banner' }, 'الإشعارات لا تعمل من سفاري — اضغط زر المشاركة ⬆︎ ثم «إضافة إلى الشاشة الرئيسية» وافتح التطبيق من أيقونته'));
  if (!navigator.onLine) out.push(h('div', { class: 'banner err' }, 'لا يوجد إنترنت — الرسائل المحفوظة متاحة للقراءة'));
  else if (!S.wsOpen) out.push(h('div', { class: 'banner' }, h('span', { class: 'spin dark', style: 'width:16px;height:16px;border-width:2px' }), 'جارٍ الاتصال بالخادم…'));
  else if (S.restoring) out.push(h('div', { class: 'banner' }, 'جارٍ إعادة الربط من النسخة المحفوظة…'));
  else if (!S.st.linked) out.push(h('div', { class: 'banner' }, 'الحساب غير مرتبط', h('button', { onclick: () => go('settings') }, 'اربط الآن')));
  // «replaced» يحدث مع كل نشر جديد للحظات (النسخة القديمة تُستبدل) — ليس بسبب فتح التطبيق على أكثر من جهاز.
  // التنبيه الأحمر فقط إن تكرر: نسختان من الخادم تعملان معاً فعلاً.
  else if (S.st.error === 'replaced' && (S.st.replaced || 0) < 3) out.push(h('div', { class: 'banner' }, h('span', { class: 'spin dark', style: 'width:16px;height:16px;border-width:2px' }), 'يجري تحديث الخادم — يعود الاتصال وحده خلال دقيقة'));
  else if (S.st.error === 'replaced') out.push(h('div', { class: 'banner err' }, 'نسختان من الخادم تعملان على الرقم نفسه منذ دقائق — في Hostless اجعل Instances = 1 وأطفئ Review apps'));
  else if (!S.st.connected) out.push(h('div', { class: 'banner' }, 'واتساب غير متصل — نعيد المحاولة تلقائياً'));
  return out;
}

function go(view) {
  S.view = view;
  render(true);
}

function tabs() {
  const unread = [...S.chats.values()].filter((c) => c.unread).length;
  return h(
    'nav',
    { class: 'tabs', 'aria-label': 'الأقسام' },
    h('button', { class: S.view === 'home' ? 'on' : '', onclick: () => go('home'), 'aria-current': S.view === 'home' ? 'page' : null },
      h('span', { html: I.chats }), 'الدردشات', unread ? h('span', { class: 'dot' }, unread) : null),
    h('button', { class: S.view === 'settings' ? 'on' : '', onclick: () => go('settings'), 'aria-current': S.view === 'settings' ? 'page' : null },
      h('span', { html: I.gear }), 'الإعدادات', !S.st.linked && S.wsOpen ? h('span', { class: 'dot' }, '!') : null),
  );
}

// ── الدردشات ──
function homeScreen() {
  const search = h('input', {
    type: 'search', placeholder: 'بحث', value: S.q, 'aria-label': 'بحث في الدردشات',
    oninput: (e) => { S.q = e.target.value; paintHome(); },
  });
  return h(
    'div',
    { class: 'screen home' },
    h('header', { class: 'bar big' },
      h('div', { class: 'row' },
        h('h1', {}, 'الدردشات'),
        h('div', { style: 'display:flex;gap:4px' },
          h('button', { class: 'icon-btn', 'aria-label': 'محادثة جديدة', html: I.edit, onclick: newChatSheet }))),
      h('label', { class: 'search' }, h('span', { html: I.search }), search),
      h('div', { class: 'chips', role: 'tablist' },
        ...[['all', 'الكل'], ['unread', 'غير المقروءة'], ['groups', 'المجموعات']].map(([k, t]) =>
          h('button', { class: `chip ${S.filter === k ? 'on' : ''}`, role: 'tab', 'aria-selected': String(S.filter === k), onclick: () => { S.filter = k; render(true); } }, t)))),
    h('div', { id: 'banners' }),
    h('div', { class: 'ptr', id: 'ptr', 'aria-hidden': 'true' }, h('span', { class: 'ptr-ring' })),
    h('main', { class: 'list', id: 'chatlist' }),
    tabs(),
  );
}

// ── السحب للتحديث (كقائمة الدردشات في واتساب) ──
function pullToRefresh(scroller, ind, onRefresh) {
  let y0 = null;
  let d = 0;
  let busy = false;
  const set = (v, spin) => {
    ind.style.height = `${v}px`;
    ind.style.setProperty('--p', String(Math.min(1, v / 64)));
    ind.classList.toggle('spinning', !!spin);
  };
  scroller.addEventListener('touchstart', (e) => {
    y0 = busy || scroller.scrollTop > 0 ? null : e.touches[0].clientY;
    d = 0;
    ind.classList.add('dragging');
  }, { passive: true });
  scroller.addEventListener('touchmove', (e) => {
    if (y0 == null) return;
    const dy = e.touches[0].clientY - y0;
    if (dy <= 0) {
      if (d) set((d = 0));
      return;
    }
    d = Math.min(110, dy * 0.45); // مقاومة كالسحب الأصلي
    set(d);
    if (e.cancelable) e.preventDefault(); // لا ارتداد للصفحة كلها
  }, { passive: false });
  const end = async () => {
    ind.classList.remove('dragging');
    if (y0 == null) return;
    y0 = null;
    if (d < 64) return set(0);
    busy = true;
    set(56, true);
    navigator.vibrate?.(8);
    try {
      await onRefresh();
    } finally {
      busy = false;
      set(0);
    }
  };
  scroller.addEventListener('touchend', end);
  scroller.addEventListener('touchcancel', end);
}

/** تحديث يدوي: اتصال جديد إن انقطع، وإلا طلب ما فات من الخادم، ثم إعادة الرسم. */
async function refreshAll() {
  const t0 = Date.now();
  if (!S.ws) {
    S.retry = 0;
    connect();
  } else if (S.wsOpen) {
    S.synced = false;
    wsSend({ t: 'hello', after: S.seq });
  }
  for (let i = 0; i < 60 && !S.synced; i++) await new Promise((r) => setTimeout(r, 100));
  await new Promise((r) => setTimeout(r, Math.max(0, 600 - (Date.now() - t0)))); // ليُرى المؤشر
  render(true);
  if (!S.synced) toast('تعذّر الاتصال بالخادم — حاول بعد قليل');
}

function paintHome() {
  $('#banners')?.replaceChildren(...banners());
  const box = $('#chatlist');
  if (!box) return;
  if (!box._ptr) {
    box._ptr = true;
    pullToRefresh(box, $('#ptr'), refreshAll);
  }
  const q = latinDigits(S.q.trim().toLowerCase());
  let list = [...S.chats.values()].filter((c) => c.ts > 0);
  if (S.filter === 'unread') list = list.filter((c) => c.unread);
  if (S.filter === 'groups') list = list.filter((c) => isGroup(c.jid));
  if (q) list = list.filter((c) => `${c.name || ''} ${numOf(c.jid)} ${c.last?.text || ''}`.toLowerCase().includes(q));
  list.sort((a, b) => b.ts - a.ts);
  if (!list.length) {
    box.replaceChildren(
      h('div', { class: 'empty' },
        h('h2', {}, q || S.filter !== 'all' ? 'لا نتائج' : S.st.linked ? 'لا محادثات بعد' : 'مرحباً'),
        h('p', {}, q || S.filter !== 'all' ? '' : S.st.linked ? 'ستظهر هنا المحادثات الجديدة فور وصولها.' : 'اربط رقم واتساب الأعمال لتبدأ.'),
        !S.st.linked && !q ? h('button', { class: 'btn', onclick: () => go('settings') }, 'ربط الحساب') : null),
    );
    return;
  }
  // صفوف ثابتة تُعاد استعمالها: لا يُعاد بناء 400 صف مع كل حدث (كان سبب التقطّع)
  const els = list.slice(0, 400).map((c) => {
    const l = c.last || {};
    const sig = `${displayName(c.jid)}|${c.ts}|${c.unread}|${l.text}|${l.status}|${l.fromMe}|${l.author}|${S.urls.has(`av|${c.jid}`)}|${listTime(c.ts)}`;
    const hit = rowCache.get(c.jid);
    if (hit && hit.sig === sig) return hit.el;
    const el = chatRow(c);
    rowCache.set(c.jid, { sig, el });
    return el;
  });
  const kids = box.children;
  if (kids.length !== els.length || els.some((el, i) => kids[i] !== el)) box.replaceChildren(...els);
}
const rowCache = new Map();

function chatRow(c) {
  const l = c.last || {};
  const tick = l.fromMe ? h('span', { class: l.status >= 3 ? 'read' : '', style: `display:inline-flex;color:${l.status >= 3 ? 'var(--tick-read)' : 'var(--tick)'}`, html: l.status >= 2 ? I.ticks : l.status === 1 ? I.tick : I.clock }) : null;
  return h(
    'button',
    { class: 'chat-row', onclick: () => openChat(c.jid) },
    avatarEl(c.jid),
    h('div', { class: 'meta' },
      h('div', { class: 'name' }, displayName(c.jid)),
      h('div', { class: `time ${c.unread ? 'unread' : ''}` }, c.ts ? listTime(c.ts) : ''),
      h('div', { class: 'preview' }, tick, h('span', {}, isGroup(c.jid) && l.author && !l.fromMe ? `${l.author}: ${l.text}` : l.text || '')),
      c.unread ? h('div', { class: 'badge' }, c.unread > 99 ? '99+' : c.unread) : h('div')),
  );
}

// رموز الدول: العراق افتراضياً، ويُحفظ آخر اختيار على هذا الجهاز
const COUNTRIES = [
  ['964', 'العراق'], ['966', 'السعودية'], ['971', 'الإمارات'], ['962', 'الأردن'], ['963', 'سوريا'], ['961', 'لبنان'],
  ['965', 'الكويت'], ['968', 'عُمان'], ['974', 'قطر'], ['973', 'البحرين'], ['970', 'فلسطين'], ['967', 'اليمن'],
  ['20', 'مصر'], ['90', 'تركيا'], ['98', 'إيران'], ['44', 'بريطانيا'], ['49', 'ألمانيا'], ['1', 'أمريكا وكندا'],
];
function countryCode() {
  try {
    const v = localStorage.getItem('oc_cc');
    if (v && COUNTRIES.some(([c]) => c === v)) return v;
  } catch {}
  return '964';
}
function setCountryCode(cc) {
  try {
    localStorage.setItem('oc_cc', cc);
  } catch {}
}

/** الرقم كما يكتبه الناس ⇒ رقم دولي بلا +. ‎0770… مع العراق ⇒ 964770…؛ ‎+ أو 00 ⇒ دولي كما هو. */
function normalizePhone(raw, cc = countryCode()) {
  const t = latinDigits(String(raw || '')).trim();
  let d = t.replace(/\D/g, '');
  if (t.startsWith('+')) {
    // دولي
  } else if (d.startsWith('00')) d = d.slice(2);
  else if (d.startsWith('0')) d = cc + d.slice(1);
  else if (!d.startsWith(cc) || d.length <= 10) d = cc + d; // 770… بلا صفر
  if (cc === '964' && d.startsWith('964') && d.length !== 13) return null; // العراق: ‎964 + 10 أرقام
  return d.length >= 8 && d.length <= 15 ? d : null;
}
const prettyPhone = (d) => (d.startsWith('964') && d.length === 13 ? `+964 ${d.slice(3, 6)} ${d.slice(6, 9)} ${d.slice(9)}` : `+${d}`);

function countrySelect(onChange) {
  const sel = h('select', { class: 'input', 'aria-label': 'الدولة', style: 'direction:rtl;text-align:right' },
    ...COUNTRIES.map(([c, n]) => h('option', { value: c }, `${n} ‎+${c}`)));
  sel.value = countryCode();
  sel.addEventListener('change', () => {
    setCountryCode(sel.value);
    onChange?.();
  });
  return sel;
}

function sheet(...kids) {
  const back = h('div', { class: 'sheet-back', onclick: (e) => e.target === back && back.remove() }, h('div', { class: 'sheet', role: 'dialog' }, ...kids));
  app.append(back);
  return back;
}

function newChatSheet() {
  const hint = h('div', { class: 'nc-hint', style: 'min-height:20px;margin-top:6px;color:var(--muted);font-size:14px;direction:ltr;text-align:left' });
  const input = h('input', { class: 'input', type: 'tel', inputmode: 'tel', placeholder: '0770 123 4567', 'aria-label': 'رقم الهاتف' });
  const sel = countrySelect(() => paint());
  const paint = () => {
    const d = normalizePhone(input.value, sel.value);
    hint.textContent = input.value.trim() ? (d ? prettyPhone(d) : 'رقم غير مكتمل') : '';
  };
  input.addEventListener('input', paint);
  let busy = false;
  const go2 = async () => {
    const d = normalizePhone(input.value, sel.value);
    if (!d) return toast(sel.value === '964' ? 'اكتب الرقم مثل 0770 123 4567' : 'الرقم غير مكتمل');
    if (busy) return;
    busy = true;
    let jid = `${d}@s.whatsapp.net`;
    try {
      hint.textContent = `${prettyPhone(d)} — جارٍ التحقق…`;
      const r = await apiJson(`/api/check-number?n=${d}`);
      if (r?.known && !r.exists) {
        busy = false;
        hint.textContent = `${prettyPhone(d)} — ليس على واتساب`;
        return toast('هذا الرقم ليس على واتساب');
      }
      if (r?.jid) jid = r.jid;
    } catch {
      // بلا اتصال: نفتحها، والإرسال ينتظر في الطابور
    }
    s.remove();
    openChat(jid);
  };
  const s = sheet(
    h('div', { style: 'padding:8px 8px 4px' }, h('b', {}, 'محادثة جديدة'), sel, input, hint),
    h('button', { onclick: go2 }, 'فتح المحادثة'),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
  input.addEventListener('keydown', (e) => e.key === 'Enter' && go2());
  setTimeout(() => input.focus(), 50);
}

// ── المحادثة ──
// ── متصل / آخر ظهور / يكتب… ──
function presenceText(jid) {
  const fallback = isGroup(jid) ? 'مجموعة' : fmtNum(numOf(jid));
  const p = S.presence.get(jid);
  if (!p || Date.now() - p.at > 10 * 60000) return fallback; // معلومة قديمة لا تُعرض
  if (p.state === 'composing') return isGroup(jid) && p.who ? `${displayName(p.who)} يكتب…` : 'يكتب…';
  if (p.state === 'recording') return isGroup(jid) && p.who ? `${displayName(p.who)} يسجّل صوتاً…` : 'يسجّل صوتاً…';
  if (isGroup(jid)) return fallback;
  if (p.state === 'available' || p.state === 'paused') return 'متصل الآن';
  if (p.lastSeen) return `آخر ظهور ${dayLabel(p.lastSeen) === 'اليوم' ? 'اليوم' : dayLabel(p.lastSeen)} ${tf.format(p.lastSeen)}`;
  return fallback; // أخفى آخر ظهور من خصوصيته
}
function paintPresence() {
  const el = $('#who-sub');
  if (!el || !S.open) return;
  const t = presenceText(S.open);
  if (el.textContent !== t) el.textContent = t;
  el.classList.toggle('live', /يكتب|يسجّل|متصل/.test(t));
}
setInterval(paintPresence, 30000); // «يكتب…» القديمة تختفي وحدها

/** نخبر الطرف الآخر أننا نكتب/نسجّل (مرة كل 4 ثوانٍ، و«توقف» بعد 3 ثوانٍ من السكون). */
let typingT = null;
function setTyping(state) {
  clearTimeout(typingT);
  if (!S.open) return;
  if (state && (S.typing !== state || Date.now() - (S.typingAt || 0) > 4000)) {
    S.typing = state;
    S.typingAt = Date.now();
    wsSend({ t: 'typing', jid: S.open, state });
  }
  if (!state) {
    if (S.typing) wsSend({ t: 'typing', jid: S.open, state: 'paused' });
    S.typing = null;
    return;
  }
  if (state === 'composing') typingT = setTimeout(() => setTyping(null), 3000);
}

function chatScreen() {
  const jid = S.open;
  const ta = h('textarea', {
    rows: 1, placeholder: 'رسالة', 'aria-label': 'اكتب رسالة', dir: 'auto',
    oninput: (e) => { autoGrow(e.target); paintComposer(); setTyping(e.target.value.trim() ? 'composing' : null); },
    onkeydown: (e) => {
      if (e.key === 'Enter' && !e.shiftKey && !isIOS()) { e.preventDefault(); doSend(); }
    },
  });
  const file = h('input', { type: 'file', accept: 'image/*,video/*', multiple: true, hidden: true, onchange: (e) => pickFiles(e.target) });
  const cam = h('input', { type: 'file', accept: 'image/*', capture: 'environment', hidden: true, onchange: (e) => pickFiles(e.target) });
  const docIn = h('input', { type: 'file', hidden: true, onchange: (e) => pickFiles(e.target, 'document') });
  const scr = h('div', { class: `screen chat-screen ${reduceMotion() ? '' : 'slide-in'}` },
    h('header', { class: 'bar chat-head' },
      h('button', { class: 'icon-btn', 'aria-label': 'رجوع', html: I.back, onclick: () => history.back() }),
      h('div', { class: 'who' }, avatarEl(jid, 'sm'),
        h('div', { style: 'min-width:0' }, h('b', {}, displayName(jid)), h('small', { id: 'who-sub' }, presenceText(jid)))),
      h('div', { class: 'selbar', id: 'selbar', role: 'toolbar', 'aria-label': 'الرسائل المحددة' })),
    h('main', { class: 'thread', id: 'thread', onscroll: onThreadScroll }),
    h('div', { class: 'composer-wrap', id: 'foot' },
      h('div', { id: 'replybar' }),
      h('div', { class: 'composer', id: 'composer' },
        h('button', { class: 'icon-btn', 'aria-label': 'إرفاق', html: I.plus, onclick: () => attachSheet(file, docIn) }),
        h('div', { class: 'field' }, ta),
        h('div', { id: 'actions', style: 'display:flex;gap:2px' })),
      file, cam, docIn));
  scr._cam = cam;
  scr._ta = ta;
  const comp = scr.querySelector('#composer');
  comp._normal = [...comp.childNodes];
  new ResizeObserver(() => fitBars(scr)).observe(scr.querySelector('#foot'));
  edgeSwipeBack(scr);
  return scr;
}

function fitBars(scr) {
  const head = scr.querySelector('.chat-head');
  const foot = scr.querySelector('#foot');
  const th = scr.querySelector('#thread');
  if (!head || !foot || !th) return;
  const atBottom = th.scrollHeight - th.scrollTop - th.clientHeight < 80;
  th.style.setProperty('--head-h', `${head.offsetHeight}px`);
  th.style.setProperty('--foot-h', `${foot.offsetHeight}px`);
  if (atBottom) th.scrollTop = th.scrollHeight;
}

function autoGrow(ta) {
  ta.style.height = 'auto';
  ta.style.height = `${Math.min(ta.scrollHeight, 140)}px`;
}

function attachSheet(file, docIn) {
  const s = sheet(
    h('button', { onclick: () => { s.remove(); $('.chat-screen')._cam.click(); } }, 'الكاميرا'),
    h('button', { onclick: () => { s.remove(); file.click(); } }, 'الصور والفيديو'),
    h('button', { onclick: () => { s.remove(); docIn.click(); } }, 'مستند'),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
}

async function pickFiles(input, forceType) {
  const files = [...(input.files || [])];
  input.value = '';
  for (const f of files.slice(0, 10)) {
    const type = forceType || (f.type.startsWith('image/') ? 'image' : f.type.startsWith('video/') ? 'video' : 'document');
    if (type === 'image' || type === 'video') {
      const ok = await previewBeforeSend(f, type);
      if (!ok) continue;
      const blob = type === 'image' ? await shrinkImage(f) : f;
      await sendFile(type, blob, { caption: ok.caption });
    } else {
      await sendFile('document', f, { name: f.name });
    }
  }
}

/** معاينة قبل الإرسال مع تعليق (كما في واتساب). */
function previewBeforeSend(file, type) {
  return new Promise((resolve) => {
    const u = URL.createObjectURL(file);
    const cap = h('input', { class: 'input', placeholder: 'أضف تعليقاً…', dir: 'auto', style: 'direction:rtl;text-align:right;margin:0;flex:1' });
    const done = (v) => {
      URL.revokeObjectURL(u);
      el.remove();
      resolve(v);
    };
    const el = h('div', { class: 'viewer preview-send' },
      h('header', { class: 'bar' }, h('button', { class: 'icon-btn', 'aria-label': 'إلغاء', html: I.close, onclick: () => done(null) })),
      h('div', { class: 'body' }, type === 'image' ? h('img', { src: u, alt: '' }) : h('video', { src: u, controls: true, playsinline: true })),
      h('div', { class: 'composer', style: 'background:#000;border:0' }, cap,
        h('button', { class: 'send', 'aria-label': 'إرسال', html: I.send, onclick: () => done({ caption: cap.value.trim() }) })));
    app.append(el);
  });
}

function doSend() {
  const ta = $('.chat-screen')?._ta;
  if (!ta || !ta.value.trim()) return;
  const v = ta.value;
  ta.value = '';
  autoGrow(ta);
  paintComposer();
  sendText(v);
  ta.focus();
}

function paintComposer() {
  const comp = $('#composer');
  if (!comp) return;
  const ta = $('.chat-screen')._ta;
  if (recorder) {
    if (!comp.classList.contains('recording')) {
      comp.classList.add('recording');
      comp.replaceChildren(
        h('button', { class: 'icon-btn', 'aria-label': 'حذف التسجيل', html: I.trash, style: 'color:var(--danger)', onclick: () => stopRecording(false) }),
        h('div', { class: 'rec' }, h('span', { class: 'dot' }), h('span', { class: 't' }, secs(recorder.seconds)), h('span', { class: 'hint' }, 'جارٍ التسجيل…')),
        h('button', { class: 'send', 'aria-label': 'إرسال البصمة', html: I.send, onclick: () => stopRecording(true) }),
      );
    }
    return;
  }
  if (comp.classList.contains('recording')) {
    // انتهى التسجيل ⇒ نعيد شريط الكتابة كما كان
    comp.classList.remove('recording');
    comp.replaceChildren(...comp._normal);
  }
  const box = $('#actions');
  if (!box) return;
  const typing = !!ta.value.trim();
  const sig = typing ? 'send' : 'idle';
  if (box.dataset.sig === sig) return;
  box.dataset.sig = sig;
  box.replaceChildren(
    ...(typing
      ? [h('button', { class: 'send', 'aria-label': 'إرسال', html: I.send, onpointerdown: (e) => e.preventDefault(), onclick: doSend })]
      : [
        h('button', { class: 'icon-btn', 'aria-label': 'الكاميرا', html: I.camera, onclick: () => $('.chat-screen')._cam.click() }),
        h('button', { class: 'icon-btn', 'aria-label': 'تسجيل بصمة', html: I.mic, onclick: startRecording }),
      ]),
  );
}

function paintReply() {
  const box = $('#replybar');
  if (!box) return;
  if (!S.reply) return box.replaceChildren();
  box.replaceChildren(
    h('div', { class: 'reply-bar' },
      h('div', { class: 'quote' }, h('b', { style: 'display:block;color:var(--accent-dark)' }, S.reply.fromMe ? 'أنت' : authorName(S.reply)), previewOf(S.reply)),
      h('button', { class: 'icon-btn', 'aria-label': 'إلغاء الرد', html: I.close, onclick: () => { S.reply = null; paintReply(); } })),
  );
}

const sortedThread = () => [...S.thread.values()].sort((a, b) => a.ts - b.ts || (a.k < b.k ? -1 : 1));
const authorName = (m) => (m.author ? S.chats.get(m.author)?.name || m.authorName || fmtNum(numOf(m.author)) : displayName(m.chat));

let loadingOlder = false;
async function onThreadScroll(e) {
  const th = e.target;
  stickBottom = th.scrollHeight - th.scrollTop - th.clientHeight < 80;
  if (th.scrollTop < 200 && S.hasMore && !loadingOlder) {
    loadingOlder = true;
    const before = th.scrollHeight;
    await loadOlder();
    paintChat();
    th.scrollTop += th.scrollHeight - before;
    loadingOlder = false;
  }
}

function paintChat() {
  const th = $('#thread');
  if (!th) return;
  paintComposer();
  paintReply();
  const list = sortedThread();
  const nodes = [];
  if (!list.length) nodes.push(h('div', { class: 'day' }, 'ابدأ المحادثة — الرسائل محفوظة على هذا الجهاز'));
  let prev = null;
  for (let i = 0; i < list.length; i++) {
    const m = list[i];
    const next = list[i + 1];
    const newDay = !prev || dayStart(prev.ts) !== dayStart(m.ts);
    if (newDay) nodes.push(h('div', { class: 'day' }, dayLabel(m.ts)));
    const sameAsPrev = prev && !newDay && prev.fromMe === m.fromMe && prev.author === m.author;
    const tail = !next || next.fromMe !== m.fromMe || next.author !== m.author || dayStart(next.ts) !== dayStart(m.ts);
    const sig = JSON.stringify([m.status, m.deleted, m.gone, m.reacts, m.text, S.loading.has(m.k), S.urls.has(m.k), sameAsPrev, tail, m.quoted, S.sel ? (S.sel.has(m.k) ? 2 : 1) : 0]);
    let c = S.elCache.get(m.k);
    if (!c || c.sig !== sig) {
      c = { sig, el: msgEl(m, { first: !sameAsPrev, tail }) };
      S.elCache.set(m.k, c);
    }
    nodes.push(c.el);
    prev = m;
  }
  th.replaceChildren(...nodes);
  paintSel();
  paintVoice();
  if (stickBottom) th.scrollTop = th.scrollHeight;
}

function stampEl(m) {
  const kids = [tf.format(m.ts)];
  if (m.fromMe) {
    if (m.status === -1) kids.push(h('span', { class: 'fail' }, '!'));
    else kids.push(h('span', { class: m.status >= 3 ? 'read' : '', html: m.status >= 2 ? I.ticks : m.status === 1 ? I.tick : I.clock }));
  }
  return h('span', { class: 'stamp' }, ...kids);
}

const URL_RE = /(https?:\/\/[^\s<>"']+)/g;
function textEl(text) {
  const el = h('div', { class: 'text', dir: 'auto' });
  for (const part of String(text || '').split(URL_RE)) {
    if (/^https?:\/\//.test(part)) el.append(h('a', { href: part, target: '_blank', rel: 'noopener noreferrer' }, part));
    else if (part) el.append(part);
  }
  return el;
}

function msgEl(m, { first, tail }) {
  const out = m.fromMe;
  const b = h('div', { class: `bubble ${m.deleted ? 'deleted' : ''}` });
  if (!out && first && isGroup(m.chat) && m.author) b.append(h('div', { class: 'author', style: `color:${colorOf(m.author)}` }, authorName(m)));
  if (m.fwd && !m.deleted) b.append(h('div', { class: 'fwd' }, h('span', { html: I.fwd }), m.fwd === 2 ? 'أُعيد توجيهها كثيراً' : 'مُعاد توجيهها'));
  if (m.quoted && !m.deleted) {
    const q = S.thread.get(`${m.chat}|${m.quoted}`);
    b.append(h('button', { class: 'quote', onclick: () => flashTo(`${m.chat}|${m.quoted}`) },
      q ? h('b', { style: 'display:block;color:var(--accent-dark)' }, q.fromMe ? 'أنت' : authorName(q)) : null,
      q ? previewOf(q) : 'رسالة سابقة'));
  }
  if (m.deleted) {
    b.append(h('div', { class: 'text' }, m.fromMe ? '🚫 حذفتَ هذه الرسالة' : '🚫 حُذفت هذه الرسالة'));
  } else if (m.type === 'ptt' || m.type === 'audio') {
    b.append(voiceEl(m));
  } else if (m.type === 'image' || m.type === 'video' || m.type === 'sticker') {
    b.append(mediaEl(m));
    if (m.caption) b.append(textEl(m.caption));
  } else if (m.type === 'document') {
    b.append(h('button', { class: 'doc', onclick: () => openDoc(m) }, h('span', { html: I.doc }), h('span', {}, m.fileName || 'ملف'),
      S.loading.has(m.k) ? h('span', { class: 'spin dark', style: 'flex:none' }) : null));
    if (m.caption) b.append(textEl(m.caption));
  } else {
    b.append(textEl(m.text));
  }
  b.append(stampEl(m));
  if (m.reacts && Object.keys(m.reacts).length) b.append(h('span', { class: 'reacts' }, [...new Set(Object.values(m.reacts))].join('')));
  if (m.fromMe && m.status === -1) b.addEventListener('click', () => !S.sel && retrySheet(m));
  longPress(b, () => (S.sel ? toggleSel(m) : msgSheet(m)));
  const picked = !!S.sel?.has(m.k);
  // زر توجيه سريع بجانب الصور والفيديو والملفات (كواتساب)
  const quick = !S.sel && m.media && canForward(m)
    ? h('button', { class: 'qfwd', 'aria-label': 'توجيه', html: I.fwd, onclick: () => forwardSheet([m]) })
    : null;
  const row = h('div', {
    class: `msg ${out ? 'out' : 'in'} ${tail ? 'tail' : ''} ${first ? 'gap' : ''} ${m.reacts && Object.keys(m.reacts).length ? 'has-react' : ''} ${S.sel ? 'selecting' : ''} ${picked ? 'picked' : ''}`,
    'data-k': m.k,
    'aria-selected': S.sel ? String(picked) : null,
  }, ...(out ? [quick, b] : [b, quick]));
  // في وضع التحديد: لمسة الرسالة تحددها أو تلغيها، ولا تفتح الصورة أو الملف
  row.addEventListener('click', (e) => {
    if (!S.sel) return;
    e.preventDefault();
    e.stopPropagation();
    toggleSel(m);
  }, true);
  return row;
}

// ───────────────────────── التحديد والتوجيه ─────────────────────────
const FWD_TYPES = new Set(['text', 'image', 'video', 'audio', 'ptt', 'document', 'sticker']);
const FWD_MAX_CHATS = 5; // حد واتساب نفسه
const FWD_MAX_MSGS = 30;
function canForward(m) {
  if (!m || m.deleted || m.temp || m.status === -1 || !FWD_TYPES.has(m.type)) return false;
  return m.type === 'text' ? !!String(m.text || '').trim() : true;
}

function startSel(m) {
  S.sel = new Map();
  if (m && canForward(m)) S.sel.set(m.k, m);
  navigator.vibrate?.(15);
  paintChat();
}
function toggleSel(m) {
  if (!S.sel) return;
  if (S.sel.has(m.k)) S.sel.delete(m.k);
  else if (!canForward(m)) return toast('هذه الرسالة لا يمكن توجيهها');
  else if (S.sel.size >= FWD_MAX_MSGS) return toast(`يمكن تحديد ${FWD_MAX_MSGS} رسالة كحد أقصى`);
  else S.sel.set(m.k, m);
  paintChat();
}
function endSel() {
  if (!S.sel) return;
  S.sel = null;
  paintChat();
}

function paintSel() {
  const scr = $('.chat-screen');
  const bar = $('#selbar');
  if (!scr || !bar) return;
  scr.classList.toggle('selecting', !!S.sel);
  if (!S.sel) return bar.replaceChildren();
  const list = [...S.sel.values()].sort((a, b) => a.ts - b.ts);
  const texts = list.filter((m) => m.type === 'text' || m.caption).map((m) => m.text || m.caption);
  bar.replaceChildren(
    h('button', { class: 'icon-btn', 'aria-label': 'إلغاء التحديد', html: I.close, onclick: endSel }),
    h('b', { 'aria-live': 'polite' }, list.length ? `${list.length}` : 'حدّد رسائل'),
    h('span', { style: 'flex:1' }),
    texts.length
      ? h('button', { class: 'icon-btn', 'aria-label': 'نسخ', html: I.copy, onclick: () => {
        navigator.clipboard?.writeText(texts.join('\n\n')).then(() => toast('نُسخ'));
        endSel();
      } })
      : null,
    h('button', { class: 'icon-btn fwd-btn', 'aria-label': 'توجيه', html: I.fwd, disabled: !list.length, onclick: () => forwardSheet(list) }),
  );
}

/** «توجيه إلى…»: كل المحادثات مع بحث بالاسم أو الرقم، وحتى 5 محادثات معاً — كواتساب. */
function forwardSheet(items) {
  const msgs = items.filter(canForward).sort((a, b) => a.ts - b.ts).slice(0, FWD_MAX_MSGS);
  if (!msgs.length) return toast('هذه الرسائل لا يمكن توجيهها');
  const picked = new Map(); // jid ⇒ الاسم
  const q = h('input', { class: 'input', type: 'search', dir: 'auto', placeholder: 'بحث باسم أو رقم', 'aria-label': 'بحث عن محادثة', enterkeyhint: 'search', autocomplete: 'off' });
  const list = h('div', { class: 'fw-list', role: 'listbox', 'aria-multiselectable': 'true', 'aria-label': 'المحادثات' });
  const chips = h('div', { class: 'fw-chips', 'aria-live': 'polite' });
  const sendBtn = h('button', { class: 'fw-send', 'aria-label': 'إرسال', html: I.send, disabled: true });
  const close = () => el.remove();
  const el = h('div', { class: 'viewer fw', role: 'dialog', 'aria-label': 'توجيه إلى' },
    h('header', { class: 'bar' },
      h('button', { class: 'icon-btn', 'aria-label': 'إغلاق', html: I.close, onclick: close }),
      h('div', { style: 'flex:1;min-width:0' },
        h('h1', { style: 'font-size:17px' }, 'توجيه إلى…'),
        h('small', { style: 'color:var(--muted);font-size:12.5px' }, msgs.length === 1 ? previewOf(msgs[0]).slice(0, 60) : `${msgs.length} رسائل`))),
    h('div', { class: 'fw-search' }, q),
    list,
    h('div', { class: 'fw-foot' }, chips, sendBtn));

  const toggle = (jid) => {
    if (picked.has(jid)) picked.delete(jid);
    else if (picked.size >= FWD_MAX_CHATS) return toast(`يمكن التوجيه إلى ${FWD_MAX_CHATS} محادثات كحد أقصى`);
    else picked.set(jid, S.chats.has(jid) || isGroup(jid) ? displayName(jid) : prettyPhone(numOf(jid)));
    paint();
  };
  const row = (jid, title, sub) => {
    const on = picked.has(jid);
    return h('button', { class: `fw-row ${on ? 'on' : ''}`, role: 'option', 'aria-selected': String(on), onclick: () => toggle(jid) },
      avatarEl(jid),
      h('div', { class: 'fw-meta' }, h('b', { dir: 'auto' }, title), sub ? h('small', { dir: 'ltr' }, sub) : null),
      h('span', { class: 'fw-check', html: on ? I.check : '' }));
  };
  function paint() {
    const raw = q.value.trim();
    const term = latinDigits(raw).toLowerCase();
    const digits = term.replace(/\D/g, '');
    const chats = [...S.chats.values()].filter((c) => c.jid && !c.jid.endsWith('@broadcast')).sort((a, b) => (b.ts || 0) - (a.ts || 0));
    const hits = term
      ? chats.filter((c) => displayName(c.jid).toLowerCase().includes(term) || (digits.length >= 3 && numOf(c.jid).includes(digits)))
      : chats;
    const rows = [];
    const d = raw && normalizePhone(raw);
    const jidOfNum = d ? `${d}@s.whatsapp.net` : '';
    if (d && !S.chats.has(jidOfNum)) rows.push(row(jidOfNum, `إرسال إلى ${prettyPhone(d)}`, 'رقم جديد'));
    for (const c of hits.slice(0, 300)) rows.push(row(c.jid, displayName(c.jid), isGroup(c.jid) ? 'مجموعة' : fmtNum(numOf(c.jid))));
    if (!rows.length) rows.push(h('div', { class: 'empty', style: 'padding:28px' }, 'لا نتائج — اكتب رقماً كاملاً للإرسال إليه'));
    list.replaceChildren(...rows);
    chips.replaceChildren(...[...picked].map(([jid, name]) =>
      h('button', { class: 'fw-chip', 'aria-label': `إزالة ${name}`, onclick: () => toggle(jid) }, name, h('span', { html: I.close }))));
    if (!picked.size) chips.append(h('span', { class: 'fw-hint' }, `اختر حتى ${FWD_MAX_CHATS} محادثات`));
    sendBtn.disabled = !picked.size;
  }
  q.addEventListener('input', paint);
  sendBtn.onclick = () => {
    if (!picked.size) return;
    if (!S.st.connected) return toast('واتساب غير متصل حالياً — أعد المحاولة بعد قليل');
    const to = [...picked.keys()];
    const ok = wsSend({
      t: 'forward',
      temp: `fw_${rid()}`,
      to,
      items: msgs.map((m) => ({ id: m.id, chat: m.chat, fromMe: !!m.fromMe, type: m.type, ts: m.ts, text: m.type === 'text' ? m.text : undefined, ref: m.ref || undefined })),
    });
    if (!ok) return toast('لا اتصال بالخادم — أعد المحاولة');
    toast(`جارٍ توجيه ${msgs.length === 1 ? 'الرسالة' : `${msgs.length} رسائل`}…`, 1500);
    close();
    S.sel = null;
    if (to.length === 1 && S.open !== to[0]) openChat(to[0]); // كواتساب: تُفتح المحادثة إن كانت واحدة
    else if (S.open) paintChat();
  };
  paint();
  app.append(el);
  if (!isIOS()) q.focus();
}

function mediaEl(m) {
  const box = h('div', { class: `media ${m.type === 'sticker' ? 'sticker' : ''}` });
  const u = S.urls.get(m.k);
  if (u) {
    if (m.type === 'video') box.append(h('video', { src: u, controls: true, playsinline: true, preload: 'metadata' }));
    else {
      const img = h('img', { src: u, alt: m.caption || 'صورة', loading: 'lazy', onclick: () => m.type === 'image' && viewImage(u, m.caption) });
      img.addEventListener('load', () => stickBottom && ($('#thread').scrollTop = 1e9));
      box.append(img);
    }
    return box;
  }
  if (m.gone) {
    box.append(h('button', { class: 'text', style: 'padding:30px 12px;text-align:center;color:var(--muted);font-size:14px;width:100%',
      onclick: () => { m.gone = false; S.elCache.delete(m.k); loadMedia(m); } }, 'غير متوفر على الخادم — اضغط لإعادة المحاولة'));
    return box;
  }
  mediaUrl(m).then((x) => {
    if (x) {
      S.elCache.delete(m.k);
      render();
    }
  });
  box.append(
    S.loading.has(m.k)
      ? h('div', { class: 'dl' }, h('span', { class: 'spin' }))
      : h('button', { class: 'dl', 'aria-label': 'تنزيل', html: I.down, onclick: () => loadMedia(m) }),
  );
  if (m.type === 'video' && m.seconds) box.append(h('span', { class: 'dur' }, `🎥 ${secs(m.seconds)}`));
  return box;
}

function voiceEl(m) {
  const n = 30;
  const seed = hash(m.id);
  const bars = Array.from({ length: n }, (_, i) => h('i', { style: `height:${20 + (((seed >> (i % 24)) ^ (i * 7)) % 80)}%` }));
  const el = h('div', { class: 'voice', 'data-k': m.k, 'data-s': m.seconds || 0 },
    h('button', { class: 'play', 'aria-label': 'تشغيل', html: S.loading.has(m.k) ? '<span class="spin dark"></span>' : I.play, onclick: () => toggleVoice(m) }),
    h('div', { class: 'track' }, ...bars),
    h('button', { class: 'secs', 'aria-label': 'سرعة التشغيل', onclick: (e) => {
      e.stopPropagation();
      player.rate = player.rate === 1 ? 1.5 : player.rate === 1.5 ? 2 : 1;
      player.audio.playbackRate = player.rate;
      toast(`السرعة ×${player.rate}`, 1000);
    } }, secs(m.seconds)),
    h('div', { class: 'mic', html: m.type === 'ptt' ? I.mic : I.doc }));
  return el;
}

// الملف يُعرض داخل التطبيق، والمشاركة/الحفظ بزر مستقل: الآيفون يرفض navigator.share إن جاء
// بعد انتظار التنزيل (انتهت «لمسة المستخدم») — فكان الملف لا يفتح أبداً.
async function openDoc(m) {
  const u = (await mediaUrl(m)) || (await loadMedia(m));
  if (!u) return;
  const rec = await db.get('media', m.k);
  if (!rec?.blob) return;
  docViewer(m, u, rec.blob);
}

function docViewer(m, u, blob) {
  const name = m.fileName || 'ملف';
  const type = m.mime || blob.type || 'application/octet-stream';
  const f = new File([blob], name, { type });
  const kb = blob.size / 1024;
  const size = kb > 1024 ? `${(kb / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(kb))} KB`;
  const canPreview = /pdf|^image\/|^text\//i.test(type);
  const share = async () => {
    try {
      if (navigator.canShare?.({ files: [f] })) await navigator.share({ files: [f], title: name });
      else {
        const a = h('a', { href: u, download: name });
        document.body.append(a);
        a.click();
        a.remove();
      }
    } catch (e) {
      if (e?.name !== 'AbortError') toast('تعذّرت المشاركة');
    }
  };
  const el = h('div', { class: 'viewer doc-viewer', role: 'dialog', 'aria-label': name },
    h('header', { class: 'bar' },
      h('button', { class: 'icon-btn', 'aria-label': 'إغلاق', html: I.close, onclick: () => el.remove() }),
      h('h1', { dir: 'auto', style: 'font-size:15px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap' }, name),
      h('button', { class: 'icon-btn', 'aria-label': 'مشاركة أو حفظ', html: I.share || I.down, onclick: share })),
    canPreview
      ? h('iframe', { class: 'doc-frame', src: u, title: name })
      : h('div', { class: 'doc-card' }, h('span', { html: I.doc }), h('b', {}, name), h('span', {}, `${size} · ${type}`)),
    h('div', { class: 'doc-actions' },
      h('button', { class: 'btn block', onclick: share }, 'مشاركة / حفظ في الملفات'),
      h('button', { class: 'btn ghost block', onclick: () => window.open(u, '_blank') }, 'فتح في المتصفح')));
  app.append(el);
}

function viewImage(u, cap) {
  const el = h('div', { class: 'viewer', role: 'dialog' },
    h('header', { class: 'bar' }, h('button', { class: 'icon-btn', 'aria-label': 'إغلاق', html: I.close, onclick: () => el.remove() })),
    h('div', { class: 'body', onclick: () => el.remove() }, h('img', { src: u, alt: cap || 'صورة' })),
    cap ? h('div', { class: 'cap' }, cap) : null);
  app.append(el);
}

function flashTo(k) {
  const el = document.querySelector(`.msg[data-k="${CSS.escape(k)}"]`);
  if (!el) return toast('الرسالة الأصلية أقدم من المعروض');
  el.scrollIntoView({ block: 'center', behavior: 'smooth' });
  el.classList.remove('flash');
  void el.offsetWidth;
  el.classList.add('flash');
}

function longPress(el, fn) {
  let t = null;
  let sx = 0;
  let sy = 0;
  el.addEventListener('pointerdown', (e) => {
    sx = e.clientX;
    sy = e.clientY;
    t = setTimeout(() => {
      t = null;
      navigator.vibrate?.(20);
      fn();
    }, 450);
  });
  const cancel = () => t && (clearTimeout(t), (t = null));
  el.addEventListener('pointerup', cancel);
  el.addEventListener('pointercancel', cancel);
  el.addEventListener('pointermove', (e) => Math.hypot(e.clientX - sx, e.clientY - sy) > 10 && cancel());
  el.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    cancel();
    fn();
  });
}

function msgSheet(m) {
  if (m.deleted) return;
  const canReact = !m.temp && S.st.connected;
  const s = sheet(
    canReact ? h('div', { class: 'react-tray' }, ...['👍', '❤️', '😂', '😮', '😢', '🙏'].map((e) =>
      h('button', { 'aria-label': `تفاعل ${e}`, onclick: () => {
        s.remove();
        const mine = m.reacts?.me === e;
        wsSend({ t: 'react', chat: m.chat, target: { id: m.id, fromMe: m.fromMe, author: m.author }, emoji: mine ? '' : e });
      } }, e))) : null,
    !m.temp ? h('button', { onclick: () => { s.remove(); S.reply = m; paintReply(); $('.chat-screen')?._ta.focus(); } }, 'رد') : null,
    canForward(m) ? h('button', { onclick: () => { s.remove(); forwardSheet([m]); } }, 'توجيه') : null,
    canForward(m) ? h('button', { onclick: () => { s.remove(); startSel(m); } }, 'تحديد رسائل') : null,
    m.text || m.caption ? h('button', { onclick: () => { s.remove(); navigator.clipboard?.writeText(m.text || m.caption).then(() => toast('نُسخ')); } }, 'نسخ') : null,
    m.media && S.urls.has(m.k) ? h('button', { onclick: () => { s.remove(); openDoc(m); } }, 'حفظ / مشاركة') : null,
    m.fromMe && !m.temp && Date.now() - m.ts < 2 * 86400000 && S.st.connected
      ? h('button', { class: 'danger', onclick: () => { s.remove(); confirmSheet('حذف هذه الرسالة لدى الجميع؟', 'حذف لدى الجميع', () => wsSend({ t: 'revoke', chat: m.chat, target: { id: m.id, fromMe: true } })); } }, 'حذف لدى الجميع')
      : null,
    h('button', { class: 'danger', onclick: () => { s.remove(); confirmSheet('حذف الرسالة من هذا الجهاز فقط؟', 'حذف لديّ', () => deleteLocal(m)); } }, 'حذف لديّ'),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
}

function confirmSheet(q, label, fn) {
  const s = sheet(
    h('div', { style: 'padding:14px 10px;text-align:center;color:var(--muted)' }, q),
    h('button', { class: 'danger', onclick: () => { s.remove(); fn(); } }, label),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
}

async function deleteLocal(m) {
  await db.del('msgs', m.k);
  await db.del('media', m.k);
  S.thread.delete(m.k);
  S.elCache.delete(m.k);
  if (S.urls.has(m.k)) URL.revokeObjectURL(S.urls.get(m.k)), S.urls.delete(m.k);
  render();
}

function retrySheet(m) {
  const s = sheet(
    h('div', { style: 'padding:14px 10px;text-align:center;color:var(--muted)' }, 'لم تُرسل هذه الرسالة.'),
    h('button', { onclick: async () => {
      s.remove();
      if (m.type === 'text') {
        await deleteLocal(m);
        S.open = m.chat;
        sendText(m.text);
      } else {
        uploadFile(m.k);
      }
    } }, 'إعادة المحاولة'),
    h('button', { class: 'danger', onclick: () => { s.remove(); deleteLocal(m); } }, 'حذف'),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
}

// ── الإعدادات والربط ──
/** بطاقة ربط الرقم (QR أو رمز بالرقم) — في صفحة الربط وفي الإعدادات. */
function linkCard() {
  const steps = h('ol', {},
    h('li', {}, 'على الهاتف الذي فيه الرقم: افتح واتساب (أو واتساب للأعمال).'),
    h('li', {}, 'الإعدادات ← الأجهزة المرتبطة ← ربط جهاز.'),
    h('li', {}, 'وجّه كاميرا الهاتف نحو الرمز الظاهر هنا — تظهر محادثاتك خلال لحظات.'));
  const qr = h('div', { class: 'qr', 'aria-label': 'رمز QR للربط' });
  if (S.qr) {
    const doc = new DOMParser().parseFromString(S.qr, 'image/svg+xml');
    const root = doc.documentElement;
    if (root?.nodeName === 'svg') qr.append(document.importNode(root, true));
  } else {
    qr.append(h('span', { class: 'spin dark' }));
  }
  const phone = h('input', { class: 'input', type: 'tel', inputmode: 'tel', placeholder: 'رقم الحساب، مثل 0770 123 4567', 'aria-label': 'رقم الحساب' });
  return h('section', { class: 'card' },
    h('h2', {}, 'ربط رقم واتساب'),
    h('p', {}, 'يصبح هذا التطبيق «جهازاً مرتبطاً» مثل واتساب ويب. يبقى الهاتف هو الجهاز الأساسي للرقم.'),
    steps,
    S.linking || S.qr
      ? qr
      : h('button', { class: 'btn block', disabled: !S.wsOpen, onclick: () => { S.linking = true; S.qr = null; S.pairCode = null; wsSend({ t: 'link' }); render(); } }, 'إظهار رمز الربط'),
    S.qr ? h('p', { style: 'text-align:center' }, 'الرمز يتجدد تلقائياً كل بضع ثوانٍ') : null,
    S.qr ? h('button', { class: 'btn ghost block', disabled: !S.wsOpen, onclick: () => { S.qr = null; S.linking = true; wsSend({ t: 'link' }); render(); } }, 'لا يعمل الرمز؟ اعرض رمزاً جديداً') : null,
    h('details', { style: 'margin-top:12px' },
      h('summary', { style: 'color:var(--accent-dark);font-weight:600' }, 'الربط برقم الهاتف بدل المسح'),
      h('p', {}, 'مفيد إن كان الهاتف بعيداً عن الآيفون. يظهر رمز من 8 خانات تكتبه في إشعار واتساب على الهاتف.'),
      phone,
      h('button', { class: 'btn ghost block', disabled: !S.wsOpen, onclick: () => {
        const d = normalizePhone(phone.value);
        if (!d) return toast('اكتب رقم الحساب، مثل 0770 123 4567');
        S.pairCode = null;
        S.linking = true;
        wsSend({ t: 'pair', phone: d });
        toast('جارٍ طلب الرمز…');
      } }, 'طلب رمز الربط'),
      S.pairCode ? h('div', { class: 'code' }, S.pairCode.replace(/(.{4})(?=.)/, '$1-')) : null));
}

// صفحة الربط: أول ما يراه حساب جديد. الرمز يُطلب تلقائياً (بعد مهلة قصيرة كي لا يسبق
// استعادة نسخة محفوظة على هذا الجهاز).
function linkScreen() {
  return h('div', { class: 'screen' },
    h('header', { class: 'bar big' }, h('div', { class: 'row' }, h('h1', {}, 'اربط رقمك'))),
    h('div', { id: 'banners' }),
    h('main', { class: 'page with-tabs', id: 'linkpage' }),
    tabs());
}
function paintLink() {
  $('#banners')?.replaceChildren(...banners().filter((b) => !/غير مرتبط/.test(b.textContent)));
  const box = $('#linkpage');
  if (!box) return;
  // لا نعيد البناء إلا إن تغيّر شيء: رقم يُكتب في خانة «الربط برقم الهاتف» لا يُمحى مع كل تحديث
  const sig = `${S.qr ? S.qr.length + S.qr.slice(-40) : ''}|${S.linking}|${S.pairCode}|${S.wsOpen}`;
  if (box._sig !== sig) {
    box._sig = sig;
    // الرمز يتجدد كل ~20 ثانية: نُبقي خانة «الربط برقم الهاتف» مفتوحة وما كُتب فيها
    const wasOpen = box.querySelector('details')?.open;
    const typed = box.querySelector('input[type=tel]')?.value || '';
    const focused = document.activeElement?.matches?.('#linkpage input[type=tel]');
    box.replaceChildren(linkCard());
    const d = box.querySelector('details');
    if (d && wasOpen) d.open = true;
    const inp = box.querySelector('input[type=tel]');
    if (inp && typed) inp.value = typed;
    if (inp && focused) inp.focus();
  }
  if (!S.linking && !S.qr && S.wsOpen && !S.autoLinkT) {
    S.autoLinkT = setTimeout(() => {
      S.autoLinkT = 0;
      if (mounted !== 'link' || S.linking || S.qr || !S.wsOpen || S.restoring || S.st.linked || document.visibilityState !== 'visible') return;
      S.linking = true;
      S.pairCode = null;
      wsSend({ t: 'link' });
      render();
    }, 1200);
  }
}

function settingsScreen() {
  return h('div', { class: 'screen' },
    h('header', { class: 'bar big' }, h('div', { class: 'row' }, h('h1', {}, 'الإعدادات'))),
    h('div', { id: 'banners' }),
    h('main', { class: 'page with-tabs', id: 'settings' }),
    tabs());
}

function paintSettings() {
  $('#banners')?.replaceChildren(...banners());
  const box = $('#settings');
  if (!box) return;
  const st = S.st;
  const led = st.linked && st.connected ? 'on' : st.linked ? 'warn' : '';
  const cards = [];
  cards.push(h('section', { class: 'card' },
    h('div', { class: 'status' }, h('span', { class: `led ${led}` }),
      h('div', {}, h('h2', { style: 'margin:0' }, st.linked ? st.name || 'حساب مرتبط' : 'غير مرتبط'),
        h('p', { style: 'direction:ltr;text-align:right' }, st.linked ? fmtNum(st.me) : S.wsOpen ? 'الخادم يعمل — الحساب غير مرتبط' : 'لا اتصال بالخادم'))),
    st.linked ? h('p', {}, st.connected ? 'متصل بواتساب ويستقبل الرسائل.' : 'غير متصل لحظياً — يعيد الاتصال تلقائياً.') : null));

  if (!st.linked) cards.push(linkCard());

  const pushTxt = { on: 'مفعّلة على هذا الجهاز ✓', off: 'غير مفعّلة', denied: 'ممنوعة من إعدادات الآيفون', unsupported: 'تحتاج إضافة التطبيق إلى الشاشة الرئيسية', error: 'تعذّر التفعيل' }[S.push] || '';
  const ps = st.diag?.push;
  cards.push(h('section', { class: 'card' },
    h('h2', {}, 'الإشعارات'),
    h('p', {}, pushTxt),
    st.diag ? h('p', { style: 'color:var(--muted);font-size:14px' },
      `أجهزة مشتركة: ${st.diag.subs ?? 0} · أُرسل ${ps?.sent ?? 0}${ps?.failed ? ` · فشل ${ps.failed}` : ''}`,
      ps?.lastError ? h('br') : null, ps?.lastError ? `آخر خطأ: ${ps.lastError}` : null) : null,
    S.push !== 'on'
      ? h('button', { class: 'btn block', onclick: () => enablePush(true) }, 'تفعيل الإشعارات')
      : h('button', { class: 'btn ghost block', onclick: testPush }, 'إرسال إشعار تجريبي')));

  const kvs = h('div', {});
  cards.push(h('section', { class: 'card' }, h('h2', {}, 'التخزين على هذا الجهاز'), kvs,
    h('button', { class: 'btn block', onclick: cleanupSheet }, 'تفريغ مساحة (حذف الملفات المنزّلة)'),
    h('button', { class: 'btn ghost block', onclick: async () => {
      const ok = await navigator.storage?.persist?.();
      toast(ok ? 'البيانات محمية من الحذف التلقائي' : 'النظام لم يوافق — البيانات تبقى ما دام التطبيق على الشاشة الرئيسية');
    } }, 'حماية البيانات من الحذف التلقائي')));
  fillStorage(kvs);

  if (st.store) {
    cards.push(h('section', { class: 'card' },
      h('h2', {}, 'الحفظ على الخادم'),
      h('p', {}, st.store.ok === false
        ? `هنا وقع خطأ في حفظ الحالة: ${st.store.error || ''}`
        : st.store.at ? `آخر حفظ: ${dayLabel(st.store.at)} ${tf.format(st.store.at)} — إن أُعيد تشغيل الخادم يستعيد الربط وحده.` : 'يُحفظ خلال دقائق من أول ربط.')));
  }
  if (st.linked) {
    cards.push(h('section', { class: 'card' },
      h('h2', {}, 'نسخة الربط'),
      h('p', {}, S.backupAt ? `محفوظة على الآيفون (${tf.format(S.backupAt)}). إن مُسح خادم الاستضافة يعيدها التطبيق دون ربط جديد.` : 'تُحفظ تلقائياً خلال دقيقة.'),
      h('button', { class: 'btn danger block', onclick: () => confirmSheet('فك ربط هذا الجهاز من الرقم؟ تبقى المحادثات المحفوظة هنا.', 'فك الربط', async () => {
        await db.setKv('session', null);
        S.backupRev = 0;
        S.backupAt = 0;
        wsSend({ t: 'unlink' });
      }) }, 'فك الربط')));
  }

  cards.push(h('section', { class: 'card' },
    h('h2', {}, 'سجل الخادم'),
    h('p', { style: 'color:var(--muted);font-size:14px' }, 'ما يحدث في الخادم الآن: الرسائل الواصلة من واتساب، الانقطاعات، والأخطاء. لا نصوص رسائل فيه.'),
    S.logs ? h('pre', { class: 'logs', dir: 'ltr' }, S.logs) : null,
    h('div', { style: 'display:grid;grid-template-columns:1fr 1fr;gap:8px' },
      h('button', { class: 'btn ghost block', onclick: loadLogs }, S.logs ? 'تحديث السجل' : 'عرض السجل'),
      S.logs ? h('button', { class: 'btn ghost block', onclick: () => navigator.clipboard?.writeText(S.logs).then(() => toast('نُسخ السجل'), () => toast('تعذّر النسخ')) }, 'نسخ') : null)));

  cards.push(h('section', { class: 'card' },
    h('h2', {}, 'حول'),
    h('div', { class: 'kv' }, h('span', {}, 'التطبيق'), h('span', {}, VERSION)),
    h('div', { class: 'kv' }, h('span', {}, 'الخادم'), h('span', {}, st.v || '—')),
    h('div', { class: 'kv' }, h('span', {}, 'واتساب ويب'), h('span', { style: 'direction:ltr' }, st.diag ? `${st.diag.wa || '—'} · baileys ${st.diag.lib || '—'}` : '—')),
    st.diag?.ptt ? h('div', { class: 'kv' }, h('span', {}, 'آخر بصمة'), h('span', { style: 'direction:ltr;font-size:12px' },
      `${st.diag.ptt.inMime} ${Math.round(st.diag.ptt.inBytes / 1024)}KB → ${Math.round(st.diag.ptt.outBytes / 1024)}KB ${st.diag.ptt.vendor} ${st.diag.ptt.seconds}s` +
      (st.diag.ptt.sent ? ` · ${st.diag.ptt.sent.path} ptt=${st.diag.ptt.sent.ptt}` : ''))) : null,
    h('div', { class: 'kv' }, h('span', {}, 'وارد منذ التشغيل'), h('span', {}, st.diag ? `${st.diag.incoming} · معروض ${st.diag.shown}${st.diag.undecryptable ? ` · لم يُفك ${st.diag.undecryptable}` : ''}` : '—')),
    h('div', { class: 'kv' }, h('span', {}, 'من'), h('span', { style: 'direction:rtl' }, 'برنامج الناصر — حساب المالك')),
    h('button', { class: 'btn danger block', onclick: () => confirmSheet('مسح كل المحادثات والوسائط من هذا الجهاز؟ لا يمكن التراجع.', 'مسح', wipeLocal) }, 'مسح المحادثات من هذا الجهاز')));

  // الحساب على هذا الجهاز: لكل جهاز حسابه (دعوة من برنامج الناصر)
  if (!S.acc && !S.accLoading) {
    S.accLoading = true;
    apiJson('/api/account').then((j) => { S.acc = j.ok ? j : { old: true }; render(true); }).catch(() => { S.acc = { old: true }; });
  }
  const acc = S.acc;
  cards.push(h('section', { class: 'card' },
    h('h2', {}, 'الحساب على هذا الجهاز'),
    acc && !acc.old
      ? h('p', {}, acc.main ? 'الحساب الرئيسي (مفتاح المالك).' : `حساب الرقم المربوط (${acc.id}) — يراه فقط من ربط هذا الرقم بهاتفه${acc.devices > 1 ? ` · ${acc.devices} أجهزة` : ''}.`,
        h('br'), h('span', { style: 'color:var(--muted);font-size:14px' }, `الحسابات على الخادم: ${acc.accounts} من ${acc.max}`))
      : h('p', {}, '—'),
    h('button', { class: 'btn ghost block', onclick: () => confirmSheet('الخروج من الحساب على هذا الجهاز؟ تُحذف محادثاته من هنا فقط، ويبقى الحساب على الخادم وأجهزته الأخرى.', 'خروج', async () => {
      await api('/api/device', { method: 'DELETE' }).catch(() => {});
      await forgetAccount();
      location.replace(location.pathname);
    }) }, 'الخروج من الحساب على هذا الجهاز'),
    acc && !acc.old && !acc.main
      ? h('button', { class: 'btn danger block', style: 'margin-top:8px', onclick: () => confirmSheet('حذف هذا الحساب من الخادم نهائياً؟ يُفك ربط واتساب وتُحذف محادثاته من الخادم ومن هذا الجهاز.', 'حذف الحساب', async () => {
        wsSend({ t: 'unlink' }); // يُفك ربط واتساب أولاً فيختفي الجهاز من «الأجهزة المرتبطة» في الهاتف
        await new Promise((r) => setTimeout(r, 1500));
        await api('/api/account', { method: 'DELETE' }).catch(() => {});
        await forgetAccount();
        location.replace(location.pathname);
      }) }, 'حذف الحساب من الخادم')
      : null));
  const y = box.scrollTop;
  const typing = document.activeElement?.matches?.('#settings input, #settings textarea');
  if (typing) return; // لا نعيد الرسم أثناء الكتابة في حقل
  box.replaceChildren(...cards);
  box.scrollTop = y;
}

const MEDIA_KINDS = [['image', 'الصور'], ['video', 'الفيديو'], ['voice', 'البصمات والصوت'], ['document', 'المستندات'], ['sticker', 'الملصقات']];
const kindOf = (t) => (t === 'ptt' || t === 'audio' ? 'voice' : t);
// ‎⁦…⁩ يعزل الرقم والوحدة اللاتينية حتى لا ينقلب ترتيبهما داخل جملة عربية
const mb = (b) => `\u2066${b >= 1048576 ? `${(b / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`}\u2069`;

/** الملفات المنزّلة على هذا الجهاز: نوعها وتاريخ رسالتها وحجمها (الرسائل نفسها لا تُعدّ). */
function mediaFiles() {
  return db.tx(['media', 'msgs'], 'readonly', ({ media, msgs }) => new Promise((res, rej) => {
    const out = [];
    const r = media.openCursor();
    r.onsuccess = () => {
      const c = r.result;
      if (!c) return res(out);
      const v = c.value;
      if (v.k.startsWith('av|')) out.push({ k: v.k, kind: 'avatar', ts: v.at, size: v.blob?.size || 0 });
      else {
        const k = v.k;
        const size = v.blob?.size || 0;
        const q = msgs.get(k);
        q.onsuccess = () => out.push({ k, kind: kindOf(q.result?.type || 'document'), ts: q.result?.ts || v.at, size, ref: !!q.result?.ref });
      }
      c.continue();
    };
    r.onerror = () => rej(r.error);
  }));
}

async function fillStorage(el) {
  const n = await db.count('msgs');
  const est = await navigator.storage?.estimate?.().catch(() => null);
  const persisted = await navigator.storage?.persisted?.().catch(() => false);
  const files = await mediaFiles().catch(() => []);
  const by = {};
  for (const f of files) {
    by[f.kind] = by[f.kind] || { n: 0, b: 0 };
    by[f.kind].n++;
    by[f.kind].b += f.size;
  }
  const quota = est?.quota ? ` من \u2066${(est.quota / 1073741824).toFixed(0)} GB\u2069 متاحة` : '';
  el.replaceChildren(
    h('div', { class: 'kv' }, h('span', {}, 'المستعمل'), h('span', {}, est ? `${mb(est.usage)}${quota}` : '—')),
    h('div', { class: 'kv' }, h('span', {}, 'الرسائل'), h('span', {}, n.toLocaleString('en'))),
    ...MEDIA_KINDS.filter(([k]) => by[k]).map(([k, t]) => h('div', { class: 'kv' }, h('span', {}, t), h('span', {}, `${by[k].n} ملف · ${mb(by[k].b)}`))),
    h('div', { class: 'kv' }, h('span', {}, 'محمية من الحذف التلقائي'), h('span', {}, persisted ? 'نعم' : 'لا')),
  );
}

/** تفريغ مساحة: يحذف الملفات المنزّلة فقط؛ الرسالة تبقى في المحادثة ويُعاد تنزيل ملفها عند الضغط. */
function cleanupSheet() {
  const kindSel = h('select', { class: 'input', style: 'direction:rtl;text-align:right' },
    h('option', { value: 'all' }, 'كل الملفات'), ...MEDIA_KINDS.map(([k, t]) => h('option', { value: k }, t)));
  const ageSel = h('select', { class: 'input', style: 'direction:rtl;text-align:right' },
    ...[[365, 'أقدم من سنة'], [180, 'أقدم من 6 أشهر'], [90, 'أقدم من 3 أشهر'], [30, 'أقدم من شهر'], [7, 'أقدم من أسبوع'], [0, 'كلها مهما كان عمرها']].map(([d, t]) => h('option', { value: String(d) }, t)));
  const info = h('p', { style: 'margin:10px 4px 0;color:var(--muted);font-size:14px' }, '…');
  let pick = [];
  const calc = async () => {
    const days = Number(ageSel.value);
    const cut = Date.now() - days * 86400000;
    const files = await mediaFiles().catch(() => []);
    pick = files.filter((f) => f.kind !== 'avatar' && (kindSel.value === 'all' || f.kind === kindSel.value) && (!days || f.ts < cut));
    const bytes = pick.reduce((a, f) => a + f.size, 0);
    const noRef = pick.filter((f) => !f.ref).length;
    info.textContent = pick.length
      ? `سيُحذف ${pick.length} ملفاً (${mb(bytes)}). الرسائل تبقى، وتُنزَّل الملفات من جديد عند فتحها${noRef ? ` — ${noRef} منها قديم قد لا يُعاد تنزيله إلا إن بقي على الهاتف` : ''}.`
      : 'لا ملفات منزّلة تطابق الاختيار.';
  };
  kindSel.addEventListener('change', calc);
  ageSel.addEventListener('change', calc);
  calc();
  const s = sheet(
    h('div', { style: 'padding:8px 8px 4px' }, h('b', {}, 'تفريغ مساحة'), kindSel, ageSel, info),
    h('button', { class: 'danger', onclick: async () => {
      if (!pick.length) return s.remove();
      await db.tx('media', 'readwrite', ({ media }) => { for (const f of pick) media.delete(f.k); });
      for (const f of pick) {
        const u = S.urls.get(f.k);
        if (u) URL.revokeObjectURL(u);
        S.urls.delete(f.k);
        S.elCache.delete(f.k);
      }
      s.remove();
      toast(`حُذف ${pick.length} ملفاً من هذا الجهاز`);
      render(true);
    } }, 'حذف الملفات'),
    h('button', { onclick: () => s.remove() }, 'إلغاء'),
  );
}

async function wipeLocal() {
  await db.tx(['msgs', 'chats', 'media'], 'readwrite', (s) => {
    s.msgs.clear();
    s.chats.clear();
    s.media.clear();
  });
  S.chats.clear();
  S.thread.clear();
  for (const u of S.urls.values()) URL.revokeObjectURL(u);
  S.urls.clear();
  S.elCache.clear();
  toast('مُسحت المحادثات من هذا الجهاز');
  render(true);
}

// ── شاشة المفتاح والتثبيت ──
function showKeyScreen(msg) {
  S.key = '';
  try {
    localStorage.removeItem('oc_key');
  } catch {
    // لا شيء
  }
  S.ws?.close();
  mounted = 'key';
  const input = h('input', { class: 'input', placeholder: 'مفتاح الدخول', autocomplete: 'off', autocapitalize: 'off', spellcheck: 'false', 'aria-label': 'مفتاح الدخول' });
  const go2 = async () => {
    const k = input.value.trim().replace(/^.*[#&]k=/, '');
    if (k.length < 24) return toast('المفتاح قصير');
    const r = await fetch(engineUrl('/api/vapid'), { headers: { 'x-key': k }, cache: 'no-store' }).catch(() => null);
    if (!r) return toast('لا اتصال بالخادم');
    if (r.status === 401) return toast('المفتاح غير صحيح');
    try {
      localStorage.setItem('oc_key', k);
    } catch {
      // لا شيء
    }
    location.reload();
  };
  app.replaceChildren(h('div', { class: 'screen' },
    h('header', { class: 'bar' }, h('h1', {}, 'رسائل المالك')),
    h('main', { class: 'page' }, h('section', { class: 'card' },
      h('h2', {}, 'هذا الجهاز بلا حساب بعد'),
      msg ? h('p', {}, msg) : null,
      h('ol', {},
        h('li', {}, 'في برنامج الناصر: رسائل المالك ← بطاقة «جهاز جديد».'),
        h('li', {}, 'امسح الرمز بكاميرا هذا الجهاز، أو افتح «رابط الدعوة» المرسل لك.'),
        h('li', {}, 'يُنشأ لهذا الجهاز حساب خاص، ثم يطلب منك ربط رقم واتساب.')),
      h('p', {}, 'لا تحتاج أي رمز أو مفتاح تكتبه هنا.'),
      h('details', { style: 'margin-top:10px' },
        h('summary', { style: 'color:var(--accent-dark);font-weight:600' }, 'عندي مفتاح حساب'),
        h('p', {}, 'المفتاح يفتح حساباً موجوداً بكل محادثاته. لا تكتب هنا مفتاح الحساب الرئيسي على جهاز شخص آخر.'),
        input,
        h('button', { class: 'btn block', onclick: go2 }, 'دخول'))))));
}

function installScreen() {
  mounted = 'install';
  app.replaceChildren(h('div', { class: 'screen' },
    h('header', { class: 'bar' }, h('h1', {}, 'رسائل المالك')),
    h('main', { class: 'page' },
      h('section', { class: 'card', style: 'text-align:center' },
        h('img', { src: 'icon-192.png', alt: '', width: 88, height: 88, style: 'border-radius:20px;margin:6px auto 10px;display:block' }),
        h('h2', {}, 'ثبّته على الشاشة الرئيسية'),
        h('p', {}, 'حتى تصلك الإشعارات ويعمل كتطبيق مستقل:'),
        h('ol', { style: 'text-align:right' },
          h('li', {}, 'اضغط زر المشاركة ', h('span', { style: 'display:inline-block;width:18px;vertical-align:middle;color:var(--accent-dark)', html: I.share }), ' أسفل Safari.'),
          h('li', {}, 'اختر «إضافة إلى الشاشة الرئيسية».'),
          h('li', {}, 'افتح «رسائل المالك» من أيقونتها.')),
        h('button', { class: 'btn ghost block', onclick: () => { sessionStorage.setItem('oc_skip', '1'); start(); } }, 'المتابعة في المتصفح')))));
}

// ───────────────────────── الإقلاع ─────────────────────────
async function start() {
  await db.open();
  for (const c of await db.all('chats')) S.chats.set(c.jid, c);
  S.seq = await db.kv('seq', 0);
  const saved = await db.kv('session', null);
  S.backupRev = saved?.rev || 0;
  S.backupAt = saved?.at || 0;
  mounted = null;
  render(true);
  connect();
  badge();
  if ('Notification' in window && Notification.permission === 'granted') enablePush(false);
  else {
    S.push = 'Notification' in window ? (Notification.permission === 'denied' ? 'denied' : 'off') : 'unsupported';
    if (S.push === 'off') prefetchVapid(); // جاهز قبل أن يضغط «تفعيل الإشعارات»
  }
  navigator.storage?.persist?.().catch(() => {}); // تطبيق الشاشة الرئيسية: يُمنح غالباً بلا سؤال
  const want = new URLSearchParams(location.search).get('chat');
  if (want) openChat(want);
}

// ───────────────────────── حساب لكل جهاز (دعوة من برنامج الناصر) ─────────────────────────
function readInvite() {
  const m = location.hash.match(/[#&]i=([^&]+)/);
  return m ? decodeURIComponent(m[1]).trim() : null;
}

function plainScreen(title, text, ...buttons) {
  mounted = 'plain';
  app.replaceChildren(h('div', { class: 'screen' },
    h('header', { class: 'bar' }, h('h1', {}, 'رسائل المالك')),
    h('main', { class: 'page' }, h('section', { class: 'card', style: 'text-align:center' },
      h('img', { src: 'icon-192.png', alt: '', width: 72, height: 72, style: 'border-radius:18px;margin:6px auto 10px;display:block' }),
      h('h2', {}, title), text ? h('p', {}, text) : null, ...buttons))));
}

/** يمسح كل ما يخص الحساب على هذا الجهاز: المحادثات، الإشعارات (اشتراكها تابع للحساب)، المفتاح. */
// أثناء الخروج تُغلق قاعدة البيانات، وما كان في الطريق من كتابات يفشل — هذا متوقع لا خطأ
window.addEventListener('unhandledrejection', (e) => {
  if (S.leaving) e.preventDefault();
});
window.addEventListener('error', (e) => {
  if (S.leaving) e.preventDefault();
});

async function forgetAccount() {
  S.leaving = true;
  try {
    const reg = await navigator.serviceWorker?.getRegistration();
    const sub = await reg?.pushManager?.getSubscription();
    await sub?.unsubscribe();
  } catch {}
  try {
    S.ws?.close();
  } catch {}
  try {
    db.d?.close();
  } catch {}
  await new Promise((r) => {
    const q = indexedDB.deleteDatabase('owner-chat');
    q.onsuccess = q.onerror = q.onblocked = () => r();
  });
  for (const k of ['oc_key', 'oc_vapid', 'oc_vapid_pub']) {
    try {
      localStorage.removeItem(k);
    } catch {}
  }
}

/** يحوّل الدعوة إلى حساب جديد مستقل لهذا الجهاز. يعيد true إن صار عندنا مفتاح نكمل به. */
async function redeemInvite(inv) {
  const clearHash = () => history.replaceState(null, '', location.pathname + location.search);
  if (lsGet('oc_key')) {
    const yes = await new Promise((done) => plainScreen('هذا الجهاز مرتبط بحساب',
      'الرمز الذي فتحته يُنشئ حساباً جديداً مستقلاً. إن أنشأته تُحذف محادثات الحساب الحالي من هذا الجهاز (تبقى على الخادم وفي أجهزته الأخرى).',
      h('button', { class: 'btn block', onclick: () => done(true) }, 'إنشاء حساب جديد'),
      h('button', { class: 'btn ghost block', style: 'margin-top:8px', onclick: () => done(false) }, 'إبقاء الحساب الحالي')));
    if (!yes) {
      clearHash();
      return true;
    }
  }
  plainScreen('جارٍ تجهيز حسابك…', 'لحظات — يُنشأ لهذا الجهاز حساب خاص به.', h('span', { class: 'spin dark', style: 'display:block;margin:12px auto' }));
  let r = null;
  let j = {};
  try {
    r = await fetch(engineUrl('/api/invite'), { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ invite: inv }), cache: 'no-store' });
    j = await r.json().catch(() => ({}));
  } catch {}
  if (!r || !j.ok || !j.key) {
    const why = !r
      ? 'لا اتصال بالخادم — تأكد من الإنترنت وأعد فتح الرابط.'
      : { expired: 'انتهت صلاحية الرمز (30 دقيقة). اعرض رمزاً جديداً في برنامج الناصر وامسحه.', used: standalone()
        ? 'هذه الأيقونة أُضيفت من نسخة قديمة فحملت رابط الدعوة بدل حسابك. حسابك محفوظ في سفاري: احذف هذه الأيقونة، افتح سفاري على الصفحة نفسها، ثم مشاركة ← إضافة إلى الشاشة الرئيسية من جديد.'
        : 'هذا الرمز استُعمل من قبل. كل رمز لجهاز واحد — اعرض رمزاً جديداً في برنامج الناصر.', full: `وصل الخادم إلى الحد الأقصى للحسابات (${j.max || 3}). احذف حساباً لم تعد تحتاجه من إعداداته أولاً.`, bad: 'الرمز غير صالح لهذا الخادم.' }[j.error] || `تعذّر إنشاء الحساب (${j.error || r.status}).`;
    clearHash();
    plainScreen('لم يُنشأ الحساب', why, lsGet('oc_key') ? h('button', { class: 'btn block', onclick: () => location.reload() }, 'متابعة بالحساب الحالي') : null);
    return false;
  }
  await forgetAccount();
  lsSet('oc_key', j.key);
  // «إضافة إلى الشاشة الرئيسية» تحفظ الرابط الذي حُمّلت به الصفحة، لا الرابط الظاهر بعد تعديله.
  // فنعيد التحميل على رابط المفتاح: هكذا تفتح الأيقونة الحساب نفسه (تخزينها منفصل عن سفاري)،
  // ولا تحمل رابط الدعوة الذي لا يصلح إلا مرة واحدة.
  history.replaceState(null, '', `${location.pathname}${location.search}#k=${encodeURIComponent(j.key)}`);
  location.reload();
  await new Promise(() => {});
  return true;
}

/** في المتصفح (لا من أيقونة الشاشة الرئيسية): إن حُمّلت الصفحة بلا مفتاح في رابطها وعلى الجهاز
 *  مفتاح محفوظ، نعيد تحميلها على رابط المفتاح مرة واحدة — كي تحمله «إضافة إلى الشاشة الرئيسية». */
function keyInLoadUrl(key) {
  if (standalone() || !key || /[#&]k=/.test(LOAD_HASH)) return false;
  try {
    if (sessionStorage.getItem('oc_kurl')) return false; // مرة واحدة: لا حلقة إن أسقط المتصفح الرابط
    sessionStorage.setItem('oc_kurl', '1');
  } catch {
    return false;
  }
  history.replaceState(null, '', `${location.pathname}${location.search}#k=${encodeURIComponent(key)}`);
  location.reload();
  return true;
}

/** بعد الربط: إن كان الرقم المربوط له حساب سابق على الخادم ينتقل هذا الجهاز إليه
 *  (كما يفتح واتساب حسابك بمحادثاته على أي جهاز تربطه). */
async function checkMerge() {
  try {
    const j = await apiJson('/api/account');
    if (!j.merged || !j.key) return;
    plainScreen('حسابك موجود', 'هذا الرقم مفتوح من قبل على الخادم — ننقلك إلى حسابه بمحادثاته…', h('span', { class: 'spin dark', style: 'display:block;margin:12px auto' }));
    const key = j.key;
    await forgetAccount();
    lsSet('oc_key', key);
    history.replaceState(null, '', `${location.pathname}${location.search}#k=${encodeURIComponent(key)}`);
    setTimeout(() => location.reload(), 600);
  } catch {}
}

async function boot() {
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js', { scope: './' }).catch(() => {});
  const inv = readInvite();
  if (inv && !(await redeemInvite(inv))) return;
  S.key = readKey();
  if (!S.key) return showKeyScreen();
  if (keyInLoadUrl(S.key)) return;
  if (isIOS() && !standalone() && !sessionStorage.getItem('oc_skip')) return installScreen();
  try {
    await start();
  } catch (e) {
    app.replaceChildren(h('div', { class: 'empty' }, h('h2', {}, 'هنا وقع خطأ'), h('p', {}, String(e?.message || e))));
  }
}

window.addEventListener('online', () => render());
window.addEventListener('offline', () => render());
boot();
