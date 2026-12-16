// tool/guide/app_entries.mjs
//
// 🚪 أبواب البرنامج المعروفة وما تفتحه:
//      • أزرار الرئيسية   ← lib/widgets/home_destinations.dart (HomeDest) + main_screen.dart (_HomeItem)
//      • أزرار الأقسام    ← HubTile('العنوان', …, subtitle: '…', permission: …) في ملفات المراكز
//      • أقسام الإعدادات  ← _SettingsSection('القسم', …) وأزرارها _buildActionTile(title:, subtitle:)
//
// المسار (path) قائمة أهداف تُضغط بالترتيب؛ كل هدف «نوع:الاسم الظاهر» يطابق GuideTarget في البرنامج:
//   home:<زر الرئيسية>  tile:<زر قسم>  setsec:<قسم إعدادات>  set:<زر إعداد>  setcard:<بطاقة إعداد>
//   field:<حقل بطاقة المادة>  ui:<زر مسمّى يدوياً>

import { readFileSync } from 'node:fs';
import { join } from 'node:path';

import { calls, literal, named } from './dart_source.mjs';
import { routeTable, targetsOf } from './screen_walk.mjs';

/** ملفات المراكز: كل زر HubTile فيها يُوصل إليه بهذا المسار قبله. */
export const HUBS = [
  { file: 'lib/erp/inventory/inventory_hub_screen.dart', path: ['home:المخزون'], area: 'المخزون' },
  { file: 'lib/erp/sales/sales_hub_screen.dart', path: ['home:المبيعات'], area: 'المبيعات' },
  { file: 'lib/erp/debts/debts_hub_screen.dart', path: ['home:سجل الديون', 'ui:التحصيل والتقارير'], area: 'التحصيل والتقارير' },
  { file: 'lib/accounting/screens/accounting_home_screen.dart', path: ['home:المحاسبة'], area: 'المحاسبة' },
  { file: 'lib/screens/reports_screen.dart', path: ['home:التقارير'], area: 'التقارير' },
  { file: 'lib/erp/control/control_screens.dart', path: ['home:التقارير', 'tile:الرقابة والأدوات المالية'], area: 'الرقابة والأدوات المالية' },
];
const HOME_FILE = 'lib/widgets/home_destinations.dart';
const MAIN_SCREEN = 'lib/screens/main_screen.dart';
const SETTINGS_FILE = 'lib/screens/general_settings_screen.dart';

export function makeReader(root) {
  return (rel) => readFileSync(join(root, rel), 'utf8');
}

/** أزرار الرئيسية: العنوان والوصف والاختصار. */
export function homeTopics(src) {
  const out = [];
  for (const m of src.matchAll(/static const \w+ = HomeDest\(/g)) {
    const args = src.slice(m.index + m[0].length, m.index + m[0].length + 600);
    const title = literal(args);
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

/** أزرار مركز (المخزون، المبيعات…). */
export function hubTopics(hub, src) {
  const out = [];
  for (const { args } of calls(src, 'HubTile')) {
    const title = literal(args);
    if (!title) continue;
    const perm = /permission:\s*AppPermissions\.(\w+)/.exec(args)?.[1] ?? null;
    out.push({ title, area: hub.area, text: named(args, 'subtitle') ?? '', path: [...hub.path, `tile:${title}`], perm });
  }
  return out;
}

/** أقسام الإعدادات وبطاقاتها وأزرارها. */
export function settingsTopics(src) {
  const out = [];
  for (const { args } of calls(src, '_SettingsSection')) {
    const section = literal(args);
    if (!section) continue;
    // الوصف هو النص الثالث (بعد العنوان والأيقونة)
    const desc = literal(args.slice(args.indexOf(',', args.indexOf(',') + 1) + 1)) ?? '';
    const base = ['home:الإعدادات', `setsec:${section}`];
    out.push({ title: `الإعدادات: ${section}`, area: 'الإعدادات', text: desc, path: base });
    for (const c of calls(args, '_buildSettingsCard')) {
      const t = named(c.args, 'title');
      if (t && ![...calls(c.args, '_buildActionTile')].length) {
        out.push({ title: t, area: `الإعدادات ← ${section}`, text: '', path: base, focus: `setcard:${t}` });
      }
    }
    for (const a of calls(args, '_buildActionTile')) {
      const t = named(a.args, 'title');
      if (t) out.push({ title: t, area: `الإعدادات ← ${section}`, text: named(a.args, 'subtitle') ?? '', path: [...base, `set:${t}`] });
    }
  }
  return out;
}

/** الأزرار المعروفة بشروحها (من الكود). */
export function baseTopics(read) {
  return [...homeTopics(read(HOME_FILE)), ...HUBS.flatMap((h) => hubTopics(h, read(h.file))), ...settingsTopics(read(SETTINGS_FILE))];
}

/** من أين يبدأ المشي داخل الشاشات: كل زر معروف والشاشات التي يفتحها. */
export function seeds(idx, read) {
  const routes = routeTable(read('lib/main.dart'));
  const out = [];
  const homeSrc = read(HOME_FILE);
  const titles = new Map([...homeSrc.matchAll(/static const (\w+) = HomeDest\(\s*'([^']+)'/g)].map((m) => [m[1], m[2]]));
  const main = read(MAIN_SCREEN);
  for (const { args } of calls(main, '_HomeItem')) {
    const title = titles.get(/^\s*HomeDests\.(\w+)/.exec(args)?.[1]);
    if (title) out.push({ title, area: title, path: [`home:${title}`], classes: targetsOf(idx, routes, args, main) });
  }
  for (const hub of HUBS) {
    const src = read(hub.file);
    for (const { args } of calls(src, 'HubTile')) {
      const title = literal(args);
      if (title) out.push({ title, area: `${hub.area} ← ${title}`, path: [...hub.path, `tile:${title}`], classes: targetsOf(idx, routes, args, src) });
    }
  }
  const set = read(SETTINGS_FILE);
  for (const { args } of calls(set, '_SettingsSection')) {
    const section = literal(args);
    if (!section) continue;
    const base = ['home:الإعدادات', `setsec:${section}`];
    // مفاتيح القسم وخياراته تظهر فيه مباشرة
    out.push({ title: `الإعدادات: ${section}`, area: `الإعدادات ← ${section}`, path: base, classes: [], inline: args });
    for (const a of calls(args, '_buildActionTile')) {
      const t = named(a.args, 'title');
      if (t) out.push({ title: t, area: `الإعدادات ← ${t}`, path: [...base, `set:${t}`], classes: targetsOf(idx, routes, a.args, set) });
    }
  }
  for (const s of out) s.key = s.path.join('>');
  return out;
}
