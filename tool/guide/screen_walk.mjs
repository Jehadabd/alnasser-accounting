// tool/guide/screen_walk.mjs
//
// 🚶 يمشي من كل زر معروف (الرئيسية، الأقسام، الإعدادات) إلى الشاشة التي يفتحها، ثم إلى ما يُفتح
//    من داخلها (عرضاً أولاً، فيأخذ كل شاشة أقصر طريق إليها)، ويكتب لكل حقل وزر وخيار فيها شرحاً
//    بطريقه: المسار الذي يُضغط آلياً (path) + الخطوات بعده بالكلمات (steps).

import { SCREEN_NAME, WIDGET_BASE, matchBrace, screenBody } from './dart_source.mjs';
import { KIND_TEXT, callerLabel, elementsOf, screenTitle } from './ui_text.mjs';

/** جدول الطرق المسمّاة في main.dart: '/pos' → POSScreen. */
export function routeTable(mainSrc) {
  const out = new Map();
  const re = /'(\/[\w/]*)':\s*\([^)]*\)\s*=>/g;
  let m;
  while ((m = re.exec(mainSrc))) {
    const win = mainSrc.slice(re.lastIndex, re.lastIndex + 400);
    const end = win.search(/\n\s*'\/[\w/]*':/);
    const names = [...(end < 0 ? win : win.slice(0, end)).matchAll(/\b([A-Z]\w*(?:Screen|Page))\s*\(/g)].map((x) => x[1]);
    if (names.length) out.set(m[1], names.at(-1));
  }
  return out;
}

/** إطارات الصفحات المشتركة: ليست شاشات بل شكل كل شاشة. */
const LAYOUT = new Set(['ErpPage', 'ErpDialog', 'SettingsScaffold']);

