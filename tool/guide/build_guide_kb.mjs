// tool/guide/build_guide_kb.mjs
//
// 📘 يبني خريطة معرفة «مساعد الناصر» من كود البرنامج نفسه، فتبقى مطابقة له كلما تغيّر:
//      1) الأزرار المعروفة وشروحها المختصرة            ← app_entries.mjs
//      2) ما داخل كل شاشة تفتحها (حقول، تبويبات، مفاتيح…) ← screen_walk.mjs
//      3) الشروح المكتوبة يدوياً (معنى الحقول وطريقة العمل) ← assets/guide/guide_topics.json
//    ويكتب نسختين متطابقتين: للبرنامج (assets/guide/guide_kb.json) وللخادم (src/guide_kb.js).
//
// التشغيل:   node tool/guide/build_guide_kb.mjs          (يكتب الملفين)
//            node tool/guide/build_guide_kb.mjs --check  (يفشل إن كان أحدهما قديماً — للتجارب)

import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { baseTopics, makeReader, seeds } from './app_entries.mjs';
import { indexClasses } from './dart_source.mjs';
import { deepTopics } from './screen_walk.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const OUT = join(ROOT, 'assets', 'guide', 'guide_kb.json');
// نسخة الخادم: النموذج يختار موضوعاً منها فقط
const OUT_SERVER = join(ROOT, 'cloud', 'sales_agent', 'src', 'guide_kb.js');
const MANUAL = join(ROOT, 'assets', 'guide', 'guide_topics.json');
const ITEM_CARD = 'lib/inventory/item_card_editor_screen.dart';
const MAX_TEXT = 900; // الشرح المستخرج من الكود
const MAX_MANUAL = 1400; // الشرح المكتوب يدوياً

const hash = (s, n) => createHash('sha1').update(s).digest('hex').slice(0, n);
const clip = (t, n = MAX_TEXT) => (t.length > n ? t.slice(0, n - 1).trimEnd() + '…' : t);
const pathKey = (t) => [...t.path, ...(t.steps ?? []).map((s) => `step:${s}`)].join('>');

/** رقم ثابت للموضوع: الزر بمساره، والعنصر داخل شاشة بمساره وخطواته واسمه. */
export function topicId(t) {
  const parts = t.auto || t.steps?.length ? [pathKey(t), `el:${t.title}`, t.focus ?? ''] : [...t.path, t.focus ?? ''];
  return 'k' + hash(parts.join('>'), 7);
}

