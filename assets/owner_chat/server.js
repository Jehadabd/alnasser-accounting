// رسائل المالك — المحرك (برنامج الناصر، ميزة حساب المالك)
//
// يرتبط برقم واتساب كـ«جهاز مرتبط» (مثل واتساب ويب)، ويمرّر المحادثات إلى تطبيق
// الويب على الآيفون، ويستقبل منه ما يُرسل. يخدم تطبيق الويب نفسه من المجلد public.
//
//   • المحادثات تُحفظ على الآيفون. هنا فقط: طابور ما لم يستلمه الآيفون بعد (يُحذف
//     بعد الاستلام)، ومراجع الوسائط حتى تُنزّل (14 يوماً على الأكثر). كلها مشفّرة.
//   • جلسة الربط مشفّرة (AES-256-GCM من ACCESS_KEY)، ونسخة منها عند الآيفون: إن
//     مُسح قرص الاستضافة المجانية يعيدها الآيفون فلا يلزم ربط جديد.
//   • كل طلب يحمل ACCESS_KEY. لا شيء يُخدم بلا مفتاح إلا ملفات الواجهة و/ping.
//   • الإشعارات Web Push (iOS 16.4+ للتطبيق المضاف إلى الشاشة الرئيسية).
//   • البصمة: الآيفون يسجّل AAC ⇒ تُحوَّل إلى OGG/Opus (بصمة واتساب)، والواردة
//     OGG/Opus ⇒ AAC ليشغّلها الآيفون. ffmpeg من ffmpeg-static.
//   • استضافة قرصها يُمسح (Render المجاني وأمثاله): مع GH_TOKEN و STATE_REPO تُحفظ الحالة كلها
//     (الربط، الطابور، مفتاح الإشعارات…) مشفّرةً في مستودع GitHub خاص — كل حفظ يحل محل
//     السابق (التزام بلا أب) فلا يكبر السجل — وتُستعاد عند الإقلاع دون الآيفون.
//     (HF_TOKEN + STORE_REPO على مستودع بيانات Hugging Face بديل مدعوم.)
//   • لا ينام: يزور رابطه العام (PUBLIC_URL أو RENDER_EXTERNAL_URL) كل 10 دقائق.
//
// المتغيرات: ACCESS_KEY (إلزامي، 24+ حرفاً)، PORT (8080)، HOST (0.0.0.0)، STATE_DIR (./data)،
//            GH_TOKEN + STATE_REPO (اختياري)، PUBLIC_URL (اختياري؛ في Render يُعرف وحده)

import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import pino from 'pino';
import QRCode from 'qrcode';
import webpush from 'web-push';
import { WebSocketServer } from 'ws';
import ffmpegPath from 'ffmpeg-static';
import makeWASocket, {
  BufferJSON,
  DisconnectReason,
  downloadMediaMessage,
  fetchLatestBaileysVersion,
  getContentType,
  initAuthCreds,
  jidNormalizedUser,
  normalizeMessageContent,
  proto,
} from 'baileys';
import * as BaileysNS from 'baileys';

const HERE = path.dirname(fileURLToPath(import.meta.url));

// .env بجانب الخادم (اختياري): KEY=VALUE
try {
  for (const line of fs.readFileSync(path.join(HERE, '.env'), 'utf8').split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*)\s*$/);
    if (m && process.env[m[1]] === undefined) process.env[m[1]] = m[2].replace(/^["']|["']$/g, '');
  }
} catch {
  // المتغيرات من المنصة
}

const VERSION = '1.10.0';

// ── سجل الخادم داخل التطبيق: آخر 400 سطر (رسائل الخادم + أخطاء مكتبة واتساب) يقرؤها صاحب المفتاح
// من إعدادات الآيفون — بلا حاجة لفتح لوحة الاستضافة. لا نصوص رسائل فيه.
const LOG_MAX = 400;
const logRing = [];
function ringPush(level, args) {
  const line = args.map((a) => (typeof a === 'string' ? a : a instanceof Error ? a.message : JSON.stringify(a))).join(' ');
  logRing.push(`${new Date().toISOString().slice(11, 19)} ${level === 'error' ? '✖' : level === 'warn' ? '!' : '·'} ${line.slice(0, 400)}`);
  if (logRing.length > LOG_MAX) logRing.splice(0, logRing.length - LOG_MAX);
}
for (const level of ['log', 'warn', 'error']) {
  const orig = console[level].bind(console);
  console[level] = (...a) => {
    ringPush(level, a);
    orig(...a);
  };
}
const HOST = process.env.HOST || '0.0.0.0';
const PORT = Number(process.env.PORT || 8080);
const ACCESS_KEY = (process.env.ACCESS_KEY || '').trim();
const STATE_DIR = pickStateDir();
const PUBLIC_DIR = path.join(HERE, 'public');
const MAX_UPLOAD = 64 * 1024 * 1024;
const QUEUE_MAX = 6000; // سجل مشترك لكل الأجهزة (لا يُحذف عند الاستلام): جهاز جديد يجد المحادثات
const MEDIA_DAYS = 14;
const HISTORY_PER_CHAT = 40;
const HISTORY_MAX = 4000;

if (ACCESS_KEY.length < 24) {
  // بلا مفتاح لا يعمل شيء — لكن لا نخرج: الخروج يُظهر في المنصة «فشل النشر» بلا سبب.
  // نبقى نرد على /ping بسبب واضح يقرؤه برنامج الناصر، وعلى غيره برسالة نصية.
  const msg = 'ACCESS_KEY مفقود أو أقصر من 24 حرفاً — أضفه في متغيرات البيئة على الاستضافة (زر «نسخ .env» في شاشة «رسائل المالك») ثم أعد النشر';
  console.error(msg);
  http.createServer((req, res) => {
    const ping = (req.url || '').split('?')[0] === '/ping';
    res.writeHead(ping ? 200 : 503, {
      'content-type': ping ? 'application/json' : 'text/plain; charset=utf-8',
      'access-control-allow-origin': '*',
      'cache-control': 'no-store',
    });
    res.end(ping ? JSON.stringify({ ok: false, app: 'owner-chat', v: VERSION, error: 'no-key' }) : msg);
  }).listen(PORT, HOST);
  await new Promise(() => {}); // يوقف تقييم باقي الملف؛ الخادم الصغير يبقى يعمل
}

// مجلد الحالة: بعض الاستضافات تشغّل الحاوية بنظام ملفات لا يُكتب فيه (ظهر على Hostless:
// ‎ENOENT '/app/data'). نجرّب بالترتيب ونأخذ أول مجلد يقبل الكتابة فعلاً؛ المؤقت يكفي لأن
// الحالة محفوظة مشفّرة على GitHub/HF وتُستعاد عند كل تشغيل.
function pickStateDir() {
  const tries = [process.env.STATE_DIR, path.join(HERE, 'data'), path.join(os.tmpdir(), 'owner-chat-data')];
  for (const d of [...new Set(tries.filter(Boolean))]) {
    try {
      fs.mkdirSync(d, { recursive: true });
      const probe = path.join(d, `.w${process.pid}`);
      fs.writeFileSync(probe, '1');
      fs.rmSync(probe, { force: true });
      if (d !== tries[0]) console.error(`مجلد الحالة: ${d} (البديل)`);
      return d;
    } catch (e) {
      console.error(`مجلد الحالة ${d} لا يُكتب فيه (${e.code || e.message}) — أجرّب التالي`);
    }
  }
  throw new Error('لا يوجد مجلد قابل للكتابة لحالة الخادم');
}

// ─────────────────────────── التشفير والملفات ───────────────────────────
const encKey = crypto.createHash('sha256').update(`alnaser-owner-chat:${ACCESS_KEY}`).digest();

function encrypt(obj) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', encKey, iv);
  const data = Buffer.concat([c.update(JSON.stringify(obj, BufferJSON.replacer), 'utf8'), c.final()]);
  return Buffer.concat([iv, c.getAuthTag(), data]).toString('base64');
}

function decrypt(b64) {
  const buf = Buffer.from(b64, 'base64');
  const d = crypto.createDecipheriv('aes-256-gcm', encKey, buf.subarray(0, 12));
  d.setAuthTag(buf.subarray(12, 28));
  return JSON.parse(Buffer.concat([d.update(buf.subarray(28)), d.final()]).toString('utf8'), BufferJSON.reviver);
}

const file = (n) => path.join(STATE_DIR, n);
const timers = {};
const pendingSaves = {}; // name ⇒ get (لم يُكتب بعد)

function writeNow(name, get) {
  try {
    const v = get();
    if (v == null) {
      fs.rmSync(file(name), { force: true });
    } else {
      fs.writeFileSync(`${file(name)}.tmp`, encrypt(v));
      fs.renameSync(`${file(name)}.tmp`, file(name));
    }
  } catch (e) {
    console.error(`تعذّر حفظ ${name}:`, e.message);
  }
}

const pendingUrgent = {}; // العجلة تبقى حتى يُكتب الملف (حفظ عادي لاحق لا يلغيها)
const urgencyRank = (u) => (u === true ? 2 : u === 'soon' ? 1 : 0);
function saveLater(name, get, ms = 400, urgent = false) {
  clearTimeout(timers[name]);
  pendingSaves[name] = get;
  if (urgencyRank(urgent) > urgencyRank(pendingUrgent[name])) pendingUrgent[name] = urgent;
  timers[name] = setTimeout(() => {
    const u = pendingUrgent[name];
    delete pendingSaves[name];
    delete pendingUrgent[name];
    writeNow(name, get);
    remoteMark(u);
  }, ms);
}

/** يكتب كل ما ينتظر الحفظ الآن (قبل الرفع أو الإغلاق). */
function flushSaves() {
  for (const [name, get] of Object.entries(pendingSaves)) {
    clearTimeout(timers[name]);
    delete pendingSaves[name];
    writeNow(name, get);
  }
}

// ─────────────────────────── الحفظ البعيد (استضافة بلا قرص دائم) ───────────────────────────
const REPO_RE = /^[\w.-]+\/[\w.-]+$/;
const GH_TOKEN = (process.env.GH_TOKEN || '').trim();
const STATE_REPO = (process.env.STATE_REPO || '').trim(); // owner/name — مستودع GitHub خاص
// كل حساب في فرع خاص من مستودع الحالة (البوابة تعطي كل حساب فرعه)؛ الحساب الرئيسي main كما كان
const STATE_BRANCH = (process.env.STATE_BRANCH || 'main').replace(/[^\w.-]/g, '') || 'main';
const HF_STATE = STATE_BRANCH === 'main' ? 'state.json' : `state-${STATE_BRANCH}.json`;
const GH = (process.env.GH_API || 'https://api.github.com').replace(/\/+$/, '');
const HF_TOKEN = (process.env.HF_TOKEN || '').trim();
const STORE_REPO = (process.env.STORE_REPO || '').trim(); // user/name — مستودع بيانات Hugging Face
const HUB = (process.env.HF_ENDPOINT || 'https://huggingface.co').replace(/\/+$/, '');
const STORE_KIND = GH_TOKEN && REPO_RE.test(STATE_REPO) ? 'github' : HF_TOKEN && REPO_RE.test(STORE_REPO) ? 'hf' : null;
const REMOTE = !!STORE_KIND;
const ghHeaders = () => ({
  authorization: `Bearer ${GH_TOKEN}`,
  accept: 'application/vnd.github+json',
  'x-github-api-version': '2022-11-28',
  'user-agent': 'alnaser-owner-chat',
});

