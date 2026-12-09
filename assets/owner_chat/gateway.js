// رسائل المالك — البوابة: حساب واتساب مستقل لكل جهاز.
//
// • كل حساب يعمل في عملية مستقلة (server.js نفسه) بمفتاحه ومجلده وفرعه في مستودع الحالة،
//   فلا يرى جهاز محادثات حساب جهاز آخر.
// • الحساب الرئيسي (main) مفتاحه ACCESS_KEY — الأجهزة المرتبطة به سابقاً تعمل كما هي.
// • حساب جديد يُنشأ فقط بدعوة: رمز QR في برنامج الناصر يحمل دعوة موقّعة بـ ACCESS_KEY، صالحة
//   30 دقيقة ولمرة واحدة. الدعوة لا تكشف أي حساب: تفتح الموقع فارغاً، ثم تربط واتساب كأول مرة.
// • الحساب = رقم واتساب (كواتساب نفسه): كل جهاز يأخذ «مفتاح جهاز» خاصاً به. إن ربط جهاز جديد رقماً
//   له حساب سابق، يُضم الجهاز إلى ذلك الحساب فيرى محادثاته، ويُحذف الحساب المؤقت الذي أُنشئ له.
//   ومن لا يربط رقمك بهاتفك لا يرى محادثاتك أبداً.
// • الطلبات تُوجَّه حسب مفتاح الجهاز (x-key أو ?k=) إلى عملية الحساب، بمفتاح الحساب الحقيقي.

import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const VERSION = '1.10.0';
const MASTER = (process.env.ACCESS_KEY || '').trim();
const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.HOST || '0.0.0.0';
const MAX_ACCOUNTS = Math.max(1, Number(process.env.MAX_ACCOUNTS || 3)); // مع الرئيسي
const CHILD_ENTRY = process.env.CHILD_ENTRY || 'server.js';
const BASE_PORT = Number(process.env.CHILD_PORT_BASE || 18100);
const CHILD_HEAP = Number(process.env.CHILD_HEAP || 110); // ميغابايت لكل حساب
const INVITE_MAX_S = 24 * 3600;

const log = (...a) => console.log('[بوابة]', ...a);

// ── مجلد البيانات: أول مجلد يقبل الكتابة (كما في server.js) ──
function pickDir() {
  const tries = [process.env.STATE_DIR, path.join(HERE, 'data'), path.join(os.tmpdir(), 'owner-chat-data')];
  for (const d of [...new Set(tries.filter(Boolean))]) {
    try {
      fs.mkdirSync(d, { recursive: true });
      const probe = path.join(d, `.g${process.pid}`);
      fs.writeFileSync(probe, '1');
      fs.rmSync(probe, { force: true });
      return d;
    } catch {
      // التالي
    }
  }
  throw new Error('لا يوجد مجلد قابل للكتابة');
}
const DATA = pickDir();

// ── السجل المشفّر للحسابات (المفاتيح فيه) ──
const KEY = crypto.createHash('sha256').update(`owner-chat-accounts|${MASTER}`).digest();
const enc = (o) => {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', KEY, iv);
  const data = Buffer.concat([c.update(JSON.stringify(o)), c.final()]);
  return JSON.stringify({ v: 1, iv: iv.toString('base64'), tag: c.getAuthTag().toString('base64'), data: data.toString('base64') });
};
const dec = (s) => {
  const j = JSON.parse(s);
  const d = crypto.createDecipheriv('aes-256-gcm', KEY, Buffer.from(j.iv, 'base64'));
  d.setAuthTag(Buffer.from(j.tag, 'base64'));
  return JSON.parse(Buffer.concat([d.update(Buffer.from(j.data, 'base64')), d.final()]).toString('utf8'));
};
const REG_FILE = path.join(DATA, 'accounts.enc');
let reg = { accounts: [], devices: [], used: {} }; // accounts: [{ id, key, at, me }] — الرئيسي ليس فيه · devices: [{ h, acc, at }]

