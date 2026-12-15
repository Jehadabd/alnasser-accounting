// tool/guide/build_guide_kb.mjs
//
// 📘 يبني خريطة معرفة «مساعد الناصر» (assets/guide/guide_kb.json) من كود البرنامج نفسه،
//    فتبقى الأزرار وأسماؤها وشروحها المختصرة مطابقة للبرنامج كلما تغيّر:
//      • أزرار الرئيسية   ← lib/widgets/home_destinations.dart (HomeDest)
//      • أزرار الأقسام    ← HubTile('العنوان', …, subtitle: '…', permission: …) في ملفات المراكز
//      • أقسام الإعدادات  ← _SettingsSection('القسم', …) وأزرارها _buildActionTile(title:, subtitle:)
//    ثم يضيف الشروح المكتوبة يدوياً (assets/guide/guide_topics.json): معنى الحقول وطريقة العمل.
//
// التشغيل:   node tool/guide/build_guide_kb.mjs          (يكتب الملف)
//            node tool/guide/build_guide_kb.mjs --check  (يفشل إن كان الملف قديماً — للتجارب)
//
// المسار (path) قائمة أهداف تُضغط بالترتيب؛ كل هدف معرّف «نوع:الاسم الظاهر»:
//   home:<زر الرئيسية>  tile:<زر قسم>  setsec:<قسم إعدادات>  set:<زر إعداد>  setcard:<بطاقة إعداد>
//   field:<حقل بطاقة المادة>  ui:<زر مسمّى يدوياً>
// focus: هدف يُؤشَّر عليه في النهاية دون ضغطه (حقل أو بطاقة).

import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const OUT = join(ROOT, 'assets', 'guide', 'guide_kb.json');
// نسخة الخادم (الموظف الذكي يقرأ الخريطة نفسها ليختار النموذجُ موضوعاً منها فقط)
const OUT_SERVER = join(ROOT, 'cloud', 'sales_agent', 'src', 'guide_kb.js');
const MANUAL = join(ROOT, 'assets', 'guide', 'guide_topics.json');

/** ملفات المراكز: كل زر HubTile فيها يُصل إليه بهذا المسار قبله. */
export const HUBS = [
  { file: 'lib/erp/inventory/inventory_hub_screen.dart', path: ['home:المخزون'], area: 'المخزون' },
  { file: 'lib/erp/sales/sales_hub_screen.dart', path: ['home:المبيعات'], area: 'المبيعات' },
  { file: 'lib/erp/debts/debts_hub_screen.dart', path: ['home:سجل الديون', 'ui:التحصيل والتقارير'], area: 'التحصيل والتقارير' },
  { file: 'lib/accounting/screens/accounting_home_screen.dart', path: ['home:المحاسبة'], area: 'المحاسبة' },
  { file: 'lib/screens/reports_screen.dart', path: ['home:التقارير'], area: 'التقارير' },
  { file: 'lib/erp/control/control_screens.dart', path: ['home:التقارير', 'tile:الرقابة والأدوات المالية'], area: 'الرقابة والأدوات المالية' },
];
const HOME_FILE = 'lib/widgets/home_destinations.dart';
const SETTINGS_FILE = 'lib/screens/general_settings_screen.dart';

const read = (rel) => readFileSync(join(ROOT, rel), 'utf8');

/** نص الاستدعاء من «(» حتى قوسه المقابل، مع تجاهل ما داخل النصوص. */
export function callArgs(src, openIdx) {
  let depth = 0;
  let q = null;
  for (let i = openIdx; i < src.length; i++) {
    const c = src[i];
    if (q) {
      if (c === '\\') i++;
      else if (c === q) q = null;
      continue;
    }
    if (c === "'" || c === '"') q = c;
    else if (c === '(' || c === '[' || c === '{') depth++;
    else if (c === ')' || c === ']' || c === '}') {
      depth--;
      if (depth === 0) return src.slice(openIdx + 1, i);
    }
  }
  return null;
}