/** GitHub: قراءة state.json الخام. null = لا يوجد. */
async function ghRead() {
  const r = await fetch(`${GH}/repos/${STATE_REPO}/contents/state.json?ref=${STATE_BRANCH}`, {
    headers: { ...ghHeaders(), accept: 'application/vnd.github.raw' },
    signal: AbortSignal.timeout(30000),
  });
  if (r.status === 404) return null;
  if (!r.ok) throw new Error(`GitHub ${r.status}`);
  return r.text();
}

async function ghCall(method, p, body) {
  const r = await fetch(`${GH}/repos/${STATE_REPO}${p}`, {
    method,
    headers: { ...ghHeaders(), 'content-type': 'application/json' },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(60000),
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`GitHub ${r.status} ${j.message || ''}`.trim());
  return j;
}

/** GitHub: يكتب state.json في التزام بلا أب ويحرّك main إليه (السجل لا يكبر). */
async function ghWrite(text) {
  const blob = await ghCall('POST', '/git/blobs', { content: Buffer.from(text).toString('base64'), encoding: 'base64' });
  const tree = await ghCall('POST', '/git/trees', { tree: [{ path: 'state.json', mode: '100644', type: 'blob', sha: blob.sha }] });
  const commit = await ghCall('POST', '/git/commits', { message: 'state', tree: tree.sha, parents: [] });
  try {
    await ghCall('PATCH', `/git/refs/heads/${STATE_BRANCH}`, { sha: commit.sha, force: true });
  } catch (e) {
    if (!/ 404| 422/.test(e.message)) throw e;
    await ghCall('POST', '/git/refs', { ref: `refs/heads/${STATE_BRANCH}`, sha: commit.sha });
  }
}
const STATE_FILES = ['session.enc', 'queue.enc', 'names.enc', 'push.enc', 'vapid.enc', 'media.enc'];
const REMOTE_EVERY = 10 * 60000;
// أقصر مهلة لحفظ «قريب» (مفاتيح التشفير). كل حفظ = 4 عمليات إنشاء على GitHub، وحده نحو 500 في الساعة
// للحساب كله؛ البوابة ترفعها حسب عدد الحسابات كي لا يتجاوز مجموعها الحد.
const REMOTE_SOON_MS = Math.max(30000, Number(process.env.REMOTE_SOON_MS) || 60000);
let remoteBackoff = 0; // عند حظر GitHub المؤقت: 15 ← 30 ← 60 دقيقة، ويُصفَّر بعد أول نجاح
let remoteHoldUntil = 0; // لا رفع قبل هذا الموعد (الحفظ على القرص مستمر)
const isRateLimited = (msg) => /secondary rate limit|rate limit exceeded|GitHub 429/i.test(msg);
let remoteDirty = false;
let remoteBusy = false;
let remoteLast = 0;
let remoteT = null;
let remoteDue = 0; // موعد الرفع المجدول (لا يؤجَّل موعد أقرب)
let remoteSquashAt = 0;
const remote = { ok: null, at: 0, error: null };

async function remoteRestore() {
  if (!REMOTE) return;
  if (STATE_FILES.some((n) => fs.existsSync(file(n)))) return; // القرص باقٍ
  try {
    let text = null;
    if (STORE_KIND === 'github') {
      text = await ghRead();
    } else {
      const r = await fetch(`${HUB}/datasets/${STORE_REPO}/resolve/main/${HF_STATE}`, {
        headers: { authorization: `Bearer ${HF_TOKEN}` },
        signal: AbortSignal.timeout(30000),
      });
      if (r.ok) text = await r.text();
      else if (r.status !== 404) throw new Error(`HTTP ${r.status}`);
    }
    if (!text) return console.log('لا حالة محفوظة بعد (أول تشغيل)');
    const j = JSON.parse(text);
    let n = 0;
    for (const [name, content] of Object.entries(j.files || {})) {
      if (STATE_FILES.includes(name) && typeof content === 'string') {
        fs.writeFileSync(file(name), content);
        n++;
      }
    }
    remote.ok = true;
    remote.at = Number(j.at || 0);
    console.log(`استُعيدت الحالة من المستودع الخاص (${n} ملفات، محفوظة ${new Date(remote.at).toISOString()})`);
  } catch (e) {
    remote.ok = false;
    remote.error = String(e.message || e);
    console.error('تعذّرت استعادة الحالة من المستودع:', remote.error);
  }
}

function remoteMark(urgent) {
  if (!REMOTE) return;
  remoteDirty = true;
  const now = Date.now();
  // true: خلال 3 ثوانٍ (ربط، فك ربط) · 'soon': خلال دقيقة (مفاتيح التشفير تتغير مع كل رسالة؛
  // نسخة قديمة منها بعد إعادة تشغيل تجعل رسائل واردة لا تُفك) · غير ذلك: كل 10 دقائق
  let due = urgent === true ? now + 3000 : urgent === 'soon' ? Math.max(now + 15000, remoteLast + REMOTE_SOON_MS) : Math.max(now + 15000, remoteLast + REMOTE_EVERY);
  if (remoteHoldUntil > due) due = remoteHoldUntil; // محظور مؤقتاً: أي طلب أثناء الحظر يطيله
  if (remoteT && remoteDue <= due) return; // رفع أقرب مجدول أصلاً
  clearTimeout(remoteT);
  remoteDue = due;
  remoteT = setTimeout(() => {
    remoteT = null;
    remotePush().catch(() => {});
  }, due - now);
}

async function remotePush() {
  if (!REMOTE || !remoteDirty || remoteBusy) return;
  remoteBusy = true;
  remoteDirty = false;
  try {
    flushSaves();
    const files = {};
    for (const n of STATE_FILES) if (fs.existsSync(file(n))) files[n] = fs.readFileSync(file(n), 'utf8');
    let body = JSON.stringify({ v: 1, at: Date.now(), files });
    if (body.length > 7_000_000) {
      delete files['media.enc']; // مراجع الوسائط وحدها قد تكبر؛ الباقي صغير
      body = JSON.stringify({ v: 1, at: Date.now(), files });
    }
    if (STORE_KIND === 'github') {
      await ghWrite(body);
    } else {
      const r = await fetch(`${HUB}/api/datasets/${STORE_REPO}/commit/main`, {
        method: 'POST',
        headers: { authorization: `Bearer ${HF_TOKEN}`, 'content-type': 'application/json' },
        body: JSON.stringify({ summary: 'state', files: [{ path: HF_STATE, content: Buffer.from(body).toString('base64'), encoding: 'base64' }] }),
        signal: AbortSignal.timeout(60000),
      });
      if (!r.ok) throw new Error(`HTTP ${r.status} ${(await r.text()).slice(0, 160)}`);
    }
    remoteLast = Date.now();
    remoteBackoff = 0;
    remoteHoldUntil = 0;
    remote.ok = true;
    remote.at = remoteLast;
    remote.error = null;
    if (STORE_KIND === 'hf' && Date.now() - remoteSquashAt > 24 * 3600000) {
      // سجل المستودع لا يكبر: يُدمج يومياً في التزام واحد
      remoteSquashAt = Date.now();
      fetch(`${HUB}/api/datasets/${STORE_REPO}/super-squash/main`, {
        method: 'POST',
        headers: { authorization: `Bearer ${HF_TOKEN}`, 'content-type': 'application/json' },
        body: JSON.stringify({ message: 'state' }),
      }).catch(() => {});
    }
  } catch (e) {
    remoteDirty = true;
    remote.ok = false;
    remote.error = String(e.message || e);
    const wait = isRateLimited(remote.error) ? (remoteBackoff = Math.min(60, Math.max(15, remoteBackoff / 60000 * 2)) * 60000) : 60000;
    if (wait > 60000) remoteHoldUntil = Date.now() + wait;
    console.error(`تعذّر حفظ الحالة في المستودع (إعادة بعد ${Math.round(wait / 60000)} د):`, remote.error);
    clearTimeout(remoteT);
    remoteDue = Date.now() + wait;
    remoteT = setTimeout(() => {
      remoteT = null;
      remotePush().catch(() => {});
    }, wait);
  } finally {
    remoteBusy = false;
  }
}

await remoteRestore();
function load(name, fallback) {
  try {
    if (fs.existsSync(file(name))) return decrypt(fs.readFileSync(file(name), 'utf8'));
  } catch (e) {
    console.error(`تعذّر قراءة ${name} (مفتاح مختلف؟):`, e.message);
  }
  return fallback;
}

// ─────────────────────────── الحالة ───────────────────────────
let store = null; // جلسة واتساب { creds, keys }
let rev = 0;
let sock = null;
let connected = false;
let qrSvg = null;
let lastError = null;
let reconnectTimer = null;
let replacedCount = 0;
let closing = false; // إغلاق منظّم جارٍ (SIGTERM)
const REPLACED = DisconnectReason.connectionReplaced ?? 440;

const q = load('queue.enc', { seq: 0, items: [] }); // طابور ما لم يستلمه الآيفون
const media = load('media.enc', {}); // id ⇒ { m: WAMessage, at }
const names = load('names.enc', {}); // jid ⇒ name
let subs = load('push.enc', []); // اشتراكات الإشعارات
const vapid = load('vapid.enc', null) || webpush.generateVAPIDKeys();
saveLater('vapid.enc', () => vapid, 10, true); // يجب أن يبقى ثابتاً وإلا تتوقف الإشعارات
// موضوع توقيع الإشعارات: آبل ترفض (403 BadJwtToken) عنواناً غير حقيقي مثل mailto:…@….local.
// نوقّع برابط الخادم العام نفسه — يُعرف من VAPID_SUBJECT/PUBLIC_URL، أو من أول طلب يصل عبر الاستضافة.
let publicOrigin = '';
function vapidSubject() {
  const s = process.env.VAPID_SUBJECT || process.env.PUBLIC_URL || process.env.RENDER_EXTERNAL_URL || (process.env.SPACE_HOST ? `https://${process.env.SPACE_HOST}` : '') || publicOrigin;
  return s ? s.replace(/\/+$/, '') : 'https://github.com/WhiskeySockets/Baileys';
}
function learnOrigin(req) {
  if (publicOrigin) return;
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '').split(',')[0].trim();
  if (!host || /^(localhost|127\.|\[::1\]|0\.0\.0\.0|10\.|192\.168\.)/.test(host) || !host.includes('.')) return;
  publicOrigin = `https://${host}`;
  console.log(`عنوان الخادم العام: ${publicOrigin} (موقّع الإشعارات)`);
}

const linked = () => !!store?.creds?.me;
const myJid = () => (store?.creds?.me?.id ? jidNormalizedUser(store.creds.me.id) : null);
const myNumber = () => (myJid() || '').split('@')[0] || null;

function sessionChanged(urgent = false) {
  rev++;
  saveLater('session.enc', () => (store ? { rev, store } : null), 300, urgent || 'soon');
  revBroadcastLater();
}

let revTimer = null;
function revBroadcastLater() {
  clearTimeout(revTimer);
  revTimer = setTimeout(() => broadcast({ t: 'rev', rev }), 5000);
}

function authState() {
  return {
    creds: store.creds,
    keys: {
      get: async (type, ids) => {
        const bucket = store.keys[type] || {};
        const out = {};
        for (const id of ids) {
          let v = bucket[id];
          if (type === 'app-state-sync-key' && v) v = proto.Message.AppStateSyncKeyData.fromObject(v);
          out[id] = v;
        }
        return out;
      },
      set: async (data) => {
        for (const type in data) {
          store.keys[type] = store.keys[type] || {};
          for (const id in data[type]) {
            const v = data[type][id];
            if (v) store.keys[type][id] = v;
            else delete store.keys[type][id];
          }
        }
        sessionChanged();
      },
    },
  };
}

// ─────────────────────────── العملاء (الآيفون) ───────────────────────────
const clients = new Set(); // { ws, visible }