// نسخة السجل على GitHub (فرع accounts) — قرص الاستضافة قد يُمسح
const GH = process.env.GH_API || 'https://api.github.com';
const GH_TOKEN = (process.env.GH_TOKEN || '').trim();
const STATE_REPO = (process.env.STATE_REPO || '').trim();
const REMOTE = !!GH_TOKEN && /^[\w.-]+\/[\w.-]+$/.test(STATE_REPO);
const ghH = () => ({ authorization: `Bearer ${GH_TOKEN}`, accept: 'application/vnd.github+json', 'x-github-api-version': '2022-11-28', 'user-agent': 'alnaser-owner-chat' });
async function ghCall(method, p, body) {
  const r = await fetch(`${GH}/repos/${STATE_REPO}${p}`, { method, headers: { ...ghH(), 'content-type': 'application/json' }, body: body && JSON.stringify(body), signal: AbortSignal.timeout(30000) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`GitHub ${r.status} ${j.message || ''}`.trim());
  return j;
}
async function regRemoteRead() {
  const r = await fetch(`${GH}/repos/${STATE_REPO}/contents/accounts.json?ref=accounts`, { headers: { ...ghH(), accept: 'application/vnd.github.raw' }, signal: AbortSignal.timeout(30000) });
  if (r.status === 404) return null;
  if (!r.ok) throw new Error(`GitHub ${r.status}`);
  return r.text();
}
async function regRemoteWrite(text) {
  const blob = await ghCall('POST', '/git/blobs', { content: Buffer.from(text).toString('base64'), encoding: 'base64' });
  const tree = await ghCall('POST', '/git/trees', { tree: [{ path: 'accounts.json', mode: '100644', type: 'blob', sha: blob.sha }] });
  const commit = await ghCall('POST', '/git/commits', { message: 'accounts', tree: tree.sha, parents: [] });
  try {
    await ghCall('PATCH', '/git/refs/heads/accounts', { sha: commit.sha, force: true });
  } catch (e) {
    if (!/ 404| 422/.test(e.message)) throw e;
    await ghCall('POST', '/git/refs', { ref: 'refs/heads/accounts', sha: commit.sha });
  }
}
let regT = null;
function saveReg() {
  const now = Math.floor(Date.now() / 1000);
  for (const [n, exp] of Object.entries(reg.used)) if (exp < now) delete reg.used[n];
  const text = enc(reg);
  fs.writeFileSync(REG_FILE, text);
  if (!REMOTE) return;
  clearTimeout(regT);
  regT = setTimeout(() => regRemoteWrite(text).catch((e) => log('تعذّر حفظ سجل الحسابات على GitHub:', e.message)), 1500);
}
async function loadReg() {
  try {
    if (fs.existsSync(REG_FILE)) {
      reg = { accounts: [], devices: [], used: {}, ...dec(fs.readFileSync(REG_FILE, 'utf8')) };
      return;
    }
  } catch (e) {
    log('سجل الحسابات المحلي غير مقروء:', e.message);
  }
  if (!REMOTE) return;
  try {
    const t = await regRemoteRead();
    if (t) {
      reg = { accounts: [], devices: [], used: {}, ...dec(t) };
      fs.writeFileSync(REG_FILE, t);
      log(`استُعيد سجل الحسابات من GitHub (${reg.accounts.length})`);
    }
  } catch (e) {
    log('تعذّرت استعادة سجل الحسابات:', e.message);
  }
}

// ── عمليات الحسابات ──
const kids = new Map(); // id ⇒ { id, key, port, proc, closing, restarts }
const byKey = new Map(); // sha256(مفتاح) ⇒ id الحساب (مفاتيح الأجهزة + مفتاح الحساب الرئيسي)
let mainMe = null; // رقم الحساب الرئيسي إن كان مرتبطاً
const hk = (k) => crypto.createHash('sha256').update(String(k)).digest('hex');
let closing = false;
let nextPort = BASE_PORT;

function accountDir(id) {
  return id === 'main' ? DATA : path.join(DATA, 'acc', id);
}

function startKid(acc) {
  const kid = kids.get(acc.id) || { id: acc.id, key: acc.key, port: nextPort++, restarts: 0, index: kids.size };
  kids.set(acc.id, kid);
  if (acc.id === 'main') byKey.set(hk(acc.key), 'main'); // المفتاح الرئيسي يبقى صالحاً للأجهزة القديمة
  const env = {
    ...process.env,
    PORT: String(kid.port),
    HOST: '127.0.0.1',
    ACCESS_KEY: acc.key,
    STATE_DIR: accountDir(acc.id),
    STATE_BRANCH: acc.id === 'main' ? 'main' : `acc-${acc.id}`,
    PUBLIC_URL: '', // البوابة وحدها تبقي الخادم مستيقظاً
    RENDER_EXTERNAL_URL: '',
    SPACE_HOST: '',
    VAPID_SUBJECT: process.env.VAPID_SUBJECT || process.env.PUBLIC_URL || '',
    CHILD_INDEX: String(kid.index),
    NODE_OPTIONS: `--max-old-space-size=${CHILD_HEAP}`,
    // الحسابات تتشارك حد GitHub (نحو 500 عملية إنشاء/ساعة): مهلة الحفظ القريب تكبر بعددها
    REMOTE_SOON_MS: process.env.REMOTE_SOON_MS || String(60000 * MAX_ACCOUNTS),
  };
  const proc = spawn(process.execPath, [path.join(HERE, CHILD_ENTRY)], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  kid.proc = proc;
  const tag = acc.id === 'main' ? '' : `[${acc.id}] `;
  const pipe = (stream, out) => {
    let buf = '';
    stream.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) >= 0) {
        out.write(`${tag}${buf.slice(0, i)}\n`);
        buf = buf.slice(i + 1);
      }
    });
  };
  pipe(proc.stdout, process.stdout);
  pipe(proc.stderr, process.stderr);
  proc.on('exit', (code, sig) => {
    if (kid.proc !== proc) return;
    kid.proc = null;
    if (closing || kid.closing) return;
    kid.restarts++;
    const wait = Math.min(60000, 2000 * 2 ** Math.min(kid.restarts - 1, 5));
    log(`الحساب ${acc.id} توقف (${code ?? sig}) — إعادة تشغيل بعد ${wait / 1000} ث`);
    setTimeout(() => !closing && !kid.closing && startKid(acc), wait);
  });
  return kid;
}

