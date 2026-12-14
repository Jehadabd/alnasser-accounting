// أدوات مشتركة صغيرة بلا اعتماديات.

/** رد JSON. */
export function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', ...headers },
  });
}

/** خطأ يُعاد للعميل برمز HTTP محدد ورسالة عربية واضحة. */
export class HttpError extends Error {
  constructor(status, message, code = 'error') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export const nowIso = () => new Date().toISOString();

/** تطبيع عربي للبحث: يوحّد الألف والياء والتاء المربوطة والحروف العراقية/الفارسية (گ چ پ ڤ ک ی)، ويحذف التشكيل والتطويل. */
export function normalizeArabic(s) {
  return String(s ?? '')
    .toLowerCase()
    .replace(/[\u064B-\u065F\u0670\u0640]/g, '') // تشكيل وتطويل
    .replace(/[أإآٱ]/g, 'ا')
    .replace(/[ىی]/g, 'ي')
    .replace(/ؤ/g, 'و')
    .replace(/ئ/g, 'ي')
    .replace(/ة/g, 'ه')
    .replace(/[گکڪ]/g, 'ك')
    .replace(/چ/g, 'ج')
    .replace(/پ/g, 'ب')
    .replace(/ڤ/g, 'ف')
    .replace(/[٠-٩]/g, (d) => String('٠١٢٣٤٥٦٧٨٩'.indexOf(d)))
    .replace(/[۰-۹]/g, (d) => String('۰۱۲۳۴۵۶۷۸۹'.indexOf(d)))
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
}

/** يحوّل الأرقام العربية والفارسية إلى أرقام لاتينية. */
export function asciiDigits(s) {
  return String(s ?? '')
    .replace(/[٠-٩]/g, (d) => String('٠١٢٣٤٥٦٧٨٩'.indexOf(d)))
    .replace(/[۰-۹]/g, (d) => String('۰۱۲۳۴۵۶۷۸۹'.indexOf(d)));
}

/**
 * يلتقط رقم موبايل عراقي من نص حر مهما كُتب: 07701234567، 0770 123 4567، ‎+964 770…، 00964…،
 * وبالأرقام العربية. يعيد الصيغة الموحّدة 07XXXXXXXXX، أو null.
 */
export function extractIraqiPhone(text) {
  const t = asciiDigits(text);
  const groups = [...t.matchAll(/\+?\d+/g)];
  for (let i = 0; i < groups.length; i++) {
    let d = '';
    for (let j = i; j < Math.min(groups.length, i + 5); j++) {
      if (j > i) {
        const gap = t.slice(groups[j - 1].index + groups[j - 1][0].length, groups[j].index);
        if (!/^[\s\-.()]{1,3}$/.test(gap)) break;
      }
      d += groups[j][0].replace(/\D/g, '');
      let n = d;
      if (n.startsWith('00964')) n = n.slice(5);
      else if (n.startsWith('964')) n = n.slice(3);
      if (n.startsWith('0')) n = n.slice(1);
      if (/^7\d{9}$/.test(n)) return '0' + n;
      if (d.length > 15) break;
    }
  }
  return null;
}

const CONTACT_LABELS = /(?:^|\s)(?:اسمي|الاسم|اسم|رقمي|الرقم|رقم|الهاتف|هاتفي|التلفون|موبايلي|المنطقه|المنطقة|منطقتي|منطقه|منطقة|العنوان|عنواني|عنوان|السكن|ساكن|من)(?=\s|:|$)\s*:?/g;

/**
 * يفكك رد الزبون حين يرسل بياناته مجردة («علي 07701234567 الكرادة» أو كل واحدة بسطر).
 * يعيد { phone, parts } حيث parts بقية النص مقطّعة بالأسطر والفواصل وبلا كلمات «اسمي/المنطقة».
 */
export function parseContact(text) {
  const raw = String(text ?? '');
  const phone = extractIraqiPhone(raw);
  let rest = asciiDigits(raw);
  if (phone) rest = rest.replace(/\+?\d[\d\s\-.()]{6,20}\d/g, '\n');
  const parts = rest
    .split(/[\n,،;؛|/]+|\s-\s/)
    .map((x) => x.replace(CONTACT_LABELS, ' ').replace(/[^\p{L}\p{N}\s]/gu, ' ').replace(/\s+/g, ' ').trim())
    .filter((x) => x && /\p{L}/u.test(x));
  return { phone, parts };
}

/** استعلام FTS5 آمن: كلمات مطبّعة، كل كلمة بادئة («شاح*»)، بلا عوامل FTS من المستخدم. */
export function ftsQuery(text, { any = false } = {}) {
  const words = normalizeArabic(text)
    .split(' ')
    .filter((w) => w.length >= 2)
    .slice(0, 8);
  if (!words.length) return '';
  return words.map((w) => `"${w.replace(/"/g, '')}"*`).join(any ? ' OR ' : ' ');
}

// ───────────── بحث ذكي باللهجة العراقية ─────────────

const AL = /^(?:وال|بال|فال|كال|لل|ال)(?=..)/;

/** نص الفهرسة: الكلمات المطبّعة + كل كلمة بلا «ال» (فيطابق «بيع» «البيع»). */
export function indexText(...parts) {
  const words = normalizeArabic(parts.filter(Boolean).join(' ')).split(' ').filter(Boolean);
  const extra = [];
  for (const w of words) {
    const bare = w.replace(AL, '');
    if (bare !== w) extra.push(bare);
  }
  return [...words, ...extra].join(' ');
}

const NUMBER_WORDS = {
  واحد: '1', وحده: '1', وحد: '1', اثنين: '2', ثنين: '2', اثنان: '2', اثنتين: '2', ثنتين: '2',
  ثلاث: '3', ثلاثه: '3', تلاث: '3', تلاثه: '3', ثلث: '3', اربع: '4', اربعه: '4', خمس: '5', خمسه: '5',
  ست: '6', سته: '6', سبع: '7', سبعه: '7', ثمان: '8', ثمانيه: '8', ثمن: '8', تمن: '8', تسع: '9', تسعه: '9',
  عشر: '10', عشره: '10', عشرين: '20', ثلاثين: '30', خمسين: '50', ميه: '100', مايه: '100', مئه: '100',
};

/** كلمات سؤال ومجاملة عراقية لا تصف المادة: تُحذف من البحث (لا من الفهرس). */
const STOP = new Set(
  `بيش بيشه بيشها بشكد بكم بجم شكد شكثر كم سعر سعره سعرها اسعار الاسعار السعر اكو ماكو عندكم عدكم عندك عدك عندي
   موجود موجوده متوفر متوفره يتوفر تتوفر توفر هذا هذه هاي هذي هاذا هذاك ذاك اريد اريده اريدها ابي ابغي ابا اطلب
   شنو شني شلون هل من في على عن لو او يا اخي اخوي عيني حبيبي حجي مرحبا هلا هلو السلام سلام عليكم ممكن رجاء لطفا
   شكو جم اشتري اخذ نريد تريد عدنا وياكم منكم الكم لكم بس يعني زين الي اللي ايش شو شي شيء شنوهي شنهي تبيعون تبيع
   المواد مواد البضاعه انواع نوع انواعها اشكال وشنو`.split(/\s+/).map((w) => normalizeArabic(w)),
);

/** كلمات البحث وصيغها البديلة: [[صيغ كلمة1], [صيغ كلمة2] ...]. */
export function searchTerms(text) {
  const words = normalizeArabic(text).split(' ').filter(Boolean);
  const stop = (w) => STOP.has(w) || STOP.has(w.replace(AL, ''));
  // «و» العطف لا تُعرف إلا بموقعها: بعد كلمة مادة («وايرات وسمنزات») هي «و»، وفي أول الكلام جزء من الاسم («وايرات»)
  const useful = words
    .map((w, i) => ({ w, joined: i > 0 && !stop(words[i - 1]) && /^و[^و]/.test(w) && w.length >= 4 }))
    .filter(({ w }) => !stop(w) && !(w.startsWith('و') && stop(w.slice(1))));
  const out = [];
  for (const { w, joined } of useful.slice(0, 8)) {
    if (/^\d+$/.test(w)) {
      out.push([{ t: w, exact: true }]);
      continue;
    }
    if (w.length < 2) continue;
    const forms = new Map();
    const add = (t, exact = false) => t.length >= 2 || exact ? forms.set(t, exact || forms.get(t) || false) : null;
    add(w);
    const bare = w.replace(AL, '');
    if (bare !== w) add(bare);
    // «و» عطف محتمل: الصيغة بلاها بديل لا بدل («وسمنزات» ← «سمنزات»، و«وسادة» تبقى «وسادة» أيضاً)
    const unjoined = joined && !NUMBER_WORDS[w] ? w.slice(1) : '';
    if (unjoined) add(unjoined);
    for (const x of [w, bare, unjoined].filter(Boolean)) {
      if (x.length >= 5 && x.endsWith('ات')) {
        add(x.slice(0, -2) + 'ه'); // «سماعات» ← «سماعه»
        add(x.slice(0, -2));
      } else if (x.length === 4 && x.endsWith('ات')) add(x.slice(0, -2)); // «دشات» ← «دش»
      else if (x.length >= 3 && x.endsWith('ت')) add(x.slice(0, -1) + 'ه'); // «مادت» = «ماده»
      else if (x.length >= 3 && x.endsWith('ه')) add(x.slice(0, -1) + 'ت');
    }
    const n = NUMBER_WORDS[bare] ?? NUMBER_WORDS[w];
    if (n) forms.set(n, true);
    out.push([...forms].map(([t, exact]) => ({ t, exact })));
  }
  return out;
}

const q1 = ({ t, exact }) => `"${t.replace(/"/g, '')}"${exact ? '' : '*'}`;
const group = (forms) => (forms.length === 1 ? q1(forms[0]) : `(${forms.map(q1).join(' OR ')})`);

/** استعلامات البحث بالترتيب: كل الكلمات، ثم أيٌّ منها، ثم بدايات الكلمات (للأخطاء الإملائية). */
export function searchQueries(text) {
  const terms = searchTerms(text);
  if (!terms.length) return [];
  const all = terms.map(group).join(' AND ');
  const flat = terms.flat();
  const any = flat.map(q1).join(' OR ');
  const stems = new Set();
  for (const f of flat) {
    if (f.exact) continue;
    const b = f.t.replace(AL, '');
    if (b.length >= 4) stems.add(b.slice(0, b.length >= 6 ? b.length - 2 : b.length - 1));
  }
  const fuzzy = [...stems].map((t) => `"${t}"*`).join(' OR ');
  return [...new Set([all, any, fuzzy].filter(Boolean))];
}

/** نفس searchQueries مع درجة كل استعلام: all (كل الكلمات)، any (بعضها)، fuzzy (بداياتها). */
export function searchQueryLevels(text) {
  const qs = searchQueries(text);
  if (!qs.length) return [];
  const terms = searchTerms(text);
  const all = terms.map(group).join(' AND ');
  const any = terms.flat().map(q1).join(' OR ');
  return qs.map((q) => ({ q, level: q === all ? 'all' : q === any ? 'any' : 'fuzzy' }));
}

export function hex(bytes) {
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export function hexToBytes(h) {
  const out = new Uint8Array(h.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.substr(i * 2, 2), 16);
  return out;
}

export function b64urlToBytes(s) {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function bytesToB64(bytes) {
  let s = '';
  const u = new Uint8Array(bytes);
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(s);
}

/** مقارنة بزمن ثابت (للتواقيع). */
export function timingSafeEqual(a, b) {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** يقصّ النص إلى حد أقصى من الأحرف (لحماية التوكنات والقاعدة). */
export const clip = (s, n) => {
  const t = String(s ?? '');
  return t.length > n ? t.slice(0, n) + '…' : t;
};

/**
 * يقسم رداً طويلاً إلى رسائل لا تتجاوز [max] حرفاً، عند نهايات الأسطر (ماسنجر يقطع ما بعد 2000 حرف بصمت).
 * سطر أطول من الحد وحده يُقسم عند المسافات، ثم بالقطع إن لزم.
 */
export function splitMessage(text, max = 1900) {
  const s = String(text ?? '');
  if (s.length <= max) return [s];
  const pieces = [];
  for (const line of s.split('\n')) {
    if (line.length <= max) {
      pieces.push(line);
      continue;
    }
    let rest = line;
    while (rest.length > max) {
      const cut = rest.lastIndexOf(' ', max);
      const at = cut > max / 2 ? cut : max;
      pieces.push(rest.slice(0, at));
      rest = rest.slice(at).trimStart();
    }
    if (rest) pieces.push(rest);
  }
  const out = [];
  let cur = '';
  for (const p of pieces) {
    if (cur && cur.length + 1 + p.length > max) {
      out.push(cur);
      cur = p;
    } else cur = cur ? `${cur}\n${p}` : p;
  }
  if (cur) out.push(cur);
  return out.map((m) => m.trim()).filter(Boolean);
}