function send(ws, obj) {
  if (ws.readyState === 1) ws.send(JSON.stringify(obj));
}
function broadcast(obj) {
  for (const c of clients) send(c.ws, obj);
}
// «يشاهد الآن» = أرسل الآيفون نبضة رؤية خلال 35 ثانية. اتصال عالق بعد إغلاق التطبيق
// لا يمنع الإشعار (الآيفون ينبض كل 15 ثانية ما دامت الشاشة ظاهرة).
// «مفتوح» فقط ما دامت النبضة تصل (كل 8 ثوانٍ): الآيفون يجمّد التطبيق فور الخروج فتنقطع، فيُرسل الإشعار
const isLive = (c) => c.visible && Date.now() - c.visAt < 20000;
const anyVisible = () => [...clients].some(isLive);
// هل هذا الجهاز يعرض هذه المحادثة الآن على شاشته؟ (كواتساب: لا إشعار عن محادثة أمامك، وما سواها يصلك)
const viewingOn = (dev, chat) => !!dev && [...clients].some((c) => c.dev === dev && isLive(c) && c.watch === chat);

// ── «متصل / آخر ظهور / يكتب…» ──
// واتساب لا يرسل حالة الآخرين لمن يظهر «غير متصل». فنظهر متصلين فقط ما دام التطبيق مفتوحاً على
// الشاشة (كواتساب ويب)، ونعود «غير متصل» فور إغلاقه — وإلا توقفت إشعارات الهاتف نفسه.
const presence = new Map(); // jid ⇒ { state, lastSeen, at, who }
let meAvailable = null;
function syncMyPresence() {
  const want = anyVisible();
  if (!sock || !connected || want === meAvailable) return;
  meAvailable = want;
  sock.sendPresenceUpdate(want ? 'available' : 'unavailable').catch(() => {});
  if (want) for (const c of clients) if (c.watch) watchPresence(c.watch);
}
setInterval(syncMyPresence, 10000).unref();
const watched = new Map(); // jid ⇒ وقت آخر اشتراك
function watchPresence(jid) {
  if (!jid || !sock || !connected || jid.endsWith('@g.us')) return;
  if (Date.now() - (watched.get(jid) || 0) < 50000) return;
  watched.set(jid, Date.now());
  sock.presenceSubscribe(jid).catch(() => {});
}
function presenceOut(jid) {
  const p = presence.get(jid);
  return { t: 'presence', jid, state: p?.state || null, lastSeen: p?.lastSeen || null, who: p?.who || null };
}

/** حدث يُحفظ في الطابور حتى يؤكد الآيفون استلامه. */
// رقم التسلسل لا يرجع للخلف أبداً، حتى بعد إعادة تشغيل الخادم من نسخة محفوظة أقدم:
// كان يبدأ من رقم صغير بعد كل نشر، فيظن الآيفون أن الرسائل الجديدة «مستلمة سابقاً» ويتجاهلها
// (يصل الإشعار ولا تظهر الرسالة). الآن يتبع الساعة: أكبر دائماً من كل ما سبق.
function enqueue(ev) {
  q.seq = Math.max(q.seq + 1, Date.now());
  const item = { ...ev, seq: q.seq };
  q.items.push(item);
  if (q.items.length > QUEUE_MAX) q.items.splice(0, q.items.length - QUEUE_MAX);
  // الرسائل تُحفظ على GitHub خلال دقيقة (لا عشر دقائق): إعادة تشغيل لا تُضيع ما وصل
  saveLater('queue.enc', () => q, 400, ev.t === 'msg' ? 'soon' : false);
  broadcast(item);
}

// «مقروء» مشتركة: ما يُقرأ على جهاز (أو على الهاتف نفسه) يُقرأ على كل أجهزة الحساب.
// تُجمع خلال 400ms في حدث واحد لكل محادثة: { t:'read', chat, ids, upTo?, all? }
const readBuf = new Map();
let readTimer = null;
function sharedRead(chat, ids = [], { upTo = 0, all = false } = {}) {
  if (!chat) return;
  const b = readBuf.get(chat) || { ids: new Set(), upTo: 0, all: false };
  for (const id of ids) if (id) b.ids.add(String(id));
  if (Number(upTo) > b.upTo) b.upTo = Number(upTo);
  if (all) b.all = true;
  readBuf.set(chat, b);
  readTimer ||= setTimeout(() => {
    readTimer = null;
    const list = [...readBuf];
    readBuf.clear();
    for (const [jid, x] of list) {
      const ev = { t: 'read', chat: jid, ids: [...x.ids].slice(-300) };
      if (x.upTo) ev.upTo = x.upTo;
      if (x.all) ev.all = true;
      enqueue(ev);
    }
  }, 400);
}

// تشخيص يظهر في سجل الاستضافة: هل تصل الرسائل؟ هل تُفك؟
const pushStats = { sent: 0, failed: 0, lastError: null, lastAt: 0 };
const diag = { wa: null, lib: null, incoming: 0, history: 0, shown: 0, undecryptable: 0, lastIn: 0, lastUndecryptable: 0, logged: '', ptt: null, events: 0 };
try {
  diag.lib = JSON.parse(fs.readFileSync(path.join(HERE, 'node_modules', 'baileys', 'package.json'), 'utf8')).version;
} catch {
  diag.lib = '?';
}
setInterval(() => {
  const line = `وارد ${diag.incoming} · معروض ${diag.shown} · سجل ${diag.history} · لم يُفك ${diag.undecryptable} · ذاكرة ${Math.round(process.memoryUsage().rss / 1048576)}MB`;
  if (line !== diag.logged) {
    diag.logged = line;
    console.log(`تشخيص: ${line}`);
  }
}, 5 * 60000).unref();

function status() {
  return {
    t: 'status',
    v: VERSION,
    linked: linked(),
    connected,
    me: myNumber(),
    name: store?.creds?.me?.name || null,
    qr: linked() ? null : qrSvg,
    error: lastError,
    replaced: replacedCount, // 1–2: تحديث للخادم يمر · 3+: نسختان تعملان معاً فعلاً
    rev,
    store: REMOTE ? { ok: remote.ok, at: remote.at, error: remote.error } : null,
    diag: { wa: diag.wa, lib: diag.lib, incoming: diag.incoming, shown: diag.shown, undecryptable: diag.undecryptable, history: diag.history, subs: subs.length, push: pushStats, ptt: diag.ptt },
  };
}
const pushStatus = () => broadcast(status());

// ─────────────────────────── الهوية: رقم الهاتف ⇄ LID ───────────────────────────
// واتساب يعنون كثيراً من المحادثات الآن بمعرّف ‎…@lid بدل الرقم. نعرض المحادثة دائماً برقمها
// (‎…@s.whatsapp.net) متى عُرف، حتى لا تنقسم محادثة واحدة إلى اثنتين ويبقى الاسم والإشعار صحيحين.
const isLid = (j) => typeof j === 'string' && j.endsWith('@lid');
const isPn = (j) => typeof j === 'string' && j.endsWith('@s.whatsapp.net');
const norm = (j) => (j ? jidNormalizedUser(j) : j);
function lidMap() {
  if (!store) return {};
  store.lidPn = store.lidPn || {};
  return store.lidPn;
}
function learnLid(lid, pn) {
  lid = norm(lid);
  pn = norm(pn);
  if (!isLid(lid) || !isPn(pn)) return;
  const map = lidMap();
  if (map[lid] === pn) return;
  map[lid] = pn;
  sessionChanged();
  if (names[lid] && !names[pn]) setName(pn, names[lid]);
  // ما وصل سابقاً بمعرّف LID (قبل معرفة رقمه) يُدمج في محادثة الرقم على كل الأجهزة
  enqueue({ t: 'alias', from: lid, to: pn });
}
/** المعرّف المعروض للمحادثة/المرسل: الرقم إن عُرف، وإلا كما هو. */
function canon(j, alt) {
  const n = norm(j);
  if (!isLid(n)) return n;
  if (isPn(norm(alt))) {
    learnLid(n, alt);
    return norm(alt);
  }
  return lidMap()[n] || n;
}
/** يحاول معرفة رقم LID مجهول من خريطة Baileys نفسها (بلا انتظار طويل). */
async function resolveLid(lid) {
  const n = norm(lid);
  if (!isLid(n) || lidMap()[n]) return;
  try {
    const pn = await Promise.race([sock?.signalRepository?.lidMapping?.getPNForLID?.(n), new Promise((r) => setTimeout(r, 1500))]);
    if (pn) learnLid(n, pn);
  } catch {
    // يبقى بمعرّف LID حتى يُعرف
  }
}
function learnPairs(list) {
  for (const x of Array.isArray(list) ? list : list ? [list] : []) {
    if (!x) continue;
    learnLid(x.lid || x.lidJid, x.pn || x.pnJid || x.phoneNumber || x.jid);
    if (isLid(x.id)) learnLid(x.id, x.phoneNumber || x.pn || x.jid);
    if (isPn(x.id) && x.lid) learnLid(x.lid, x.id);
  }
}

// المفتاح الأصلي لكل رسالة واردة (بمعرّف LID أو الرقم كما جاء): إشعار القراءة والرد يحتاجانه
const origKeys = new Map();
function keepKey(m) {
  if (!m?.key?.id || m.key.fromMe) return;
  origKeys.set(m.key.id, m.key);
  if (origKeys.size > 6000) origKeys.delete(origKeys.keys().next().value);
}

// ما أرسلناه حديثاً: واتساب يطلبه ثانيةً إن لم يستطع جهاز المستلم فكّه (getMessage)
const sentMsgs = new Map();
function keepSent(m) {
  if (!m?.key?.id || !m.message) return;
  sentMsgs.set(m.key.id, m.message);
  if (sentMsgs.size > 500) sentMsgs.delete(sentMsgs.keys().next().value);
}

// ─────────────────────────── تحويل الرسائل ───────────────────────────
function chatOf(m) {
  const j = m?.key?.remoteJid;
  if (!j || j === 'status@broadcast' || j.endsWith('@broadcast') || j.endsWith('@newsletter')) return null;
  return canon(j, m.key.remoteJidAlt);
}

function setName(jid, name) {
  if (!jid || !name || names[jid] === name) return;
  names[jid] = String(name).slice(0, 80);
  saveLater('names.enc', () => names, 2000);
  enqueue({ t: 'name', jid, name: names[jid] });
}