async function waitUp(kid, ms = 15000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const ok = await new Promise((res) => {
      const r = http.get({ host: '127.0.0.1', port: kid.port, path: '/ping', timeout: 1000 }, (x) => {
        x.resume();
        res(x.statusCode === 200);
      });
      r.on('error', () => res(false));
      r.on('timeout', () => r.destroy());
    });
    if (ok) return true;
    await new Promise((r) => setTimeout(r, 300));
  }
  return false;
}

// ── الدعوات: exp.nonce.sig (توقيع HMAC بـ ACCESS_KEY؛ برنامج الناصر يصنعها) ──
const b64u = (b) => Buffer.from(b).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function checkInvite(inv) {
  const m = /^(\d{9,11})\.([\w-]{8,64})\.([\w-]{20,})$/.exec(String(inv || '').trim());
  if (!m || !MASTER) return 'bad';
  const [, exp, nonce, sig] = m;
  const want = b64u(crypto.createHmac('sha256', MASTER).update(`${exp}.${nonce}`).digest());
  const a = Buffer.from(sig);
  const b = Buffer.from(want);
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) return 'bad';
  const now = Math.floor(Date.now() / 1000);
  if (Number(exp) < now) return 'expired';
  if (Number(exp) > now + INVITE_MAX_S) return 'bad';
  if (reg.used[nonce]) return 'used';
  return { nonce, exp: Number(exp) };
}

/** مفتاح جديد لجهاز في حساب. الجهاز لا يعرف مفتاح الحساب نفسه. */
function newDevice(accId) {
  const dk = b64u(crypto.randomBytes(24));
  reg.devices.push({ h: hk(dk), acc: accId, at: Date.now() });
  byKey.set(hk(dk), accId);
  saveReg();
  return dk;
}

async function createAccount(inv) {
  if (reg.accounts.length + 1 >= MAX_ACCOUNTS) return { error: 'full' };
  reg.used[inv.nonce] = inv.exp;
  const id = crypto.randomBytes(3).toString('hex');
  const acc = { id, key: b64u(crypto.randomBytes(24)), at: Date.now(), me: null };
  reg.accounts.push(acc);
  const dk = newDevice(id);
  const kid = startKid(acc);
  await waitUp(kid);
  watchLink(acc);
  log(`حساب جديد ${id} (${reg.accounts.length + 1}/${MAX_ACCOUNTS})`);
  return { key: dk, id };
}