/** الشاشات (ويدجت معروفة) التي تُبنى داخل النص، بترتيب ظهورها. */
export function screensCalled(idx, text, self = '') {
  const out = [];
  for (const m of text.matchAll(/\b([A-Z]\w*)\s*\(/g)) {
    const n = m[1];
    if (n === self || out.includes(n) || LAYOUT.has(n) || !SCREEN_NAME.test(n)) continue;
    const c = idx.get(n);
    if (c && WIDGET_BASE.test(c.ext)) out.push(n);
  }
  return out;
}

/** جسم دالة خاصة في نفس الملف: void _openX() {…}. */
function methodBody(fileSrc, name) {
  const def = new RegExp(String.raw`(?:^|\n)\s*(?:static\s+)?(?:Future<[^>]*>|void|Widget|bool|dynamic)?\s*${name}\s*\([^)]*\)\s*(?:async\s*)?\{`).exec(fileSrc);
  if (!def) return null;
  const open = def.index + def[0].length - 1;
  return fileSrc.slice(open, matchBrace(fileSrc, open) + 1);
}

/** الشاشات التي يفتحها تعبير onTap: أصناف مباشرة، طرق مسمّاة، أو دالة خاصة (مستوى واحد). */
export function targetsOf(idx, routes, expr, fileSrc = null) {
  const out = new Set(screensCalled(idx, expr));
  for (const m of expr.matchAll(/pushNamed\([^,]*,\s*'(\/[\w/]*)'/g)) if (routes.has(m[1])) out.add(routes.get(m[1]));
  if (fileSrc) {
    for (const m of expr.matchAll(/\b(_[a-zA-Z]\w*)\b(?!\s*:)/g)) {
      const body = methodBody(fileSrc, m[1]);
      if (body) for (const c of targetsOf(idx, routes, body)) out.add(c);
    }
  }
  return [...out];
}

/** «أ ← ب ← ب» ← «أ ← ب». */
const chain = (parts) => parts.filter((p, i) => p && p !== parts[i - 1]).join(' ← ');

/** يحوّل عناصر شاشة إلى شروح، ويعيد ملخصها (الشروح الطويلة + ما فيها) لشرح الشاشة نفسها. */
function screenTopics(text, ctx, emit, focusFor) {
  const { els, notes } = elementsOf(text);
  const byTitle = new Map();
  for (const e of els) {
    if (ctx.skip.has(e.title)) continue;
    const p = byTitle.get(e.title);
    if (!p) byTitle.set(e.title, { ...e });
    else if (!p.help && e.help) p.help = e.help;
  }
  for (const e of byTitle.values()) {
    const focus = focusFor(e, ctx);
    emit({
      title: e.title,
      area: ctx.area,
      text: [e.help, `${KIND_TEXT[e.kind] ?? 'بند'} في «${ctx.where}».`].filter(Boolean).join(' '),
      path: ctx.path,
      steps: ctx.steps,
      ...(focus ? { focus } : {}),
      auto: 'el',
    });
  }
  const inside = [...byTitle.keys()].slice(0, 25).join('، ');
  return [notes.slice(0, 4).join(' '), inside ? `فيها: ${inside}.` : ''].filter(Boolean).join(' ');
}

/**
 * seeds: [{title, area, path, key, classes, inline?}] — inline: نص يُقرأ مباشرة (أقسام الإعدادات).
 * يعيد {topics: شروح جديدة، extra: Map(key الزر → ملخص يُلحق بشرحه)}.
 */
export function deepTopics(idx, seeds, { maxDepth = 4, focusFor = () => null, names = {} } = {}) {
  const topics = [];
  const unnamed = new Set();
  const extra = new Map();
  const emitted = new Set();
  const visited = new Set();
  const emit = (t) => {
    const k = [...t.path, '|', ...t.steps, '|', t.title].join('>');
    if (emitted.has(k)) return;
    emitted.add(k);
    topics.push(t);
  };
  const addExtra = (key, s) => s && extra.set(key, [extra.get(key), s].filter(Boolean).join(' '));

  let level = [...seeds]
    .sort((a, b) => a.path.length - b.path.length)
    .flatMap((s) => [
      ...(s.inline != null ? [{ seed: s, inline: s.inline, steps: [], depth: 0 }] : []),
      ...(s.classes ?? []).map((cls) => ({ seed: s, cls, steps: [], depth: 0, parentText: '' })),
    ]);
  while (level.length) {
    const next = [];
    for (const n of level) {
      const { seed } = n;
      if (n.inline != null) {
        const ctx = { area: seed.area, where: seed.area, path: seed.path, steps: [], skip: new Set([seed.title]) };
        addExtra(seed.key, screenTopics(n.inline, ctx, emit, focusFor));
        continue;
      }
      if (visited.has(n.cls)) continue;
      visited.add(n.cls);
      const body = screenBody(idx, n.cls);
      if (!body) continue;
      let steps = n.steps;
      let title = n.parentTitle ?? seed.title;
      // اسم فارغ = جزء من الشاشة التي تحتويه (السلة في الكاشير، لوحة المجاميع في الفاتورة)
      const embedded = names[n.cls] === '';
      if (n.depth > 0 && !embedded) {
        // اسم مكتوب يدوياً (شاشة عنوانها متغيّر مثل اسم العميل) ثم عنوانها ثم اسم الزر الذي يفتحها
        const own = names[n.cls] ?? screenTitle(body.text, { dialog: /(?:Dialog|Sheet)$/.test(n.cls) });
        const button = names[n.cls] ?? callerLabel(n.parentText, n.cls);
        title = own ?? button;
        if (!title) {
          unnamed.add(n.cls); // لا نعرف ما يضغطه المستخدم للوصول إليها: لا نخترع
          continue;
        }
        // عنوان الشاشة نفسها أوثق من أقرب نص حول كود فتحها
        const label = own ?? button;
        steps = n.steps.at(-1) === label ? n.steps : [...n.steps, label];
      }
      const area = chain([seed.area, ...steps]);
      const ctx = { area, where: steps.length ? title : seed.area, path: seed.path, steps, skip: new Set([seed.title, title, ...steps]) };
      const summary = screenTopics(body.text, ctx, emit, focusFor);
      if (n.depth === 0 || (embedded && !steps.length)) addExtra(seed.key, summary);
      else if (embedded) { /* ملخصها جزء من الشاشة الأم */ }
      else emit({ title, area: chain([seed.area, ...n.steps]), text: summary || `شاشة تُفتح من «${steps.at(-1)}».`, path: seed.path, steps, auto: 'screen' });
      if (n.depth < maxDepth) {
        for (const cls of screensCalled(idx, body.text, n.cls)) next.push({ seed, cls, steps, depth: n.depth + 1, parentText: body.text, parentTitle: title });
      }
    }
    level = next;
  }
  return { topics, extra, unnamed: [...unnamed].sort() };
}