/** رسالة واتساب ⇒ شكل مختصر للآيفون. null ⇒ لا تُعرض. */
function toLite(m) {
  const chat = chatOf(m);
  if (!chat) return null;
  const c = normalizeMessageContent(m.message);
  if (!c) return null;
  const type = getContentType(c);
  const body = c[type] || {};
  const base = {
    id: m.key.id,
    chat,
    fromMe: !!m.key.fromMe,
    ts: Number(m.messageTimestamp || 0) * 1000 || Date.now(),
    author: chat.endsWith('@g.us') ? canon(m.key.participant || '', m.key.participantAlt) : null,
    authorName: m.pushName || null,
    quoted: body?.contextInfo?.stanzaId || null,
  };
  // «مُعاد توجيهها» كما في واتساب: 1 = مرة، 2 = كثيراً (5 مرات فأكثر)
  if (body?.contextInfo?.isForwarded) base.fwd = Number(body.contextInfo.forwardingScore || 0) >= 5 ? 2 : 1;
  switch (type) {
    case 'conversation':
      return { ...base, type: 'text', text: c.conversation };
    case 'extendedTextMessage':
      return { ...base, type: 'text', text: body.text || '' };
    case 'imageMessage':
      return { ...base, type: 'image', caption: body.caption || '', mime: body.mimetype, media: true, w: body.width, h: body.height };
    case 'videoMessage':
      return { ...base, type: 'video', caption: body.caption || '', mime: body.mimetype, media: true, seconds: body.seconds };
    case 'audioMessage':
      return { ...base, type: body.ptt ? 'ptt' : 'audio', mime: 'audio/mp4', media: true, seconds: body.seconds };
    case 'stickerMessage':
      return { ...base, type: 'sticker', mime: body.mimetype || 'image/webp', media: true };
    case 'documentMessage':
    case 'documentWithCaptionMessage': {
      const d = type === 'documentMessage' ? body : body?.message?.documentMessage || {};
      return { ...base, type: 'document', fileName: d.fileName || 'ملف', mime: d.mimetype, caption: d.caption || '', media: true, size: Number(d.fileLength || 0) };
    }
    case 'reactionMessage':
      return { ...base, type: 'reaction', target: body.key?.id, emoji: body.text || '' };
    case 'protocolMessage':
      if (body.type === 0 && body.key?.id) return { ...base, type: 'revoke', target: body.key.id }; // REVOKE
      return null;
    case 'locationMessage':
      return { ...base, type: 'text', text: `📍 موقع: https://maps.google.com/?q=${body.degreesLatitude},${body.degreesLongitude}` };
    case 'contactMessage':
      return { ...base, type: 'text', text: `👤 ${body.displayName || 'جهة اتصال'}` };
    case 'senderKeyDistributionMessage':
    case 'messageContextInfo':
      return null;
    default:
      return { ...base, type: 'text', text: '⚠️ نوع رسالة لا يُعرض هنا — افتحها من الهاتف' };
  }
}

// مرجع تنزيل مختصر: المفتاح وحقول الوسائط فقط (بلا الصورة المصغّرة jpegThumbnail التي تكبر
// الملف المحفوظ أضعافاً). يكفي للتنزيل ولإعادة الرفع حين تنتهي صلاحية الرابط عند واتساب.
const MEDIA_FIELDS = ['url', 'directPath', 'mediaKey', 'mediaKeyTimestamp', 'mimetype', 'fileEncSha256', 'fileSha256', 'fileLength', 'fileName', 'caption', 'seconds', 'ptt', 'width', 'height', 'pageCount', 'title'];
const MEDIA_MAX = 3000;
function slimMedia(m) {
  const c = normalizeMessageContent(m.message);
  const type = c && getContentType(c);
  const body = c?.[type];
  if (!body) return m;
  const slim = {};
  for (const f of MEDIA_FIELDS) if (body[f] != null) slim[f] = body[f];
  return { key: m.key, messageTimestamp: m.messageTimestamp, message: { [type]: slim } };
}
function rememberMedia(m, lite) {
  if (!lite?.media) return;
  const slim = slimMedia(m);
  // نسخة المرجع تسافر مع الرسالة إلى الجهاز: يعيد التنزيل بها بعد سنة، حتى لو نسيها الخادم
  try {
    lite.ref = JSON.stringify(slim, BufferJSON.replacer);
  } catch {
    // بلا مرجع
  }
  media[lite.id] = { m: slim, at: Date.now() };
  const cut = Date.now() - MEDIA_DAYS * 86400000;
  const ids = Object.keys(media);
  for (const k of ids) if (media[k].at < cut) delete media[k];
  const left = Object.keys(media);
  if (left.length > MEDIA_MAX) for (const k of left.sort((a, b) => media[a].at - media[b].at).slice(0, left.length - MEDIA_MAX)) delete media[k];
  saveLater('media.enc', () => media, 1500);
}

const recentlySent = new Map(); // id ⇒ وقت (لا يتكرر صدى ما أرسله الآيفون)
const byTemp = new Map(); // temp ⇒ { at, p } — إعادة الإرسال بعد انقطاع لا تكرر الرسالة

/** ينفّذ الإرسال مرة واحدة لكل temp: إن أعاد الآيفون الطلب بعد انقطاع يأخذ النتيجة نفسها. */
function once(temp, fn) {
  if (!temp) return fn();
  const hit = byTemp.get(temp);
  if (hit) return hit.p;
  const p = fn();
  byTemp.set(temp, { at: Date.now(), p });
  p.catch(() => byTemp.delete(temp));
  return p;
}


/** يرسل إشعاراً لكل الأجهزة المشتركة؛ المنتهي يُحذف. يعيد عدد ما وصل. */
// توقيع VAPID يُعاد استعماله ساعة لكل خدمة إشعارات (آبل: لا تجدّد التوقيع أكثر من مرة في الساعة)،
// وصلاحيته 12 ساعة (آبل ترفض ما يتجاوز يوماً).
const vapidCache = new Map(); // audience ⇒ { headers, at, subject }
function vapidOptions(endpoint) {
  const subject = vapidSubject();
  if (typeof webpush.getVapidHeaders !== 'function') return { vapidDetails: { subject, publicKey: vapid.publicKey, privateKey: vapid.privateKey } };
  const aud = new URL(endpoint).origin;
  let c = vapidCache.get(aud);
  if (!c || c.subject !== subject || Date.now() - c.at > 55 * 60000) {
    const exp = Math.floor(Date.now() / 1000) + 12 * 3600;
    c = { headers: webpush.getVapidHeaders(aud, subject, vapid.publicKey, vapid.privateKey, 'aes128gcm', exp), at: Date.now(), subject };
    vapidCache.set(aud, c);
  }
  return { headers: c.headers };
}

/** يرسل إشعاراً لكل الأجهزة المشتركة. payload: نص جاهز، أو دالة (اشتراك ⇒ نص) لرابط خاص بكل جهاز.
 *  المنتهي (404/410) يُحذف. يعيد عدد ما وصل. */
async function pushAll(payload, only = null) {
  const dead = new Set();
  let ok = 0;
  for (const s of only || subs) {
    try {
      const body = typeof payload === 'function' ? payload(s) : payload;
      const { dev, at, origin, ...sub } = s; // حقولنا ليست من الاشتراك
      const r = await webpush.sendNotification(sub, body, { TTL: 86400, urgency: 'high', contentEncoding: 'aes128gcm', ...vapidOptions(s.endpoint) });
      console.log(`إشعار أُرسل ← ${new URL(s.endpoint).host} (${r?.statusCode || 'ok'})`);
      ok++;
      pushStats.sent++;
      pushStats.lastAt = Date.now();
    } catch (e) {
      pushStats.failed++;
      pushStats.lastError = `${e.statusCode || ''} ${String(e.body || e.message || e).slice(0, 160)}`.trim() + (s.endpoint ? ` ← ${new URL(s.endpoint).host}` : '');
      console.error('تعذّر إرسال إشعار:', pushStats.lastError);
      if (e.statusCode === 404 || e.statusCode === 410) dead.add(s.endpoint); // منتهٍ ⇒ يُحذف
    }
  }
  if (dead.size) {
    subs = subs.filter((s) => !dead.has(s.endpoint));
    saveLater('push.enc', () => subs, 400, true);
  }
  return ok;
}

/** إشعار بالصيغة التصريحية (Declarative Web Push، ‏iOS 18.4+): يعرضه النظام نفسه دون انتظار
 *  عامل الخدمة، ولا تُلغى بسببه الاشتراكات. الأقدم يمرّ على عامل الخدمة الذي يقرأ الصيغة نفسها. */
function pushPayload(sub, { title, body, chat, tag }) {
  const base = (sub.origin || publicOrigin || vapidSubject()).replace(/\/+$/, '');
  const navigate = /^https:\/\//.test(base) ? `${base}/${chat ? `?chat=${encodeURIComponent(chat)}` : ''}` : undefined;
  return JSON.stringify({
    web_push: 8030,
    notification: { title: String(title || 'رسائل المالك').slice(0, 120), body: String(body || '').slice(0, 180), navigate, tag: tag || chat || 'owner-chat', lang: 'ar', dir: 'rtl', silent: false },
    chat: chat || null,
  });
}

async function notify(lite) {
  if (lite.fromMe || !subs.length) return;
  // كل جهاز وحده: يُستثنى فقط الجهاز الظاهر على المحادثة نفسها. المغلق، والمفتوح على محادثة أخرى، يصلهما
  const targets = subs.filter((s) => !viewingOn(s.dev, lite.chat));
  if (!targets.length) return;
  const num = lite.chat.split('@')[0];
  const who = names[lite.chat] || (lite.chat.endsWith('@g.us') ? 'مجموعة' : lite.chat.endsWith('@lid') ? 'جهة اتصال' : `+${num}`);
  const preview =
    lite.type === 'text'
      ? lite.text
      : { image: '📷 صورة', video: '🎥 فيديو', ptt: '🎤 بصمة صوتية', audio: '🎵 صوت', sticker: 'ملصق', document: `📄 ${lite.fileName}` }[lite.type] || 'رسالة';
  const title = lite.author && lite.authorName ? `${who} — ${lite.authorName}` : who;
  // وسم مختلف لكل رسالة: الآيفون لا يدعم renotify، فالإشعار الثاني بنفس الوسم يستبدل الأول بصمت
  // (بلا صوت ولا شريط) — كان يبدو «وصل أول إشعار ثم توقفت».
  await pushAll((s) => pushPayload(s, { title: title || 'رسالة جديدة', body: preview || 'رسالة', chat: lite.chat, tag: `${lite.chat}:${lite.id}` }), targets);
}

function handleMessage(m, { history = false } = {}) {
  if (!history && !m?.key?.fromMe) {
    diag.incoming++;
    diag.lastIn = Date.now();
  }
  if (m?.messageStubType === 2 && !m.message) {
    // CIPHERTEXT: وصلت ولم تُفك (واتساب يطلب إعادة إرسالها تلقائياً وتصل بعدها)
    diag.undecryptable++;
    if (Date.now() - diag.lastUndecryptable > 60000) console.error(`رسالة لم تُفك بعد (${m.messageStubParameters?.[0] || 'سبب غير معروف'}) — تنتظر إعادة الإرسال`);
    diag.lastUndecryptable = Date.now();
    return null;
  }
  keepKey(m);
  const lite = toLite(m);
  if (!lite) return null;
  diag.shown++;
  if (!history && lite.fromMe && recentlySent.has(lite.id)) return null; // أرسله الآيفون نفسه
  if (!lite.fromMe && lite.authorName && !lite.author) setName(lite.chat, lite.authorName);
  rememberMedia(m, lite);
  enqueue({ t: 'msg', m: lite, history });
  if (!history && !lite.fromMe && lite.type !== 'reaction' && lite.type !== 'revoke') notify(lite).catch(() => {});
  return lite;
}