/** رقم الحساب من عمليته (null إن لم يُربط). */
function childMe(kid) {
  return new Promise((res) => {
    const r = http.get({ host: '127.0.0.1', port: kid.port, path: '/api/me', headers: { 'x-key': kid.key }, timeout: 4000 }, (x) => {
      let b = '';
      x.on('data', (d) => (b += d));
      x.on('end', () => {
        try {
          res(JSON.parse(b).me || null);
        } catch {
          res(null);
        }
      });
    });
    r.on('error', () => res(null));
    r.on('timeout', () => r.destroy());
  });
}

/** حالة الربط كما تقولها عملية الحساب: true/false، أو undefined إن لم ترد (لا نبني عليها حذفاً). */
function childLinked(kid) {
  return new Promise((res) => {
    if (!kid?.proc) return res(undefined);
    const r = http.get({ host: '127.0.0.1', port: kid.port, path: '/api/me', headers: { 'x-key': kid.key }, timeout: 5000 }, (x) => {
      let b = '';
      x.on('data', (d) => (b += d));
      x.on('end', () => {
        try {
          const j = JSON.parse(b);
          res(typeof j.linked === 'boolean' ? j.linked : undefined);
        } catch {
          res(undefined);
        }
      });
    });
    r.on('error', () => res(undefined));
    r.on('timeout', () => r.destroy());
  });
}

// حساب أُنشئ بدعوة ولم يُربط به رقم خلال UNLINKED_HOURS ⇒ مهجور (لا محادثات فيه أصلاً):
// يُحذف ليعود مكانه متاحاً لدعوة جديدة، وتتحرر ذاكرته. لا يُحذف إلا إن قالت عمليته صراحةً «غير مربوط».
const UNLINKED_HOURS = Math.max(0.005, Number(process.env.UNLINKED_HOURS) || 1);
const SWEEP_MS = Math.max(5, Number(process.env.SWEEP_SEC) || 600) * 1000;
async function sweepUnlinked() {
  for (const acc of [...reg.accounts]) {
    if (closing || acc.me || acc.mergeInto || Date.now() - (acc.at || 0) < UNLINKED_HOURS * 3600000) continue;
    const linked = await childLinked(kids.get(acc.id));
    if (linked === true) {
      await resolveLink(acc);
      continue;
    }
    if (linked !== false) continue;
    log(`الحساب ${acc.id} لم يُربط برقم خلال ${UNLINKED_HOURS} ساعات — يُحذف`);
    await deleteAccount(acc.id);
  }
}

/** هل رُبط الحساب الجديد؟ إن رُبط برقم له حساب سابق ⇒ يُعلَّم للضم (mergeInto). يعيد true عند الربط. */
async function resolveLink(acc) {
  if (acc.me) return true;
  const kid = kids.get(acc.id);
  const me = kid?.proc ? await childMe(kid) : null;
  if (!me) return false;
  acc.me = me;
  if (kids.get('main')?.proc) mainMe = (await childMe(kids.get('main'))) || mainMe;
  const twin = mainMe === me ? { id: 'main' } : reg.accounts.find((a) => a !== acc && a.me === me && !a.mergeInto);
  if (twin) {
    acc.mergeInto = twin.id;
    log(`الحساب ${acc.id} رُبط برقم له حساب (${twin.id}) — يُضم إليه`);
  }
  saveReg();
  return true;
}
function watchLink(acc) {
  const until = Date.now() + 30 * 60000;
  const tick = async () => {
    if (closing || !reg.accounts.includes(acc) || acc.me || Date.now() > until) return;
    if (!(await resolveLink(acc))) setTimeout(tick, 3000);
  };
  setTimeout(tick, 3000);
}