/** نص Dart حرفي (أو عدة نصوص متجاورة) يبدأ عند idx؛ null إن لم يكن حرفياً أو فيه $ (متغيّر). */
export function literalAt(s, idx = 0) {
  const re = /\s*'((?:[^'\\]|\\.)*)'/y;
  let out = '';
  let pos = idx;
  let n = 0;
  for (;;) {
    re.lastIndex = pos;
    const m = re.exec(s);
    if (!m) break;
    out += m[1];
    pos = re.lastIndex;
    n++;
  }
  if (!n || out.includes('$')) return null;
  return out.replace(/\\'/g, "'").replace(/\\n/g, ' ').trim();
}

function named(args, name) {
  const m = new RegExp(`(?:^|[,(\\s])${name}:`).exec(args);
  return m ? literalAt(args, m.index + m[0].length) : null;
}

function* calls(src, name) {
  const re = new RegExp(`(?<![\\w.])${name}\\(`, 'g');
  let m;
  while ((m = re.exec(src))) {
    const args = callArgs(src, m.index + m[0].length - 1);
    if (args != null) yield { args, at: m.index };
  }
}

const idOf = (path, focus) => 'k' + createHash('sha1').update([...path, focus ?? ''].join('>')).digest('hex').slice(0, 7);

export function homeTopics(src = read(HOME_FILE)) {
  const out = [];
  const re = /static const (\w+) = HomeDest\(/g;
  let m;
  while ((m = re.exec(src))) {
    const args = callArgs(src, m.index + m[0].length - 1);
    const title = literalAt(args);
    if (!title) continue;
    const sub = named(args, 'subtitle');
    const key = named(args, 'shortcut');
    out.push({
      title,
      area: 'الرئيسية',
      text: [sub, key ? `اختصاره من لوحة المفاتيح ${key}.` : null].filter(Boolean).join('. '),
      path: [`home:${title}`],
    });
  }
  return out;
}

export function hubTopics(hub, src = read(hub.file)) {
  const out = [];
  for (const { args } of calls(src, 'HubTile')) {
    const title = literalAt(args);
    if (!title) continue;
    const perm = /permission:\s*AppPermissions\.(\w+)/.exec(args)?.[1] ?? null;
    out.push({ title, area: hub.area, text: named(args, 'subtitle') ?? '', path: [...hub.path, `tile:${title}`], perm });
  }
  return out;
}

export function settingsTopics(src = read(SETTINGS_FILE)) {
  const out = [];
  for (const { args } of calls(src, '_SettingsSection')) {
    const section = literalAt(args);
    if (!section) continue;
    // الوصف هو النص الثالث (بعد العنوان والأيقونة)
    const rest = args.slice(args.indexOf(',', args.indexOf(',') + 1) + 1);
    const desc = literalAt(rest) ?? '';
    const base = ['home:الإعدادات', `setsec:${section}`];
    out.push({ title: `الإعدادات: ${section}`, area: 'الإعدادات', text: desc, path: base });
    for (const c of calls(args, '_buildSettingsCard')) {
      const t = named(c.args, 'title');
      if (!t) continue;
      const inner = [...calls(c.args, '_buildActionTile')];
      if (!inner.length) out.push({ title: t, area: `الإعدادات ← ${section}`, text: '', path: base, focus: `setcard:${t}` });
    }
    for (const a of calls(args, '_buildActionTile')) {
      const t = named(a.args, 'title');
      if (!t) continue;
      out.push({ title: t, area: `الإعدادات ← ${section}`, text: named(a.args, 'subtitle') ?? '', path: [...base, `set:${t}`] });
    }
  }
  return out;
}

/** كل أسماء الأهداف التي يضعها الكود فعلاً (للتحقق من الشروح اليدوية). */
export function knownTargets(auto) {
  const s = new Set();
  for (const t of auto) {
    for (const p of t.path) s.add(p);
    if (t.focus) s.add(t.focus);
  }
  return s;
}

export function build() {
  const auto = [...homeTopics(), ...HUBS.flatMap((h) => hubTopics(h)), ...settingsTopics()];
  const manual = JSON.parse(readFileSync(MANUAL, 'utf8'));
  // حقول بطاقة المادة: _field('العنوان' …) هدفها field:العنوان، أو guideId: '…' الثابت إن كان العنوان متغيّراً
  const card = read('lib/inventory/item_card_editor_screen.dart');
  const fieldLabels = new Set([
    ...[...card.matchAll(/_field\(\s*'([^'$]+)'/g)].map((m) => `field:${m[1]}`),
    ...[...card.matchAll(/guideId:\s*'([^'$]+)'/g)].map((m) => m[1]),
  ]);
  const known = knownTargets(auto);
  const uiTargets = new Set(manual.uiTargets ?? []);
  const problems = [];
  const check = (target, where) => {
    if (known.has(target) || fieldLabels.has(target) || uiTargets.has(target)) return;
    problems.push(`${where}: الهدف «${target}» غير موجود في الكود`);
  };

  const topics = [];
  const seen = new Map();
  const manualIds = new Set();
  const add = (t, manualTopic = false) => {
    let id = t.id ?? idOf(t.path, t.focus);
    // شرحان يدويان لنفس الزر أو الحقل (الكمية الافتتاحية ومصاريف الشحن): لكلٍّ رقمه
    if (manualTopic && manualIds.has(id)) id = idOf([...t.path, t.title], t.focus);
    const prev = seen.get(id);
    if (prev) {
      if (!manualTopic) return; // نفس الزر من مركزين: يبقى الأول
      if (manualIds.has(id)) throw new Error(`شرحان يدويان بنفس الرقم: ${t.title}`);
      // الشرح اليدوي يكمّل شرح الزر التلقائي (العنوان والكلمات من اليدوي)
      Object.assign(prev, { ...t, id, text: [prev.text, t.text].filter(Boolean).join(' ') });
      manualIds.add(id);
      return;
    }
    if (manualTopic) manualIds.add(id);
    const topic = {
      id,
      title: t.title,
      area: t.area ?? '',
      text: t.text ?? '',
      keys: t.keys ?? [],
      path: t.path,
      ...(t.focus ? { focus: t.focus } : {}),
      ...(t.perm ? { perm: t.perm } : {}),
    };
    seen.set(id, topic);
    topics.push(topic);
  };
  for (const t of auto) add(t);
  for (const t of manual.topics) {
    for (const p of t.path) check(p, t.title);
    if (t.focus) check(t.focus, t.title);
    if (!t.text || t.text.length < 20) problems.push(`${t.title}: الشرح قصير`);
    add(t, true);
  }
  for (const u of uiTargets) if (!u.startsWith('ui:')) problems.push(`uiTargets: «${u}» يجب أن يبدأ بـ ui:`);
  if (problems.length) throw new Error('خريطة المساعد فيها أخطاء:\n' + problems.join('\n'));

  const body = { topics, uiTargets: [...uiTargets].sort() };
  const v = createHash('sha1').update(JSON.stringify(body)).digest('hex').slice(0, 10);
  return { v, ...body };
}

export function serverModule(kb) {
  return (
    '// ⚠️ مولَّد آلياً من tool/guide/build_guide_kb.mjs — لا تعدّله بيدك.\n' +
    '// خريطة «مساعد الناصر»: نفس assets/guide/guide_kb.json في البرنامج.\n' +
    `export default ${JSON.stringify(kb)};\n`
  );
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const kb = build();
  const files = [
    [OUT, JSON.stringify(kb, null, 1) + '\n'],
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
  } else {
    for (const [f, text] of files) writeFileSync(f, text);
    console.log(`wrote guide kb: ${kb.topics.length} topics, v=${kb.v}`);
  }
}