// ─────────────────────────── الاتصال بواتساب ───────────────────────────
async function connect() {
  if (!store || sock) return;
  qrSvg = null;
  // إصدار واتساب ويب الحالي من واتساب نفسه: الإصدار القديم يرفضه واتساب (405) فتتوقف الرسائل الواردة
  let version;
  for (const f of [BaileysNS.fetchLatestWaWebVersion, fetchLatestBaileysVersion]) {
    if (typeof f !== 'function') continue;
    try {
      const r = await Promise.race([f({}), new Promise((_, rej) => setTimeout(() => rej(new Error('timeout')), 10000))]);
      if (r?.version?.length) {
        version = r.version;
        break;
      }
    } catch {
      // التالي
    }
  }
  diag.wa = version ? version.join('.') : 'المضمّن';
  // تحذيرات وأخطاء المكتبة (فك التشفير، الجلسات، الرفع) إلى سجل الاستضافة وسجل التطبيق معاً
  const waLog = pino(
    { level: process.env.WA_LOG || 'warn', base: undefined, timestamp: false },
    { write: (str) => { try { const o = JSON.parse(str); const lvl = o.level >= 50 ? 'error' : 'warn'; const msg = `واتساب: ${o.msg || ''} ${o.err?.message || o.error?.message || ''}`.trim(); (lvl === 'error' ? console.error : console.warn)(msg); } catch { console.warn(String(str).slice(0, 300)); } } },
  );
  const s = makeWASocket({
    auth: authState(),
    version,
    logger: waLog,
    printQRInTerminal: false,
    // جهاز «Chrome» عادي كواتساب ويب (كخادم رسائل الزبائن): واتساب للأعمال يسأل عندها عن اسم
    // الموظف عند الربط، ويُعامل الجهاز كجهاز ويب كامل. (الاسم المخصص كان يُسقط هذا السؤال.)
    browser: BaileysNS.Browsers?.ubuntu?.('Chrome') || ['Ubuntu', 'Chrome', '22.04.4'],
    markOnlineOnConnect: false,
    emitOwnEvents: false, // ما يُرسل من هنا يصل الآيفون بردّ مباشر، لا كحدث مكرر
    syncFullHistory: false,
    generateHighQualityLinkPreview: false,
    getMessage: async (key) => sentMsgs.get(key?.id),
  });
  sock = s;
  s.ev.on('creds.update', () => sessionChanged(!s.__meSaved && !!store?.creds?.me && (s.__meSaved = true)));
  s.ev.on('connection.update', async (u) => {
    if (sock !== s) return;
    if (u.qr) {
      try {
        qrSvg = await QRCode.toString(u.qr, { type: 'svg', margin: 1, errorCorrectionLevel: 'M' });
      } catch {
        qrSvg = null;
      }
      pushStatus();
    }
    if (u.connection === 'open') {
      connected = true;
      meAvailable = null; // نعيد إعلان حالتنا بعد كل اتصال
      watched.clear();
      setTimeout(syncMyPresence, 1500);
      lastError = null;
      replacedCount = 0;
      qrSvg = null;
      if (store?.creds?.me?.name && myJid()) setName(myJid(), store.creds.me.name);
      console.log(`متصل بواتساب: ${myNumber()} · واتساب ويب ${diag.wa} · baileys ${diag.lib}`);
      pushStatus();
    }
    if (u.connection === 'close') {
      connected = false;
      sock = null;
      const code = u.lastDisconnect?.error?.output?.statusCode;
      console.log(`انقطع الاتصال بواتساب: ${code ?? '?'} ${String(u.lastDisconnect?.error?.message || '').slice(0, 120)}`);
      if (code === DisconnectReason.loggedOut) {
        console.log('فُكّ الربط من الهاتف — الجلسة حُذفت');
        store = null;
        lastError = 'logged_out';
        sessionChanged(true);
      } else if (closing) {
        // إغلاق منظّم: لا إعادة اتصال
      } else if (code === REPLACED) {
        // نسخة أخرى من الخادم متصلة بالرقم نفسه (نشر بلا توقف، Review app، أكثر من نسخة):
        // نتراجع بمهلة متزايدة بدل التصارع — النسخة القديمة تُغلق عادةً خلال دقيقة أو اثنتين.
        replacedCount++;
        lastError = 'replaced';
        // أول مرة: غالباً نشر جديد أخذ مكان هذه النسخة (طبيعي، تُغلق خلال لحظات) ⇒ 30 ثانية فقط
        const wait = replacedCount === 1 ? 30000 : Math.min(8, 2 ** Math.min(replacedCount - 2, 3)) * 60000;
        console.log(`نسخة أخرى من الخادم أخذت الاتصال (${replacedCount}) — محاولة بعد ${Math.round(wait / 1000)} ثانية`);
        clearTimeout(reconnectTimer);
        reconnectTimer = setTimeout(() => connect().catch(() => {}), wait);
      } else if (linked() || code === DisconnectReason.restartRequired) {
        lastError = code === DisconnectReason.restartRequired ? null : `closed_${code ?? 'unknown'}`;
        clearTimeout(reconnectTimer);
        reconnectTimer = setTimeout(() => connect().catch(() => {}), code === DisconnectReason.restartRequired ? 200 : 3000);
      } else {
        lastError = 'qr_timeout';
      }
      pushStatus();
    }
  });

  s.ev.on('messages.upsert', async ({ messages, type }) => {
    diag.events++;
    for (const m of messages) {
      // سطر لكل رسالة واصلة: نوعها ومن أي صنف من المعرّفات — بلا نص ولا رقم كامل
      const kk = m?.key || {};
      const kind = (j) => (!j ? '-' : j.endsWith('@lid') ? 'lid' : j.endsWith('@g.us') ? 'group' : j.endsWith('@s.whatsapp.net') ? 'pn' : j.split('@')[1] || '?');
      const ct = m?.message ? getContentType(normalizeMessageContent(m.message) || {}) || '?' : 'none';
      if (type === 'notify' || type === 'append') console.log(`وصل: ${type} من ${kind(kk.remoteJid)}${kk.remoteJidAlt ? `+${kind(kk.remoteJidAlt)}` : ''} ${kk.fromMe ? 'مني' : 'إلي'} ${ct}${m?.messageStubType ? ` stub=${m.messageStubType}:${m.messageStubParameters?.[0] || ''}` : ''}`);
      const k = m?.key;
      if (k && isLid(k.remoteJid) && !isPn(k.remoteJidAlt)) await resolveLid(k.remoteJid);
      handleMessage(m, { history: type !== 'notify' && type !== 'append' });
    }
  });
  s.ev.on('lid-mapping.update', (x) => learnPairs(x?.mappings || x));
  s.ev.on('presence.update', ({ id, presences }) => {
    const chat = canon(id);
    for (const [who, p] of Object.entries(presences || {})) {
      const isGrp = chat?.endsWith('@g.us');
      const state = p?.lastKnownPresence || null; // available | unavailable | composing | recording | paused
      const prev = presence.get(chat) || {};
      const lastSeen = p?.lastSeen ? Number(p.lastSeen) * 1000 : state === 'unavailable' && prev.state === 'available' ? Date.now() : prev.lastSeen || null;
      presence.set(chat, { state, lastSeen, at: Date.now(), who: isGrp ? canon(who) : null });
      broadcast(presenceOut(chat));
    }
  });

  s.ev.on('messages.update', (updates) => {
    for (const { key, update } of updates) {
      const chat = key?.remoteJid ? canon(key.remoteJid, key.remoteJidAlt) : null;
      if (!chat) continue;
      if (update.status != null) {
        // 2 خادم ✓، 3 وصل ✓✓، 4/5 قُرئ ✓✓ أزرق
        const st = update.status >= 4 ? 3 : update.status === 3 ? 2 : update.status === 2 ? 1 : 0;
        if (st) enqueue({ t: 'ack', id: key.id, chat, s: st });
        // «قُرئ» لرسالة واردة = قرأها صاحب الحساب على الهاتف أو جهاز آخر (read-self)
        if (update.status >= 4 && !sentMsgs.has(key.id) && (origKeys.has(key.id) || !key.fromMe)) sharedRead(chat, [key.id]);
      }
      if (update.message === null || update.messageStubType === 1) enqueue({ t: 'msg', m: { id: `rv_${key.id}`, chat, type: 'revoke', target: key.id, fromMe: !!key.fromMe, ts: Date.now() } });
    }
  });

  s.ev.on('message-receipt.update', (rs) => {
    for (const r of rs) {
      const chat = r.key?.remoteJid ? canon(r.key.remoteJid, r.key.remoteJidAlt) : null;
      if (!chat) continue;
      if (!r.key.fromMe) {
        if (origKeys.has(r.key.id) && (r.receipt?.readTimestamp || r.receipt?.playedTimestamp)) sharedRead(chat, [r.key.id]);
        continue;
      }
      const st = r.receipt?.readTimestamp || r.receipt?.playedTimestamp ? 3 : r.receipt?.receiptTimestamp ? 2 : 0;
      if (st) enqueue({ t: 'ack', id: r.key.id, chat, s: st });
    }
  });

  s.ev.on('contacts.upsert', (cs) => {
    learnPairs(cs);
    for (const c of cs) setName(canon(c.id, c.phoneNumber), c.name || c.notify || c.verifiedName);
  });
  s.ev.on('contacts.update', (cs) => {
    learnPairs(cs);
    for (const c of cs) if (c.id) setName(canon(c.id, c.phoneNumber), c.name || c.notify || c.verifiedName);
  });
  // الهاتف علّم المحادثة مقروءة (فتحها أو «تعليم كمقروءة»)
  s.ev.on('chats.update', (cs) => {
    for (const c of cs || []) if (c?.id && c.unreadCount === 0) sharedRead(canon(c.id, c.pnJid), [], { all: true });
  });
  s.ev.on('chats.upsert', (cs) => {
    for (const c of cs) {
      if (c.pnJid && c.lidJid) learnLid(c.lidJid, c.pnJid);
      if (c.id && c.name) setName(canon(c.id, c.pnJid), c.name);
    }
  });
  s.ev.on('groups.upsert', (gs) => {
    for (const g of gs) setName(g.id, g.subject);
  });
  s.ev.on('groups.update', (gs) => {
    for (const g of gs) if (g.subject) setName(g.id, g.subject);
  });

  // المحادثات الحديثة عند الربط (كما يظهر واتساب ويب): آخر 40 رسالة لكل محادثة
  s.ev.on('messaging-history.set', ({ chats, contacts, messages, lidPnMappings }) => {
    learnPairs(lidPnMappings);
    learnPairs(contacts);
    for (const c of chats || []) if (c.pnJid && c.lidJid) learnLid(c.lidJid, c.pnJid);
    for (const c of contacts || []) setName(canon(c.id, c.phoneNumber), c.name || c.notify || c.verifiedName);
    for (const c of chats || []) if (c.id && c.name) setName(canon(c.id, c.pnJid), c.name);
    diag.history += (messages || []).length;
    console.log(`سجل المحادثات عند الربط: ${(chats || []).length} محادثة، ${(messages || []).length} رسالة`);
    const perChat = {};
    const sorted = [...(messages || [])].sort((a, b) => Number(b.messageTimestamp || 0) - Number(a.messageTimestamp || 0));
    let n = 0;
    for (const m of sorted) {
      const chat = chatOf(m);
      if (!chat) continue;
      perChat[chat] = (perChat[chat] || 0) + 1;
      if (perChat[chat] > HISTORY_PER_CHAT || n >= HISTORY_MAX) continue;
      if (handleMessage(m, { history: true })) n++;
    }
  });
}

async function closeSocket() {
  const s = sock;
  sock = null;
  connected = false;
  clearTimeout(reconnectTimer);
  if (s) {
    try {
      s.end(undefined);
    } catch {
      // مغلق أصلاً
    }
  }
}

async function startLink() {
  await closeSocket();
  store = { creds: initAuthCreds(), keys: {} };
  lastError = null;
  sessionChanged();
  await connect();
}

async function waitFor(check, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (check()) return true;
    await new Promise((r) => setTimeout(r, 250));
  }
  return check();
}

async function pairCode(phone) {
  await startLink();
  await waitFor(() => !!qrSvg, 10000);
  if (!sock) throw new Error(lastError || 'socket_closed');
  return sock.requestPairingCode(phone);
}

async function unlink() {
  const s = sock;
  if (s && linked()) {
    try {
      await s.logout('owner');
    } catch {
      // نحذف محلياً على أي حال
    }
  }
  await closeSocket();
  store = null;
  lastError = null;
  q.items = [];
  for (const k of Object.keys(media)) delete media[k];
  saveLater('queue.enc', () => q);
  saveLater('media.enc', () => media);
  sessionChanged();
  pushStatus();
}