/** ضم جهاز إلى حساب الرقم السابق، ثم فك ربط الحساب المؤقت وحذفه. */
async function mergeDevice(devHash, temp) {
  const target = temp.mergeInto;
  reg.devices = reg.devices.filter((d) => d.h !== devHash);
  byKey.delete(devHash);
  const dk = newDevice(target);
  const kid = kids.get(temp.id);
  setTimeout(async () => {
    // الحساب المؤقت يُفك ربطه (يختفي من «الأجهزة المرتبطة» في الهاتف) — إلا إن ما زال له جهاز آخر
    if (reg.devices.some((d) => d.acc === temp.id)) return;
    if (kid?.proc) {
      await new Promise((r) => {
        const q = http.request({ host: '127.0.0.1', port: kid.port, method: 'POST', path: '/api/unlink', headers: { 'x-key': kid.key }, timeout: 15000 }, (x) => {
          x.resume();
          x.on('end', r);
        });
        q.on('error', r);
        q.on('timeout', () => q.destroy());
        q.end();
      });
    }
    await deleteAccount(temp.id);
  }, 4000);
  return dk;
}

async function deleteAccount(id) {
  const kid = kids.get(id);
  if (kid) {
    kid.closing = true;
    kid.proc?.kill('SIGTERM');
    kids.delete(id);
  }
  for (const d of reg.devices.filter((x) => x.acc === id)) byKey.delete(d.h);
  reg.devices = reg.devices.filter((d) => d.acc !== id);
  reg.accounts = reg.accounts.filter((a) => a.id !== id);
  saveReg();
  setTimeout(() => fs.rmSync(accountDir(id), { recursive: true, force: true }), 3000);
  if (REMOTE) ghCall('DELETE', `/git/refs/heads/acc-${id}`).catch(() => {});
  log(`حُذف الحساب ${id}`);
}

// ── التوجيه ──
function keyOf(req, url) {
  return String(req.headers['x-key'] || url.searchParams.get('k') || '').trim();
}
function kidFor(key) {
  if (!key) return null;
  const id = byKey.get(hk(key));
  return id ? kids.get(id) : null;
}
/** مفتاح المالك (ACCESS_KEY) — مقارنة ثابتة الزمن. */
function isMaster(key) {
  const a = Buffer.from(String(key || ''));
  const b = Buffer.from(MASTER);
  return MASTER.length >= 24 && a.length === b.length && crypto.timingSafeEqual(a, b);
}
/** فك ربط حساب قبل حذفه: يختفي من «الأجهزة المرتبطة» في هاتف صاحبه بدل أن يبقى جهازاً ميتاً. */
function unlinkKid(kid) {
  return new Promise((r) => {
    if (!kid?.proc) return r();
    const q = http.request({ host: '127.0.0.1', port: kid.port, method: 'POST', path: '/api/unlink', headers: { 'x-key': kid.key }, timeout: 15000 }, (x) => {
      x.resume();
      x.on('end', r);
    });
    q.on('error', r);
    q.on('timeout', () => q.destroy());
    q.end();
  });
}

const json = (res, code, o) => {
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'access-control-allow-origin': '*' });
  res.end(JSON.stringify(o));
};
function readBody(req, max = 16 * 1024) {
  return new Promise((res, rej) => {
    const parts = [];
    let n = 0;
    req.on('data', (d) => {
      n += d.length;
      if (n > max) {
        rej(new Error('too_big'));
        req.destroy();
      } else parts.push(d);
    });
    req.on('end', () => res(Buffer.concat(parts).toString('utf8')));
    req.on('error', rej);
  });
}

/** المسار نفسه مع ?k= مستبدلاً بمفتاح الحساب الحقيقي (إن وُجد). */
function withAccountKey(rawUrl, kid) {
  const u = new URL(rawUrl, 'http://x');
  if (u.searchParams.has('k')) u.searchParams.set('k', kid.key);
  return u.pathname + u.search;
}

function proxy(req, res, kid) {
  const headers = { ...req.headers, 'x-forwarded-host': req.headers['x-forwarded-host'] || req.headers.host || '' };
  if (headers['x-key']) headers['x-key'] = kid.key;
  const p = http.request({ host: '127.0.0.1', port: kid.port, method: req.method, path: withAccountKey(req.url, kid), headers }, (pr) => {
    res.writeHead(pr.statusCode || 502, pr.headers);
    pr.pipe(res);
  });
  p.on('error', () => {
    if (!res.headersSent) json(res, 503, { ok: false, error: 'account_starting' });
    else res.destroy();
  });
  req.pipe(p);
}

