// tool/guide/ui_text.mjs
//
// 👁️ ما يراه المستخدم في شاشة من كودها: الحقول، التبويبات، المفاتيح وشروحها، الأزرار،
//    عناصر القوائم، الأقسام، والشروح الطويلة؛ وعنوان الشاشة واسم الزر الذي يفتحها.

import { callArgs, literal } from './dart_source.mjs';

const AR = /[؀-ۿ]/;

/** كلمات عامة لا تستحق شرحاً وحدها (أزرار الحوارات المعتادة). */
const GENERIC = new Set(
  (
    'حفظ إلغاء الغاء إغلاق اغلاق نعم لا موافق تم رجوع بحث تحديث حذف تعديل إضافة اضافة طباعة متابعة التالي السابق ' +
    'فهمت تأكيد إعادة اعادة نسخ مشاركة عرض الكل المزيد خروج فتح تصدير تطبيق اختر ابحث إنهاء انهاء تراجع مسح تفاصيل ' +
    'ملاحظة ملاحظات الاسم التاريخ المبلغ الكمية السعر من إلى الى حفظ التعديلات تجاهل استمرار إعادة المحاولة اعادة المحاولة'
  ).split(/\s+/),
);

/** نص يصلح عنواناً لشرح: عربي، ليس عاماً ولا رسالة حالة (تحميل، خطأ…). */
export function usable(t) {
  if (!t || !AR.test(t)) return false;
  const s = t.replace(/[.…:؟?!،]+$/g, '').trim();
  if (s.length < 3 || s.length > 220) return false;
  if (GENERIC.has(s)) return false;
  if (/^(جار[ٍي]?|جاري|يتم|تم |لا توجد|لا يوجد|حدث خطأ|خطأ|فشل|تعذّ?ر)/.test(s)) return false;
  if (/(…|\.\.\.)$/.test(t)) return false;
  return true;
}

/** عنوان صالح للشاشة: لا سؤال تأكيد ولا رسالة حالة (يقبل الأسماء اللاتينية مثل Google Drive). */
const titleOk = (t) => (usable(t) || (/^[A-Za-z][\w .-]{2,40}$/.test(t ?? '') && !GENERIC.has(t))) && !/[؟?]$/.test(t) && !/^(\d+[.)]|[①-⑩]|لا )/.test(t) && t.length <= 70;

export const KIND_TEXT = {
  switch: 'خيار تشغيل/إيقاف',
  field: 'حقل',
  tab: 'تبويب',
  button: 'زر',
  menu: 'خيار في قائمة',
  section: 'قسم',
  item: 'بند',
};

/** يقرأ النص الحرفي بعد تطابق تعبير ينتهي قبل علامة النص. */
const after = (text, m) => literal(text, m.index + m[0].length);

const STRING_START = String.raw`(?=['"])`;