// ─────────────────────────── ffmpeg ───────────────────────────
function ffmpeg(input, args, outExt) {
  return new Promise((resolve, reject) => {
    const bin = ffmpegPath || 'ffmpeg'; // إن فشل تنزيل ffmpeg-static نجرّب ffmpeg النظام
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'oc-'));
    const inp = path.join(dir, 'in');
    const out = path.join(dir, `out.${outExt}`);
    fs.writeFileSync(inp, input);
    const p = spawn(bin, ['-y', '-loglevel', 'error', '-i', inp, ...args, out]);
    let err = '';
    p.stderr.on('data', (d) => (err += d));
    const done = (e) => {
      try {
        if (!e) resolve(fs.readFileSync(out));
        else reject(e);
      } catch (x) {
        reject(x);
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    };
    p.on('error', (e) => done(e.code === 'ENOENT' ? new Error('ffmpeg_missing') : e));
    p.on('close', (code) => done(code === 0 ? null : new Error(`ffmpeg_${code}: ${err.slice(0, 200)}`)));
  });
}

// البصمة بالشكل الذي يشغّله واتساب الآيفون: Opus أحادي 48kHz بإطارات 120ms، بلا أي وسوم
// (وسوم ffmpeg — المشفّر والفصول — تجعل الآيفون يقول «المقطع غير متوفر»)، ثم وسم OpusTags
// كما تكتبه تطبيقات واتساب نفسها: المورّد "WhatsApp" بلا تعليقات.
async function toOpus(buf) {
  const ogg = await ffmpeg(
    buf,
    ['-vn', '-map_metadata', '-1', '-map_chapters', '-1', '-ac', '1', '-ar', '48000', '-c:a', 'libopus', '-b:a', '32k',
      '-application', 'voip', '-frame_duration', '120', '-page_duration', '600000000', '-fflags', '+bitexact', '-flags:a', '+bitexact', '-f', 'ogg'],
    'ogg',
  );
  return whatsappOpusTags(ogg);
}

// ── Ogg: قراءة الصفحات، إعادة كتابة OpusTags، المدة الحقيقية ──
const OGG_CRC = (() => {
  const t = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let r = i << 24;
    for (let j = 0; j < 8; j++) r = r & 0x80000000 ? (r << 1) ^ 0x04c11db7 : r << 1;
    t[i] = r >>> 0;
  }
  return t;
})();
function oggCrc(b) {
  let c = 0;
  for (let i = 0; i < b.length; i++) c = ((c << 8) ^ OGG_CRC[((c >>> 24) ^ b[i]) & 0xff]) >>> 0;
  return c >>> 0;
}
function oggPages(b) {
  const pages = [];
  let o = 0;
  while (o + 27 <= b.length && b.toString('latin1', o, o + 4) === 'OggS') {
    const n = b[o + 26];
    let len = 0;
    for (let i = 0; i < n; i++) len += b[o + 27 + i];
    pages.push({ start: o, hlen: 27 + n, len, flags: b[o + 5] });
    o += 27 + n + len;
  }
  return o === b.length ? pages : null;
}
function whatsappOpusTags(ogg) {
  const pages = oggPages(ogg);
  if (!pages || pages.length < 3) return ogg;
  const p = pages[1];
  const body = ogg.subarray(p.start + p.hlen, p.start + p.hlen + p.len);
  if (body.toString('latin1', 0, 8) !== 'OpusTags' || pages[2].flags & 1) return ogg; // الوسوم تمتد لصفحة ثانية: نتركها
  const vendor = Buffer.from('WhatsApp');
  const nb = Buffer.alloc(8 + 4 + vendor.length + 4);
  nb.write('OpusTags', 0, 'latin1');
  nb.writeUInt32LE(vendor.length, 8);
  vendor.copy(nb, 12);
  nb.writeUInt32LE(0, 12 + vendor.length);
  const hdr = Buffer.from(ogg.subarray(p.start, p.start + 27));
  hdr[26] = 1;
  const page = Buffer.concat([hdr, Buffer.from([nb.length]), nb]);
  page.writeUInt32LE(0, 22);
  page.writeUInt32LE(oggCrc(page), 22);
  return Buffer.concat([ogg.subarray(0, p.start), page, ogg.subarray(p.start + p.hlen + p.len)]);
}
/** مدة Ogg/Opus بالثواني من موضع آخر صفحة ناقص pre-skip (لا تقدير من الحجم). */
function opusSeconds(ogg) {
  const pages = oggPages(ogg);
  if (!pages?.length) return Math.max(1, Math.round((ogg.length * 8) / 32000));
  const head = ogg.subarray(pages[0].start + pages[0].hlen);
  const preSkip = head.toString('latin1', 0, 8) === 'OpusHead' ? head.readUInt16LE(10) : 0;
  const last = pages[pages.length - 1];
  const gran = Number(ogg.readBigUInt64LE(last.start + 6));
  return Math.max(1, Math.round((gran - preSkip) / 48000));
}
const toAac = (buf) => ffmpeg(buf, ['-vn', '-c:a', 'aac', '-b:a', '64k', '-movflags', '+faststart', '-f', 'mp4'], 'm4a');
const toMp4 = (buf) =>
  ffmpeg(buf, ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '28', '-pix_fmt', 'yuv420p', '-vf', "scale='min(1280,iw)':-2", '-c:a', 'aac', '-b:a', '96k', '-movflags', '+faststart', '-f', 'mp4'], 'mp4');

/** معلومات الملف من ffmpeg (بلا إخراج): نحتاج ترميز الفيديو فقط. */
function probe(buf) {
  return new Promise((resolve) => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'oc-'));
    const inp = path.join(dir, 'in');
    fs.writeFileSync(inp, buf);
    const p = spawn(ffmpegPath || 'ffmpeg', ['-hide_banner', '-i', inp]);
    let err = '';
    p.stderr.on('data', (d) => (err += d));
    const done = () => {
      fs.rmSync(dir, { recursive: true, force: true });
      resolve(err);
    };
    p.on('error', done);
    p.on('close', done);
  });
}

// فيديو الآيفون غالباً H.264 داخل ‎.mov: يكفي نقله إلى mp4 دون إعادة ترميز (ثوانٍ حتى على معالج
// ضعيف كـ Render المجاني). إعادة الترميز (بطيئة) فقط إن كان HEVC أو غيره.
const remuxMp4 = (buf) => ffmpeg(buf, ['-c', 'copy', '-movflags', '+faststart', '-f', 'mp4'], 'mp4');
async function videoForWhatsApp(buf, mime) {
  const info = await probe(buf);
  const h264 = /Video: h264/.test(info);
  if (h264 && /mp4/i.test(mime || '') && !/Video: hevc/.test(info)) return buf;
  if (h264) {
    try {
      return await remuxMp4(buf);
    } catch {
      // نكمل إلى إعادة الترميز
    }
  }
  return toMp4(buf);
}

async function audioSeconds(buf) {
  return opusSeconds(buf);
}

// ─────────────────────────── الإرسال ───────────────────────────
const DEFAULT_CC = (process.env.DEFAULT_CC || '964').replace(/\D/g, '') || '964';
function toJid(chat) {
  const c = String(chat || '').replace(/[٠-٩]/g, (x) => '٠١٢٣٤٥٦٧٨٩'.indexOf(x));
  if (c.includes('@')) return jidNormalizedUser(c);
  let d = c.replace(/\D/g, '');
  if (!c.trim().startsWith('+')) {
    if (d.startsWith('00')) d = d.slice(2);
    else if (d.startsWith('0')) d = DEFAULT_CC + d.slice(1); // 0770… ⇒ 964770…
  }
  return d.length >= 8 && d.length <= 15 ? `${d}@s.whatsapp.net` : null;
}

async function ensureConnected() {
  if (!linked()) throw new Error('not_linked');
  if (!sock) await connect();
  if (!(await waitFor(() => connected, 30000))) throw new Error('not_connected');
}

/** الرد على رسالة: يكفي واتساب مفتاحها ونصها المختصر. */
function quotedFor(jid, qt) {
  if (!qt?.id) return undefined;
  const ref = media[qt.id]?.m;
  if (ref) return { quoted: ref };
  const ok = origKeys.get(String(qt.id));
  return {
    quoted: {
      key: ok || { remoteJid: jid, id: String(qt.id), fromMe: !!qt.fromMe, participant: qt.author || undefined },
      message: { conversation: String(qt.text || '').slice(0, 300) },
    },
  };
}

async function sendText(chat, text, quoted) {
  const jid = toJid(chat);
  if (!jid) throw new Error('bad_chat');
  if (!String(text || '').trim() || String(text).length > 6000) throw new Error('bad_text');
  await ensureConnected();
  const m = await sock.sendMessage(jid, { text: String(text) }, quotedFor(jid, quoted));
  recentlySent.set(m.key.id, Date.now());
  keepSent(m);
  return { id: m.key.id, ts: Number(m.messageTimestamp || 0) * 1000 || Date.now(), chat: jid, lite: toLite(m) };
}

/** ما أرسله جهاز يظهر في أجهزتك الأخرى أيضاً (كواتساب): يدخل السجل المشترك.
 *  sentTemp يجعل الجهاز المرسل يتجاهله (عنده نسخته المؤقتة التي تتحول بـ «sent»). */
const sharedIds = new Set();
function shareSent(r, temp) {
  const lite = r?.lite;
  if (!lite || sharedIds.has(lite.id)) return; // إعادة الطلب نفسه (once) لا تكرر
  sharedIds.add(lite.id);
  if (sharedIds.size > 2000) sharedIds.delete(sharedIds.values().next().value);
  enqueue({ t: 'msg', m: { ...lite, chat: r.chat ? canon(r.chat) : lite.chat, sentTemp: temp || null } });
}

async function sendMedia(chat, type, buf, mime, caption, fileName) {
  const jid = toJid(chat);
  if (!jid) throw new Error('bad_chat');
  await ensureConnected();
  let content;
  if (type === 'ptt') {
    const ogg = await toOpus(buf);
    const pages = oggPages(ogg);
    const tags = pages?.[1] ? ogg.subarray(pages[1].start + pages[1].hlen, pages[1].start + pages[1].hlen + pages[1].len).toString('latin1', 12, 20) : '?';
    content = { audio: ogg, mimetype: 'audio/ogg; codecs=opus', ptt: true, seconds: await audioSeconds(ogg) };
    diag.ptt = { at: Date.now(), inMime: mime || '?', inBytes: buf.length, outBytes: ogg.length, pages: pages?.length || 0, vendor: tags, seconds: content.seconds };
    console.log(`بصمة: ${diag.ptt.inMime} ${buf.length}B ⇒ ogg/opus ${ogg.length}B · ${pages?.length || 0} صفحات · ${tags} · ${content.seconds}ث`);
  } else if (type === 'image') {
    content = { image: buf, caption: caption || undefined, mimetype: mime || 'image/jpeg' };
  } else if (type === 'video') {
    const mp4 = await videoForWhatsApp(buf, mime);
    content = { video: mp4, caption: caption || undefined, mimetype: 'video/mp4' };
  } else {
    content = { document: buf, mimetype: mime || 'application/octet-stream', fileName: fileName || 'ملف', caption: caption || undefined };
  }
  const m = await sock.sendMessage(jid, content);
  recentlySent.set(m.key.id, Date.now());
  keepSent(m);
  if (type === 'ptt' && diag.ptt) {
    const a = m.message?.audioMessage || {};
    diag.ptt.sent = { ptt: !!a.ptt, mime: a.mimetype, len: Number(a.fileLength || 0), path: String(a.directPath || '').split('/').slice(0, 3).join('/'), seconds: a.seconds, waveform: !!a.waveform?.length };
    console.log('بصمة أُرسلت:', JSON.stringify(diag.ptt.sent));
    pushStatus();
  }
  const lite = toLite(m);
  if (lite) rememberMedia(m, lite);
  return { id: m.key.id, ts: Number(m.messageTimestamp || 0) * 1000 || Date.now(), chat: jid, lite };
}