function memMB() {
  let kb = 0;
  for (const pid of [process.pid, ...[...kids.values()].map((k) => k.proc?.pid).filter(Boolean)]) {
    try {
      kb += Number(/VmRSS:\s+(\d+)/.exec(fs.readFileSync(`/proc/${pid}/status`, 'utf8'))?.[1] || 0);
    } catch {
      // غير لينكس
    }
  }
  return Math.round(kb / 1024) || null;
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    if (req.method === 'OPTIONS' && (url.pathname.startsWith('/api/') || url.pathname === '/ping')) {
      res.writeHead(204, { 'access-control-allow-origin': '*', 'access-control-allow-headers': 'x-key, content-type', 'access-control-allow-methods': 'GET, POST, DELETE, OPTIONS', 'access-control-max-age': '86400' });
      return res.end();
    }
    const main = kids.get('main');

    if (url.pathname === '/api/invite' && req.method === 'POST') {
      const b = JSON.parse((await readBody(req)) || '{}');
      const inv = checkInvite(b.invite);
      if (typeof inv === 'string') return json(res, inv === 'bad' ? 403 : 410, { ok: false, error: inv });
      const r = await createAccount(inv);
      if (r.error) return json(res, 409, { ok: false, error: r.error, max: MAX_ACCOUNTS });
      return json(res, 200, { ok: true, ...r });
    }

    if (url.pathname === '/api/account' && (req.method === 'GET' || req.method === 'DELETE')) {
      const h = hk(keyOf(req, url));
      const id = byKey.get(h);
      if (!id) return json(res, 401, { ok: false, error: 'bad_key' });
      const acc = reg.accounts.find((a) => a.id === id);
      if (req.method === 'GET') {
        // ربط هذا الجهاز رقماً له حساب سابق ⇒ ينتقل إليه (يرى محادثاته كأي جهاز مرتبط في واتساب)
        if (acc && !acc.me) await resolveLink(acc);
        if (acc?.mergeInto && reg.devices.some((d) => d.h === h)) {
          const key = await mergeDevice(h, acc);
          return json(res, 200, { ok: true, merged: true, key, id: acc.mergeInto });
        }
        const devices = reg.devices.filter((d) => d.acc === id).length;
        return json(res, 200, { ok: true, id, main: id === 'main', devices, accounts: reg.accounts.length + 1, max: MAX_ACCOUNTS });
      }
      if (id === 'main') return json(res, 400, { ok: false, error: 'main' });
      await deleteAccount(id);
      return json(res, 200, { ok: true });
    }

    // خروج هذا الجهاز فقط: يُلغى مفتاحه، ويبقى الحساب لأجهزته الأخرى
    if (url.pathname === '/api/device' && req.method === 'DELETE') {
      const h = hk(keyOf(req, url));
      if (!reg.devices.some((d) => d.h === h)) return json(res, 200, { ok: true });
      reg.devices = reg.devices.filter((d) => d.h !== h);
      byKey.delete(h);
      saveReg();
      return json(res, 200, { ok: true });
    }

    // إدارة المالك من برنامج الناصر (مفتاح ACCESS_KEY فقط): قائمة الحسابات وحذف ما لا يحتاجه
    if (url.pathname === '/api/admin/accounts' && req.method === 'GET') {
      if (!isMaster(keyOf(req, url))) return json(res, 401, { ok: false, error: 'bad_key' });
      const list = await Promise.all(reg.accounts.map(async (a) => {
        const linked = await childLinked(kids.get(a.id));
        if (linked === true && !a.me) await resolveLink(a);
        return { id: a.id, me: a.me || null, at: a.at || 0, linked: linked ?? null, devices: reg.devices.filter((d) => d.acc === a.id).length, up: !!kids.get(a.id)?.proc };
      }));
      return json(res, 200, { ok: true, max: MAX_ACCOUNTS, unlinkedHours: UNLINKED_HOURS, main: { me: mainMe }, accounts: list });
    }
    if (url.pathname === '/api/admin/account' && req.method === 'DELETE') {
      if (!isMaster(keyOf(req, url))) return json(res, 401, { ok: false, error: 'bad_key' });
      const id = String(url.searchParams.get('id') || '');
      if (id === 'main') return json(res, 400, { ok: false, error: 'main' });
      if (!reg.accounts.some((a) => a.id === id)) return json(res, 404, { ok: false, error: 'not_found' });
      await unlinkKid(kids.get(id));
      await deleteAccount(id);
      return json(res, 200, { ok: true });
    }

    if (url.pathname === '/ping' && url.searchParams.has('gw')) {
      return json(res, 200, { ok: true, app: 'owner-chat-gateway', v: VERSION, accounts: reg.accounts.length + 1, max: MAX_ACCOUNTS, up: [...kids.values()].filter((k) => k.proc).length, mem: memMB() });
    }

    if (url.pathname.startsWith('/api/')) {
      const kid = kidFor(keyOf(req, url));
      if (!kid) return json(res, 401, { ok: false, error: 'bad_key' });
      return proxy(req, res, kid);
    }
    // الواجهة و/ping: من الحساب الرئيسي (الملفات نفسها لكل الحسابات)
    if (!main) return json(res, 503, { ok: false, error: 'starting' });
    return proxy(req, res, main);
  } catch (e) {
    if (!res.headersSent) json(res, 500, { ok: false, error: String(e.message || e) });
  }
});

