// tool/guide/dart_source.mjs
//
// 📄 قراءة نصوص كود Dart (قراءة فقط، لا يُنفَّذ منه شيء): الأقواس، النصوص الحرفية،
//    الاستدعاءات، الأصناف، وجسم كل شاشة. أساس بقية أدوات خريطة «مساعد الناصر».

import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

/** موضع القوس المقابل لـ { أو ( أو [ عند open، مع تجاهل النصوص والتعليقات. */
export function matchBrace(src, open) {
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    const c = src[i];
    if (c === '/' && src[i + 1] === '/') {
      const nl = src.indexOf('\n', i);
      if (nl < 0) return src.length - 1;
      i = nl;
    } else if (c === '/' && src[i + 1] === '*') {
      const e = src.indexOf('*/', i + 2);
      if (e < 0) return src.length - 1;
      i = e + 1;
    } else if (c === "'" || c === '"') {
      i = skipString(src, i);
    } else if (c === '(' || c === '[' || c === '{') depth++;
    else if (c === ')' || c === ']' || c === '}') {
      if (--depth === 0) return i;
    }
  }
  return src.length - 1;
}

/** نهاية النص الحرفي الذي يبدأ عند i (يدعم ''' و """ و r'…'). */
function skipString(src, i) {
  const q = src[i];
  const triple = src.startsWith(q.repeat(3), i);
  const raw = src[i - 1] === 'r';
  if (triple) {
    const e = src.indexOf(q.repeat(3), i + 3);
    return e < 0 ? src.length - 1 : e + 2;
  }
  for (let j = i + 1; j < src.length; j++) {
    if (src[j] === '\\' && !raw) j++;
    else if (src[j] === q || src[j] === '\n') return j;
  }
  return src.length - 1;
}

/** نص الاستدعاء بين القوس عند openIdx وقوسه المقابل (بلا القوسين)؛ null إن لم يُغلق. */
export function callArgs(src, openIdx) {
  const end = matchBrace(src, openIdx);
  return end >= src.length - 1 && !')]}'.includes(src[end]) ? null : src.slice(openIdx + 1, end);
}

/**
 * نص Dart حرفي يبدأ عند الموضع ('…' أو "…"، والمتجاورة تُضم).
 * null إن لم يكن حرفياً أو فيه $ (قيمة متغيّرة لا يُعرف نصها).
 */
export function literal(s, at = 0) {
  const re = /\s*(?:'((?:[^'\\\n]|\\.)*)'|"((?:[^"\\\n]|\\.)*)")/y;
  let out = '';
  let pos = at;
  let n = 0;
  for (;;) {
    re.lastIndex = pos;
    const m = re.exec(s);
    if (!m) break;
    out += m[1] ?? m[2];
    pos = re.lastIndex;
    n++;
  }
  if (!n || out.includes('$')) return null;
  return out.replace(/\\n/g, ' ').replace(/\\(.)/g, '$1').replace(/\s+/g, ' ').trim();
}

/** قيمة وسيط مسمّى حرفي: named("title: 'x'", 'title') = 'x'. */
export function named(args, name) {
  const m = new RegExp(`(?:^|[,(\\s])${name}:\\s*(?:const\\s+)?(?:Text\\(\\s*)?(?=['"])`).exec(args);
  return m ? literal(args, m.index + m[0].length) : null;
}

/** كل استدعاءات name( في النص: {args, at}. */
export function* calls(src, name) {
  const re = new RegExp(`(?<![\\w.])${name}\\(`, 'g');
  let m;
  while ((m = re.exec(src))) {
    const args = callArgs(src, m.index + m[0].length - 1);
    if (args != null) yield { args, at: m.index };
  }
}

/** الأصناف العليا في ملف: {name, ext, body}. */
export function classesOf(src) {
  const out = [];
  const re = /^(?:abstract\s+|final\s+|base\s+|sealed\s+)*class\s+(\w+)(?:<[^{]*?>)?\s+extends\s+([\w<>, ]+?)\s*(?:with\s+[\w<>, ]+?)?\s*(?:implements\s+[\w<>, ]+?)?\s*\{/gm;
  let m;
  while ((m = re.exec(src))) {
    const open = m.index + m[0].length - 1;
    const end = matchBrace(src, open);
    out.push({ name: m[1], ext: m[2].trim(), body: src.slice(open, end + 1) });
    re.lastIndex = end;
  }
  return out;
}

/** كل ملفات Dart تحت lib (بلا المولّدة). */
export function dartFiles(root) {
  const out = [];
  const walk = (d) => {
    for (const n of readdirSync(d).sort()) {
      const p = join(d, n);
      if (statSync(p).isDirectory()) walk(p);
      else if (n.endsWith('.dart') && !n.endsWith('.g.dart') && !n.endsWith('.freezed.dart')) out.push(p);
    }
  };
  walk(join(root, 'lib'));
  return out;
}

/** فهرس الأصناف: الاسم → {file, ext, body, siblings (أصناف نفس الملف)}. */
export function indexClasses(root) {
  const byName = new Map();
  for (const f of dartFiles(root)) {
    const list = classesOf(readFileSync(f, 'utf8'));
    const file = relative(root, f).replace(/\\/g, '/');
    for (const c of list) if (!byName.has(c.name)) byName.set(c.name, { ...c, file, siblings: list });
  }
  return byName;
}

export const WIDGET_BASE = /^(StatefulWidget|StatelessWidget|ConsumerWidget|ConsumerStatefulWidget|HookWidget)$/;
export const SCREEN_NAME = /(?:Screen|Page|Dialog|Sheet|Editor|View|Wizard|Panel)$/;

/**
 * جسم الشاشة كما يراه المستخدم: الصنف + حالته + أصناف نفس الملف التي يستعملها (بالتعدي)،
 * عدا الشاشات الأخرى (تُعد شاشات مستقلة يُدخل إليها).
 */
export function screenBody(idx, name) {
  const c = idx.get(name);
  if (!c) return null;
  const sib = new Map(c.siblings.map((s) => [s.name, s]));
  const stateOf = (s) => /^State<\s*(\w+)\s*>$/.exec(s.ext)?.[1];
  const take = new Set([name]);
  for (let grew = true; grew; ) {
    grew = false;
    const text = [...take].map((n) => sib.get(n).body).join('\n');
    for (const s of c.siblings) {
      if (take.has(s.name)) continue;
      const owner = stateOf(s);
      const used = new RegExp(`\\b${s.name}\\b`).test(text) && (s.name.startsWith('_') || !SCREEN_NAME.test(s.name));
      if ((owner && take.has(owner)) || (!owner && used)) {
        take.add(s.name);
        grew = true;
      }
    }
  }
  return { file: c.file, text: [...take].map((n) => sib.get(n).body).join('\n') };
}