// ─────────────────────────── التوجيه (Forward) ───────────────────────────
// كواتساب: الوسائط لا تُرفع من جديد — تُرسل بمفاتيحها ورابطها على خوادم واتساب (sendMessage { forward }).
// النص يصير extendedTextMessage بعلامة «مُعاد توجيهها». حد واتساب: 5 محادثات في المرة.
const FWD_TARGETS = 5;
const FWD_ITEMS = 30;
const FWD_TYPES = new Set(['text', 'image', 'video', 'audio', 'ptt', 'document', 'sticker']);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** الرسالة الأصلية بالشكل الذي يحتاجه التوجيه، من مرجع الخادم أو من المرجع الذي يحمله الجهاز. */
function forwardSource(it) {
  const id = String(it?.id || '');
  const chat = toJid(it?.chat || '');
  if (!id || !chat || !FWD_TYPES.has(it?.type)) return null;
  if (it.type === 'text') {
    const text = String(it.text || '');
    if (!text.trim() || text.length > 6000) return null;
    return { key: { remoteJid: chat, id, fromMe: !!it.fromMe }, message: { conversation: text } };
  }
  let src = media[id]?.m || null;
  if (!src && typeof it.ref === 'string' && it.ref.length < 64 * 1024) {
    try {
      src = JSON.parse(it.ref, BufferJSON.reviver);
    } catch {
      src = null;
    }
  }
  if (!src?.message || !src.key) return null;
  return { ...src, key: { ...src.key, fromMe: !!src.key.fromMe } };
}

/** وسائط قديمة: نطلب من واتساب رابطاً جديداً قبل التوجيه (وإلا قد لا يستطيع المستلم تنزيلها). */
async function freshMedia(src) {
  const c = normalizeMessageContent(src.message);
  const body = c?.[getContentType(c)];
  const ts = Number(body?.mediaKeyTimestamp || src.messageTimestamp || 0) * 1000;
  if (!body?.mediaKey || !ts || Date.now() - ts < 7 * 86400000) return src;
  try {
    return (await sock.updateMediaMessage(src)) || src;
  } catch {
    return src;
  }
}

async function forwardMessages(items, to) {
  await ensureConnected();
  const targets = [...new Set((Array.isArray(to) ? to : []).map((t) => toJid(t)).filter(Boolean))].slice(0, FWD_TARGETS);
  if (!targets.length) throw new Error('no_targets');
  const list = (Array.isArray(items) ? items : []).slice(0, FWD_ITEMS).sort((a, b) => Number(a?.ts || 0) - Number(b?.ts || 0));
  const srcs = [];
  let skipped = 0;
  for (const it of list) {
    const src = forwardSource(it);
    if (!src) {
      skipped++;
      continue;
    }
    srcs.push(it.type === 'text' ? src : await freshMedia(src));
  }
  if (!srcs.length) throw new Error('nothing_to_forward');
  let ok = 0;
  const failed = [];
  for (const jid of targets) {
    for (const src of srcs) {
      try {
        const m = await sock.sendMessage(jid, { forward: src });
        recentlySent.set(m.key.id, Date.now());
        keepSent(m);
        const lite = toLite(m);
        if (lite) rememberMedia(m, lite);
        shareSent({ lite, chat: jid }, null);
        ok++;
      } catch (e) {
        failed.push({ chat: jid, id: src.key.id, error: String(e?.message || e).slice(0, 120) });
      }
      await sleep(300); // تتابع هادئ كواتساب نفسه، لا دفعة واحدة
    }
  }
  console.log(`توجيه: ${srcs.length} رسالة ← ${targets.length} محادثة · نجح ${ok}${failed.length ? ` · فشل ${failed.length}` : ''}${skipped ? ` · تُجوهل ${skipped}` : ''}`);
  return { ok, failed, skipped, targets };
}

setInterval(() => {
  const cut = Date.now() - 10 * 60000;
  for (const [k, v] of recentlySent) if (v < cut) recentlySent.delete(k);
  for (const [k, v] of byTemp) if (v.at < cut) byTemp.delete(k);
}, 60000).unref();

function keyOf(jid, t) {
  return { remoteJid: jid, id: String(t?.id || ''), fromMe: !!t?.fromMe, participant: t?.author || undefined };
}

async function react(chat, target, emoji) {
  const jid = toJid(chat);
  if (!jid || !target?.id) throw new Error('bad_target');
  await ensureConnected();
  await sock.sendMessage(jid, { react: { text: String(emoji || '').slice(0, 8), key: keyOf(jid, target) } });
}

async function revokeForAll(chat, target) {
  const jid = toJid(chat);
  if (!jid || !target?.id || !target.fromMe) throw new Error('bad_target');
  await ensureConnected();
  await sock.sendMessage(jid, { delete: keyOf(jid, target) });
}

async function markRead(chat, items) {
  if (!linked() || !sock || !Array.isArray(items) || !items.length) return;
  const jid = jidNormalizedUser(chat);
  const keys = items.slice(0, 200).map((x) => origKeys.get(String(x.id)) || { remoteJid: jid, id: String(x.id), participant: x.author || undefined, fromMe: false });
  try {
    await sock.readMessages(keys);
  } catch {
    // ليس مهماً
  }
}

// ─────────────────────────── HTTP ───────────────────────────
function authorized(req, url) {
  const given = String(req.headers['x-key'] || url.searchParams.get('k') || '');
  const a = Buffer.from(given);
  const b = Buffer.from(ACCESS_KEY);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function json(res, code, obj) {
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
  res.end(JSON.stringify(obj));
}

async function readBody(req, limit) {
  const chunks = [];
  let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > limit) throw new Error('too_large');
    chunks.push(c);
  }
  return Buffer.concat(chunks);
}

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.webmanifest': 'application/manifest+json',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
};

let iconsCache = null;
function iconFromJson(name) {
  // الأيقونات تُشحن نصاً (icons.json) لأن بعض الاستضافات ترفض الملفات الثنائية في الرفع المباشر
  try {
    iconsCache ??= JSON.parse(fs.readFileSync(path.join(PUBLIC_DIR, 'icons.json'), 'utf8'));
    return iconsCache[name] ? Buffer.from(iconsCache[name], 'base64') : null;
  } catch {
    return null;
  }
}

function serveStatic(url, res) {
  let p = decodeURIComponent(url.pathname);
  if (p === '/' || p === '') p = '/index.html';
  const full = path.normalize(path.join(PUBLIC_DIR, p));
  if (!full.startsWith(PUBLIC_DIR)) return false;
  if (!fs.existsSync(full) && /^\/icon-[\w-]+\.png$/.test(p)) {
    const buf = iconFromJson(p.slice(1));
    if (!buf) return false;
    res.writeHead(200, { 'content-type': 'image/png', 'cache-control': 'public, max-age=604800', 'content-length': buf.length });
    res.end(buf);
    return true;
  }
  if (!fs.existsSync(full) || fs.statSync(full).isDirectory()) return false;
  const ext = path.extname(full);
  res.writeHead(200, {
    'content-type': TYPES[ext] || 'application/octet-stream',
    'cache-control': ext === '.png' ? 'public, max-age=604800' : 'no-cache',
    'referrer-policy': 'no-referrer',
    'x-content-type-options': 'nosniff',
    ...(p === '/sw.js' ? { 'service-worker-allowed': '/' } : {}),
  });
  fs.createReadStream(full).pipe(res);
  return true;
}