// الاتصال الحي (WebSocket): يُمرَّر كما هو إلى عملية الحساب
server.on('upgrade', (req, sock, head) => {
  const url = new URL(req.url, 'http://localhost');
  const kid = kidFor(keyOf(req, url));
  if (!kid) {
    sock.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
    return;
  }
  const up = net.connect(kid.port, '127.0.0.1', () => {
    let raw = `${req.method} ${withAccountKey(req.url, kid)} HTTP/1.1\r\n`;
    for (let i = 0; i < req.rawHeaders.length; i += 2) {
      const name = req.rawHeaders[i];
      raw += `${name}: ${name.toLowerCase() === 'x-key' ? kid.key : req.rawHeaders[i + 1]}\r\n`;
    }
    if (!req.headers['x-forwarded-host'] && req.headers.host) raw += `X-Forwarded-Host: ${req.headers.host}\r\n`;
    up.write(`${raw}\r\n`);
    if (head?.length) up.write(head);
    sock.pipe(up).pipe(sock);
  });
  up.on('error', () => sock.destroy());
  sock.on('error', () => up.destroy());
});

// لا ينام: زيارة الرابط العام كل 10 دقائق
const PUBLIC_URL = (process.env.PUBLIC_URL || process.env.RENDER_EXTERNAL_URL || (process.env.SPACE_HOST ? `https://${process.env.SPACE_HOST}` : '')).replace(/\/+$/, '');
if (PUBLIC_URL) setInterval(() => fetch(`${PUBLIC_URL}/ping?keepalive=1`, { signal: AbortSignal.timeout(20000) }).catch(() => {}), 10 * 60000).unref();

async function shutdown() {
  if (closing) return;
  closing = true;
  log('إيقاف منظّم — حفظ كل الحسابات');
  const all = [...kids.values()].filter((k) => k.proc);
  await Promise.race([
    Promise.all(all.map((k) => new Promise((r) => {
      k.proc.once('exit', r);
      k.proc.kill('SIGTERM');
    }))),
    new Promise((r) => setTimeout(r, 9000)),
  ]);
  process.exit(0);
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);

await loadReg();
const mainKid = startKid({ id: 'main', key: MASTER || 'no-master-key' });
for (const acc of reg.accounts) {
  startKid(acc);
  if (!acc.me) watchLink(acc);
}
for (const d of reg.devices) byKey.set(d.h, d.acc);
// رقم الحساب الرئيسي (لضم أجهزة جديدة إليه إن رُبطت برقمه)
const refreshMainMe = async () => {
  mainMe = (await childMe(mainKid)) || mainMe;
};
setTimeout(refreshMainMe, 8000);
setInterval(refreshMainMe, 60000).unref();
setTimeout(() => sweepUnlinked().catch(() => {}), Math.min(90000, SWEEP_MS));
setInterval(() => sweepUnlinked().catch(() => {}), SWEEP_MS).unref();
server.on('error', (e) => {
  console.error(e.code === 'EADDRINUSE' ? `المنفذ ${PORT} مشغول` : e.message);
  process.exit(1);
});
server.listen(PORT, HOST, () => log(`رسائل المالك ${VERSION} على ${HOST}:${PORT} — الحسابات ${reg.accounts.length + 1}/${MAX_ACCOUNTS}`));