/** حقول بطاقة المادة التي عليها إطار: _field('العنوان' …) أو guideId: '…'. */
function cardFieldTargets(read) {
  const card = read(ITEM_CARD);
  return new Set([
    ...[...card.matchAll(/_field\(\s*'([^'$]+)'/g)].map((m) => `field:${m[1]}`),
    ...[...card.matchAll(/guideId:\s*'([^'$]+)'/g)].map((m) => m[1]),
  ]);
}

/** الأزرار + ما داخل شاشاتها (ملخص كل شاشة يُلحق بشرح الزر الذي يفتحها). */
function autoTopics(read, fieldTargets, names) {
  const base = baseTopics(read);
  const idx = indexClasses(ROOT);
  const deep = deepTopics(idx, seeds(idx, read), {
    names,
    focusFor: (e, ctx) =>
      ctx.steps.length === 0 && ctx.path.at(-1) === 'home:إدخال بضاعة' && fieldTargets.has(`field:${e.title}`) ? `field:${e.title}` : null,
  });
  for (const t of base) {
    const more = deep.extra.get(t.path.join('>'));
    if (more && !t.focus) t.text = clip([t.text, more].filter(Boolean).join(' — '));
  }
  const baseKeys = new Set(base.map((t) => `${t.path.join('>')}|${t.title}`));
  const inner = deep.topics.filter((t) => !(t.steps.length === 0 && baseKeys.has(`${t.path.join('>')}|${t.title}`)));
  if (process.env.GUIDE_DEBUG) console.log('شاشات بلا اسم معروف:', deep.unnamed.join(' '));
  return [...base, ...inner.map((t) => ({ ...t, text: clip(t.text) }))];
}

/** أخطاء الشروح اليدوية: أهداف غير موجودة في الكود، شروح قصيرة، أسماء أهداف خاطئة. */
export function manualProblems(manual, known) {
  const problems = [];
  const ui = new Set(manual.uiTargets ?? []);
  const check = (target, where) => {
    if (!known.has(target) && !ui.has(target)) problems.push(`${where}: الهدف «${target}» غير موجود في الكود`);
  };
  for (const t of manual.topics) {
    for (const p of t.path) check(p, t.title);
    if (t.focus) check(t.focus, t.title);
    if (!t.text || t.text.length < 20) problems.push(`${t.title}: الشرح قصير`);
    if (t.text?.length > MAX_MANUAL) problems.push(`${t.title}: الشرح أطول من ${MAX_MANUAL} حرف`);
  }
  for (const u of ui) if (!u.startsWith('ui:')) problems.push(`uiTargets: «${u}» يجب أن يبدأ بـ ui:`);
  return problems;
}

/**
 * يجمع التلقائي واليدوي: الشرح اليدوي يكمّل شرح زره التلقائي، ويحل محل عنصر الشاشة الذي يشرحه
 * (نفس المسار والعنوان أو نفس الحقل)، ولا يتكرر موضوعان بنفس الرقم.
 */
export function mergeTopics(auto, manualTopics) {
  // covers: عناوين عناصر الشاشة التي يغني عنها الشرح اليدوي (في نفس مساره وخطواته)
  const shadow = new Set(
    manualTopics.flatMap((t) => [
      `${pathKey(t)}|${t.title}`,
      ...(t.covers ?? []).map((c) => `${pathKey(t)}|${c}`),
      t.focus ? `${t.path.join('>')}|${t.focus}` : '',
    ]),
  );
  const topics = [];
  const byId = new Map();
  const put = (t) => {
    const topic = {
      id: t.id,
      title: t.title,
      area: t.area ?? '',
      text: t.text ?? '',
      keys: t.keys ?? [],
      path: t.path,
      ...(t.steps?.length ? { steps: t.steps } : {}),
      ...(t.focus ? { focus: t.focus } : {}),
      ...(t.perm ? { perm: t.perm } : {}),
    };
    byId.set(t.id, topic);
    topics.push(topic);
  };
  for (const t of auto) {
    if (t.auto === 'el' && (shadow.has(`${pathKey(t)}|${t.title}`) || (t.focus && shadow.has(`${t.path.join('>')}|${t.focus}`)))) continue;
    const id = topicId(t);
    if (!byId.has(id)) put({ ...t, id }); // نفس الزر من مكانين: يبقى الأول
  }
  const manualIds = new Set();
  for (const t of manualTopics) {
    let id = t.id ?? topicId(t);
    // شرحان يدويان لنفس الزر أو الحقل (الكمية الافتتاحية ومصاريف الشحن): لكلٍّ رقمه
    if (manualIds.has(id)) id = 'k' + hash([pathKey(t), t.title, t.focus ?? ''].join('>'), 7);
    if (manualIds.has(id)) throw new Error(`شرحان يدويان بنفس الرقم: ${t.title}`);
    manualIds.add(id);
    const prev = byId.get(id);
    if (prev) Object.assign(prev, { ...t, id, text: [prev.text, t.text].filter(Boolean).join(' ') });
    else put({ ...t, id });
  }
  return topics;
}

export function build(root = ROOT) {
  const read = makeReader(root);
  const manual = JSON.parse(readFileSync(MANUAL, 'utf8'));
  const fieldTargets = cardFieldTargets(read);
  const { _about, ...names } = manual.screenNames ?? {};
  const auto = autoTopics(read, fieldTargets, names);
  const known = new Set([...fieldTargets, ...auto.flatMap((t) => [...t.path, ...(t.focus ? [t.focus] : [])])]);
  const problems = manualProblems(manual, known);
  if (problems.length) throw new Error('خريطة المساعد فيها أخطاء:\n' + problems.join('\n'));
  const body = { topics: mergeTopics(auto, manual.topics), uiTargets: [...(manual.uiTargets ?? [])].sort() };
  return { v: hash(JSON.stringify(body), 10), ...body };
}

export function serverModule(kb) {
  return (
    '// ⚠️ مولَّد آلياً من tool/guide/build_guide_kb.mjs — لا تعدّله بيدك.\n' +
    '// خريطة «مساعد الناصر»: نفس assets/guide/guide_kb.json في البرنامج.\n' +
    `export default ${JSON.stringify(kb)};\n`
  );
}

function main() {
  const kb = build();
  const files = [
    [OUT, JSON.stringify(kb) + '\n'],
    [OUT_SERVER, serverModule(kb)],
  ];
  if (process.argv.includes('--check')) {
    for (const [f, text] of files) {
      let old = '';
      try {
        old = readFileSync(f, 'utf8');
      } catch {}
      if (old.replace(/\r\n/g, '\n') !== text) {
        console.error(`${f} قديم: شغّل node tool/guide/build_guide_kb.mjs`);
        process.exit(1);
      }
    }
    console.log(`guide kb up to date: ${kb.topics.length} topics, v=${kb.v}`);
    return;
  }
  for (const [f, text] of files) writeFileSync(f, text);
  console.log(`wrote guide kb: ${kb.topics.length} topics, v=${kb.v}`);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) main();