export const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    if (!url.searchParams.has('keepalive')) learnOrigin(req);
    // واجهة الآيفون قد تُستضاف على موقع آخر (Netlify / Vercel / Firebase): يُسمح لها بالطلب،
    // والحماية بالمفتاح نفسه (x-key) لا بالموقع.
    if (url.pathname.startsWith('/api/') || url.pathname === '/ping') {
      res.setHeader('access-control-allow-origin', '*');
      res.setHeader('access-control-allow-headers', 'x-key, content-type');
      res.setHeader('access-control-allow-methods', 'GET, POST, OPTIONS');
      res.setHeader('access-control-max-age', '86400');
      if (req.method === 'OPTIONS') {
        res.writeHead(204);
        return res.end();
      }
    }
    if (req.method === 'GET' && url.pathname === '/ping') {
      // أرقام فقط (لا أسماء ولا نصوص): تكفي لمعرفة هل يصل شيء من واتساب دون مفتاح
      return json(res, 200, { ok: true, app: 'owner-chat', v: VERSION, lib: diag.lib, linked: linked(), connected, in: diag.incoming, bad: diag.undecryptable, ev: diag.events });
    }
    if (req.method === 'GET' && !url.pathname.startsWith('/api/')) {
      if (serveStatic(url, res)) return;
      return json(res, 404, { ok: false });
    }
    if (!authorized(req, url)) return json(res, 401, { ok: false, error: 'bad_key' });

    const route = `${req.method} ${url.pathname}`;
    if (route === 'GET /api/vapid') return json(res, 200, { ok: true, key: vapid.publicKey });

    if (route === 'POST /api/push-sub') {
      const b = JSON.parse((await readBody(req, 16 * 1024)).toString('utf8') || '{}');
      const sub = b.sub || b; // النسخ القديمة ترسل الاشتراك وحده
      if (!sub?.endpoint) return json(res, 400, { ok: false });
      const dev = String(b.dev || '').slice(0, 64) || null;
      const origin = /^https:\/\/[^/]+$/.test(String(b.origin || '')) ? String(b.origin) : null; // موقع الواجهة لفتح المحادثة من الإشعار
      // الآيفون يغيّر عنوان الاشتراك أحياناً: اشتراك الجهاز نفسه يحلّ محل القديم (لا إشعارات مكررة أو ضائعة)
      subs = [...subs.filter((s) => s.endpoint !== sub.endpoint && (!dev || s.dev !== dev)), { ...sub, dev, origin, at: Date.now() }].slice(-10);
      console.log(`اشتراك إشعارات ${dev ? `للجهاز ${dev.slice(0, 6)}` : ''} ← ${new URL(sub.endpoint).host} (المجموع ${subs.length})`);
      saveLater('push.enc', () => subs, 400, true);
      return json(res, 200, { ok: true });
    }

    if (route === 'GET /api/logs') return json(res, 200, { ok: true, v: VERSION, lines: logRing });

    // للبوابة: رقم الحساب بعد الربط (يُعرف به أن جهازاً جديداً ربط رقماً له حساب سابق فيُضم إليه)
    if (route === 'GET /api/me') return json(res, 200, { ok: true, linked: linked(), me: linked() ? myNumber() : null });
    if (route === 'POST /api/unlink') {
      await unlink();
      return json(res, 200, { ok: true });
    }

    if (route === 'POST /api/push-test') {
      if (!subs.length) return json(res, 200, { ok: false, error: 'no_subs', stats: pushStats });
      const payload = (s) => pushPayload(s, { title: 'رسائل المالك', body: 'إشعار تجريبي — الإشعارات تعمل ✓', chat: null, tag: `test-${Date.now()}` });
      const delay = Math.min(15, Math.max(0, Number(url.searchParams.get('delay') || 0)));
      if (delay) {
        // الآيفون يوقف التطبيق حين يُغلق؛ الخادم ينتظر ثم يرسل
        setTimeout(() => pushAll(payload).catch(() => {}), delay * 1000);
        return json(res, 200, { ok: true, scheduled: delay, subs: subs.length });
      }
      const n = await pushAll(payload);
      return json(res, 200, { ok: n > 0, delivered: n, subs: subs.length, stats: pushStats });
    }

    if (route === 'GET /api/check-number') {
      // هل الرقم على واتساب؟ (قبل فتح محادثة جديدة)
      const jid = toJid(url.searchParams.get('n') || '');
      if (!jid || !sock || !connected) return json(res, 200, { ok: true, known: false, jid });
      try {
        const [r] = (await Promise.race([sock.onWhatsApp(jid), new Promise((_, j) => setTimeout(() => j(new Error('timeout')), 8000))])) || [];
        return json(res, 200, { ok: true, known: true, exists: !!r?.exists, jid: r?.jid ? canon(r.jid, r.lid) : jid });
      } catch {
        return json(res, 200, { ok: true, known: false, jid });
      }
    }

    if (route === 'GET /api/state') return json(res, 200, { ok: true, rev, blob: store ? encrypt({ rev, store }) : null });

    if (route === 'POST /api/state') {
      const b = JSON.parse((await readBody(req, 8 * 1024 * 1024)).toString('utf8') || '{}');
      if (linked()) return json(res, 409, { ok: false, error: 'already_linked' });
      let d;
      try {
        d = decrypt(String(b.blob || ''));
      } catch {
        return json(res, 400, { ok: false, error: 'bad_blob' });
      }
      await closeSocket();
      store = d.store;
      rev = Math.max(rev, Number(d.rev || 0));
      saveLater('session.enc', () => ({ rev, store }), 10);
      await connect();
      await waitFor(() => connected, 20000);
      pushStatus();
      return json(res, 200, { ok: true, connected });
    }

    if (route === 'GET /api/media' || route === 'POST /api/media') {
      let id = url.searchParams.get('id') || '';
      let ref = media[id];
      if (req.method === 'POST') {
        // الجهاز يرسل مرجع الرسالة المحفوظ عنده (رسائل قديمة نسيها الخادم، أو ملف حذفه من الجهاز)
        const b = JSON.parse((await readBody(req, 64 * 1024)).toString('utf8') || '{}');
        id = String(b.id || id);
        ref = media[id];
        if (!ref && b.ref) {
          try {
            ref = { m: JSON.parse(String(b.ref), BufferJSON.reviver), at: Date.now() };
          } catch {
            ref = null;
          }
        }
      }
      if (!ref?.m?.message) return json(res, 404, { ok: false, error: 'gone' });
      await ensureConnected();
      let buf;
      try {
        buf = await downloadMediaMessage(ref.m, 'buffer', {}, { logger: pino({ level: 'silent' }), reuploadRequest: sock.updateMediaMessage });
      } catch (e) {
        // الرابط عند واتساب انتهى (404/410): نطلب من الهاتف إعادة رفعه ثم نعيد التنزيل
        console.error('تعذّر تنزيل وسائط، أطلب إعادة رفعها:', String(e?.message || e).slice(0, 120));
        try {
          const fresh = await sock.updateMediaMessage(ref.m);
          ref.m = slimMedia(fresh);
          if (media[id]) saveLater('media.enc', () => media, 1500);
          buf = await downloadMediaMessage(fresh, 'buffer', {});
        } catch (e2) {
          console.error('تعذّرت إعادة الرفع:', String(e2?.message || e2).slice(0, 120));
          return json(res, 404, { ok: false, error: 'gone' }); // الهاتف حذف الملف أيضاً
        }
      }
      const lite = toLite(ref.m);
      let mime = lite?.mime || 'application/octet-stream';
      if (lite?.type === 'ptt' || lite?.type === 'audio') {
        buf = await toAac(buf); // OGG/Opus ⇒ AAC يشغّله الآيفون
        mime = 'audio/mp4';
      }
      res.writeHead(200, { 'content-type': mime, 'content-length': buf.length, 'cache-control': 'no-store' });
      return res.end(buf);
    }

    if (route === 'POST /api/media-done') {
      // كان يحذف المرجع بعد أول تنزيل فلا يجده جهاز ثانٍ («انتهت مدة الوسائط»). يبقى الآن
      // MEDIA_DAYS يوماً لكل الأجهزة؛ الطلب مقبول لتوافق النسخ القديمة من التطبيق.
      await readBody(req, 64 * 1024);
      return json(res, 200, { ok: true });
    }

    if (route === 'GET /api/avatar') {
      const jid = url.searchParams.get('jid') || '';
      if (!linked() || !sock) { res.writeHead(204); return res.end(); }
      try {
        const u = await sock.profilePictureUrl(jidNormalizedUser(jid), 'image');
        const r = await fetch(u);
        const buf = Buffer.from(await r.arrayBuffer());
        res.writeHead(200, { 'content-type': r.headers.get('content-type') || 'image/jpeg', 'cache-control': 'no-store' });
        return res.end(buf);
      } catch {
        res.writeHead(204, { 'cache-control': 'no-store' }); // بلا صورة (ليس خطأً)
        return res.end();
      }
    }

    if (route === 'POST /api/send') {
      const type = url.searchParams.get('type') || 'document';
      const chat = url.searchParams.get('chat') || '';
      const caption = url.searchParams.get('caption') || '';
      const name = url.searchParams.get('name') || '';
      const buf = await readBody(req, MAX_UPLOAD);
      if (!buf.length) return json(res, 400, { ok: false, error: 'empty' });
      const temp = url.searchParams.get('temp') || '';
      const r = await once(temp, () => sendMedia(chat, type, buf, req.headers['content-type'], caption, name));
      const out = { ok: true, id: r.id, ts: r.ts, chat: r.chat };
      json(res, 200, out);
      shareSent(r, temp);
      return;
    }

    return json(res, 404, { ok: false, error: 'not_found' });
  } catch (e) {
    return json(res, 500, { ok: false, error: String(e?.message || e) });
  }
});

// ─────────────────────────── WebSocket ───────────────────────────
const wss = new WebSocketServer({ noServer: true, maxPayload: 1024 * 1024 });

server.on('upgrade', (req, socket, head) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname !== '/ws' || !authorized(req, url)) {
    socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
    return socket.destroy();
  }
  wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws));
});

wss.on('connection', (ws) => {
  const c = { ws, visible: true, visAt: Date.now() };
  clients.add(c);
  send(ws, status());
  // اتصال لا يرد على ping خلال 20 ثانية ⇒ يُقطع (الآيفون أُغلق دون إشعار)
  ws.isAlive = true;
  ws.on('pong', () => (ws.isAlive = true));
  const alive = setInterval(() => {
    if (!ws.isAlive) return ws.terminate();
    ws.isAlive = false;
    if (ws.readyState === 1) ws.ping();
  }, 20000);
  ws.on('close', () => {
    clearInterval(alive);
    clients.delete(c);
    syncMyPresence();
  });
  ws.on('message', async (raw) => {
    let msg;
    try {
      msg = JSON.parse(String(raw));
    } catch {
      return;
    }
    try {
      switch (msg.t) {
        case 'hello': {
          // ما فات الآيفون منذ آخر استلام
          const after = Number(msg.after || 0);
          const pending = q.items.filter((x) => x.seq > after);
          for (let i = 0; i < pending.length; i += 300) send(ws, { t: 'batch', items: pending.slice(i, i + 300) });
          send(ws, { t: 'synced', seq: q.seq });
          break;
        }
        case 'ackq':
          // كان يحذف ما استلمه هذا الجهاز — فلا يجده جهاز ثانٍ. السجل يبقى الآن لكل الأجهزة،
          // وكل جهاز يتذكر موضعه (after) بنفسه؛ الحجم محدود بـ QUEUE_MAX.
          break;
        case 'vis':
          if (msg.dev) c.dev = String(msg.dev).slice(0, 64);
          c.visible = !!msg.v;
          c.visAt = Date.now();
          syncMyPresence();
          break;
        case 'watch': {
          // المحادثة المفتوحة: نشترك في حالة صاحبها ونرسل آخر ما نعرفه فوراً
          c.watch = msg.jid ? toJid(msg.jid) : null;
          if (c.watch) {
            syncMyPresence();
            watchPresence(c.watch);
            send(ws, presenceOut(c.watch));
          }
          break;
        }
        case 'typing': {
          const jid = toJid(msg.jid);
          const st = ['composing', 'recording', 'paused'].includes(msg.state) ? msg.state : 'paused';
          if (jid && sock && connected) sock.sendPresenceUpdate(st, jid).catch(() => {});
          break;
        }
        case 'link':
          await startLink();
          pushStatus();
          break;
        case 'pair': {
          const phone = String(msg.phone || '').replace(/\D/g, '');
          if (phone.length < 10 || phone.length > 15) return send(ws, { t: 'pair', error: 'bad_phone' });
          const code = await pairCode(phone);
          send(ws, { t: 'pair', code });
          break;
        }
        case 'unlink':
          await unlink();
          break;
        case 'send': {
          const r = await once(msg.temp, () => sendText(msg.chat, msg.text, msg.quoted));
          send(ws, { t: 'sent', temp: msg.temp, id: r.id, ts: r.ts, chat: r.chat });
          shareSent(r, msg.temp);
          break;
        }
        case 'forward': {
          const r = await once(msg.temp, () => forwardMessages(msg.items, msg.to));
          send(ws, { t: 'forwarded', temp: msg.temp, ok: r.ok, failed: r.failed.length, skipped: r.skipped, to: r.targets.map((j) => canon(j)) });
          break;
        }
        case 'react':
          await react(msg.chat, msg.target, msg.emoji);
          break;
        case 'revoke':
          await revokeForAll(msg.chat, msg.target);
          break;
        case 'read': {
          const items = Array.isArray(msg.items) ? msg.items : [];
          sharedRead(String(msg.chat || ''), items.map((x) => x?.id), { upTo: Number(msg.upTo) || 0, all: !!msg.all });
          await markRead(msg.chat, items);
          break;
        }
        default:
          break;
      }
    } catch (e) {
      send(ws, { t: 'error', temp: msg.temp || null, op: msg.t, error: String(e?.message || e) });
    }
  });
});

// ─────────────────────────── الإقلاع ───────────────────────────
{
  const d = load('session.enc', null);
  if (d?.store) {
    store = d.store;
    rev = Number(d.rev || 0);
    console.log('جلسة محفوظة — إعادة الاتصال');
    connect().catch((e) => console.error(e.message));
  }
}

// لا ينام: زيارة الرابط العام كل 10 دقائق (Render المجاني ينام بعد 15 دقيقة بلا طلبات)
const PUBLIC_URL = (
  process.env.PUBLIC_URL ||
  process.env.RENDER_EXTERNAL_URL ||
  (process.env.SPACE_HOST ? `https://${process.env.SPACE_HOST}` : '')
).replace(/\/+$/, '');
if (PUBLIC_URL) {
  setInterval(() => {
    fetch(`${PUBLIC_URL}/ping?keepalive=1`, { signal: AbortSignal.timeout(20000) }).catch(() => {});
  }, 10 * 60000).unref();
}

// إغلاق منظّم (إعادة تشغيل الاستضافة): يُحفظ كل شيء قبل الخروج
async function shutdown(sig) {
  if (closing) return;
  closing = true;
  console.log(`${sig} — حفظ الحالة قبل الإغلاق`);
  flushSaves();
  if (REMOTE && remoteDirty) {
    clearTimeout(remoteT);
    remoteT = null;
    await Promise.race([remotePush(), new Promise((r) => setTimeout(r, 8000))]);
  }
  process.exit(0);
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));

if (process.env.NO_LISTEN !== '1') {
  server.on('error', (e) => {
    console.error(e.code === 'EADDRINUSE' ? `المنفذ ${PORT} مشغول` : e.message);
    process.exit(1);
  });
  server.listen(PORT, HOST, () => console.log(`رسائل المالك ${VERSION} على ${HOST}:${PORT}`));
}