/** title + subtitle (ListTile، SwitchListTile، البطاقات…): بند أو مفتاح بشرحه. */
function titledItems(text, push) {
  const re = new RegExp(String.raw`\btitle:\s*(?:const\s+)?(?:Text\(\s*)?` + STRING_START, 'g');
  let m;
  while ((m = re.exec(text))) {
    const title = after(text, m);
    if (!title) continue;
    const win = text.slice(m.index, m.index + 700);
    const sm = new RegExp(String.raw`\bsubtitle:\s*(?:const\s+)?(?:Text\(\s*)?` + STRING_START).exec(win);
    const before = text.slice(Math.max(0, m.index - 160), m.index);
    if (/AlertDialog\(\s*$|Dialog\([^()]*$/.test(before)) continue; // عنوان حوار تأكيد
    const kind = /(Switch|Checkbox)ListTile\(|Switch|Checkbox/.test(before) ? 'switch' : 'item';
    push(kind, title, sm ? after(win, sm) : '');
  }
}

/** labelText/label/tooltip/Tab… + hintText وhelperText تشرح الحقل الذي قبلها. */
function namedLabels(text, push, els) {
  const rules = [
    [String.raw`\blabelText:\s*`, 'field'],
    [String.raw`\blabel:\s*(?:const\s+)?(?:Text\(\s*)?`, 'field'],
    [String.raw`\btooltip:\s*`, 'button'],
    [String.raw`\bmessage:\s*`, 'button'],
    [String.raw`\bTab\(\s*text:\s*`, 'tab'],
    [String.raw`\bTab\(\s*(?:icon:[^,]*,\s*)?child:\s*(?:const\s+)?Text\(\s*`, 'tab'],
    [String.raw`\b(?:hintText|helperText):\s*`, 'hint'],
  ];
  for (const [src, kind] of rules) {
    const re = new RegExp(src + STRING_START, 'g');
    let m;
    while ((m = re.exec(text))) {
      const t = after(text, m);
      if (!t) continue;
      if (kind !== 'hint') {
        push(kind, t);
        continue;
      }
      const prev = els.findLast((e) => e.kind === 'field');
      if (prev && !prev.help && t.length > 8 && usable(t)) prev.help = t;
    }
  }
}

/** عناصر القوائم والأزرار التي نصها Text داخلها: PopupMenuItem(child: Text('…'))، TextButton(child: Text('…')). */
function menuAndButtons(text, push) {
  const re = /\b(PopupMenuItem|CheckedPopupMenuItem|MenuItemButton|DropdownMenuItem|ElevatedButton|FilledButton|OutlinedButton|TextButton)(?:\.icon|\.tonal)?(?:<[^>(]*>)?\(/g;
  let m;
  while ((m = re.exec(text))) {
    const args = callArgs(text, m.index + m[0].length - 1);
    if (!args) continue;
    const tm = new RegExp(String.raw`\bText\(\s*` + STRING_START).exec(args);
    if (!tm) continue;
    const t = after(args, tm);
    const kind = /Menu/.test(m[1]) ? 'menu' : 'button';
    push(kind, t, '');
  }
}

/** دوال البناء الخاصة بالبرنامج: _field('الكلفة', …)، _section('…')، ChoiceTile('…')… */
function helperCalls(text, push) {
  const SUFFIX = 'Field|field|Input|input|Tile|tile|Section|section|Switch|switch|Check|check|Toggle|toggle|Chip|chip|Title|title|Header|header|Label|label|Group|group|Option|option|Card|card|Row|row';
  // النص أول وسيط، أو ثانيه بعد متحكم الحقل: _field(_tax, 'الرقم الضريبي', …)
  const re = new RegExp(String.raw`(?<![\w.])(_?(?:[A-Za-z]\w*?)?(${SUFFIX}))\(\s*(?:[a-z_]\w*(?:\.\w+)*\s*,\s*)?(?:const\s+)?` + STRING_START, 'g');
  const SKIP = /^(HubTile|HubSection|Text|Tab|ListTile|SwitchListTile|CheckboxListTile|RadioListTile|ExpansionTile|InputChip|ActionChip|FilterChip|ChoiceChip|Chip|DataRow|TableRow|Row)$/;
  const HELP = new RegExp(String.raw`\b(?:subtitle|hint|help|helper|description|desc|note|tip):\s*(?:const\s+)?(?:Text\(\s*)?` + STRING_START);
  let m;
  while ((m = re.exec(text))) {
    if (SKIP.test(m[1])) continue;
    const t = after(text, m);
    if (!t) continue;
    const args = text.slice(m.index + m[0].length, m.index + m[0].length + 500);
    const hm = HELP.exec(args);
    const s = m[2].toLowerCase();
    const kind = /section|title|header|group|label/.test(s) ? 'section' : /switch|check|toggle/.test(s) ? 'switch' : /field|input/.test(s) ? 'field' : 'item';
    push(kind, t, hm ? after(args, hm) : '');
  }
}

/** الشروح الطويلة في الشاشة (جمل كاملة داخل Text): تصف الشاشة نفسها. */
function notesOf(text) {
  const out = [];
  const re = new RegExp(String.raw`\bText\(\s*` + STRING_START, 'g');
  let m;
  while ((m = re.exec(text))) {
    const t = after(text, m);
    if (t && AR.test(t) && t.length >= 40 && t.length <= 400 && t.split(' ').length >= 7 && !out.includes(t)) out.push(t);
  }
  return out;
}

/** عناصر الشاشة التي يراها المستخدم + شروحها الطويلة. */
export function elementsOf(text) {
  const els = [];
  const push = (kind, title, help = '') => {
    if (!usable(title)) return;
    els.push({ kind, title: title.replace(/[:：]\s*$/, '').trim(), help: help && usable(help) ? help : '' });
  };
  titledItems(text, push);
  namedLabels(text, push, els);
  menuAndButtons(text, push);
  helperCalls(text, push);
  return { els, notes: notesOf(text) };
}

/** عنوان الشاشة في أعلاها (AppBar أو ErpPage)، أو عنوان الحوار إن كانت الشاشة حواراً. */
export function screenTitle(text, { dialog = false } = {}) {
  const pats = [
    String.raw`\b(?:ErpPage|[A-Z]\w*Scaffold)\((?:[^()]|\([^()]*\))*?\btitle:\s*(?:const\s+)?`,
    String.raw`\b(?:Sliver)?AppBar\((?:[^()]|\([^()]*\))*?\btitle:\s*(?:const\s+)?Text\(\s*`,
    ...(dialog
      ? [String.raw`\bErpDialog\((?:[^()]|\([^()]*\))*?\btitle:\s*(?:const\s+)?`, String.raw`\bAlertDialog\((?:[^()]|\([^()]*\))*?\btitle:\s*(?:const\s+)?(?:Text\(\s*)?`]
      : []),
  ];
  for (const p of pats) {
    const m = new RegExp(p + STRING_START).exec(text);
    const t = m && after(text, m);
    if (t && titleOk(t)) return t;
  }
  return null;
}

/** أقرب قوس مفتوح قبل الموضع at لم يُغلق قبله (بداية الاستدعاء المحيط). */
function enclosingOpen(text, at) {
  let depth = 0;
  for (let i = at - 1; i >= 0; i--) {
    const c = text[i];
    if (c === ')' || c === ']' || c === '}') depth++;
    else if (c === '(' || c === '[' || c === '{') {
      if (depth === 0) return i;
      depth--;
    }
  }
  return -1;
}

const LABEL = new RegExp(String.raw`\b(?:label|title|tooltip|child|text):\s*(?:const\s+)?(?:Text\(\s*)?` + STRING_START + `|\\bText\\(\\s*` + STRING_START, 'g');

/**
 * اسم الزر الذي يفتح الشاشة child: يصعد من موضع فتحها إلى الاستدعاءات المحيطة (حتى 4 مستويات)
 * ويأخذ أول نص زر داخل الاستدعاء نفسه، بشرط ألا يفتح ذلك الاستدعاء شاشة أخرى (فيكون النص لها).
 */
export function callerLabel(parentText, child, others = /[A-Z]\w*(?:Screen|Page|Dialog|Sheet|Editor|View|Wizard|Panel)\s*\(/g) {
  const at = parentText.search(new RegExp(String.raw`\b${child}\s*\(`));
  if (at < 0) return null;
  let pos = at;
  for (let level = 0; level < 4; level++) {
    const open = enclosingOpen(parentText, pos);
    if (open < 0 || parentText[open] !== '(') return null;
    const args = callArgs(parentText, open) ?? '';
    const screens = new Set([...args.matchAll(others)].map((m) => m[0].replace(/\s*\($/, '')));
    screens.delete(child);
    if (screens.size) return null; // يفتح شاشات أخرى أيضاً: النص قد يكون لها
    LABEL.lastIndex = 0;
    for (let m; (m = LABEL.exec(args)); ) {
      const t = literal(args, m.index + m[0].length);
      if (t && titleOk(t) && t.length <= 45) return t;
    }
    pos = open;
  }
  return null;
}
