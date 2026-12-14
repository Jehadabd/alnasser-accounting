// 🧰 أدوات الموظف الذكي: النموذج لا يرى الكاتالوج كاملاً؛ يطلب ما يحتاجه فقط (توفير توكنات،
// وأسعار حيّة). كل أداة تعيد JSON مختصراً، وكل ما يمس المال يبقى «طلباً» ينتظر موافقة المحل.

import { asciiDigits, extractIraqiPhone, normalizeArabic } from '../util.js';
import { addOpenQuestion, learnFromOrder, noteMiss } from '../learning.js';
import { TYPES, findTypes, smartSearch, typeItems } from './smart_search.js';
import { readNames } from '../product_notes.js';
import { clip } from '../util.js';

/** أقصى عدد طلبات مفتوحة (محجوزة) لمحادثة واحدة. */
export const MAX_OPEN_ORDERS = 3;

const ITEMS_SCHEMA = {
  type: 'array',
  items: {
    type: 'object',
    properties: {
      id: { type: 'integer', description: 'رقم المادة من نتيجة البحث' },
      name: { type: 'string', description: 'اسم المادة كما ذكرته للزبون (إن لم يكن رقمها أمامك)' },
      qty: { type: 'number' },
      price: { type: 'string', enum: ['retail', 'wholesale'] },
    },
    required: ['qty'],
  },
};

export const TOOL_SPECS = [
  {
    type: 'function',
    function: {
      name: 'search_products',
      description:
        'ابحث في مواد المحل بالاسم أو الاسم الآخر أو الماركة. استعمله قبل ذكر أي سعر أو توفر. ' +
        'اكتب كلمات المادة فقط (بلا «بيش، شكد، اكو، عندكم»). إن لم تجد شيئاً فأعد البحث بصيغة أخرى: المفرد، ' +
        'كلمة واحدة أساسية، الماركة بالعربي أو الإنكليزي، أو اسم شائع آخر للمادة.',
      parameters: {
        type: 'object',
        properties: { query: { type: 'string', description: 'كلمات المادة، مثل: شاحن سامسونج 25 واط' } },
        required: ['query'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'find_types',
      description:
        'اعرف أنواع المواد التي في المحل والقريبة من كلمة الزبون، ولو كتبها بإملاء آخر أو بالجمع أو بالعامية («سمنزات» = سيمنس، «كابلات» = كيبل). ' +
        'استعمله حين يسأل عن نوع عام («عدكم وايرات؟»، «شنو الموجود من السويجات») ولم يصلك بحث تلقائي فيه قائمة، أو حين لا تفهم كلمة. ' +
        'يعيد كل نوع باسمه وعدد مواده ومثالين، وطريقة العثور عليه: name (الاسم نفسه قريب، أقوى دليل)، search أو meaning (تلميح قد يخطئ: تأكد من المثال). ' +
        'بعدها فكّر: أي الأنواع هي نفسها ما يطلبه الزبون؟ لا تختر ملحقاته ولا ما يُركّب معه، ثم استدعِ list_type_items بها.',
      parameters: {
        type: 'object',
        properties: { words: { type: 'string', description: 'كلمات النوع كما كتبها الزبون أو بصيغة أخرى تفكر بها، مثل: وايرات سمنزات' } },
        required: ['words'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'list_type_items',
      description:
        'كل المواد المتوفرة من أنواع اخترتها (بأسماء الأنواع كما أعادها find_types)، مرتبة بالنوع. ' +
        'يعيد أسماء المواد وأرقامها (وأوصافها إن كانت قليلة) لتتأكد أنها ما يطلبه الزبون؛ وإن وجدت بينها ما ليس منه فأعد الاستدعاء مع exclude. ' +
        'ثم اكتب في ردك سطراً قصيراً فيه العدد، ثم الرمز {{القائمة}} وحده في سطر، ثم اسأله أي نوع يريد، والنظام يضع مكانه القائمة الكاملة بالأسماء (بلا أسعار).',
      parameters: {
        type: 'object',
        properties: {
          types: { type: 'array', items: { type: 'string' }, description: 'أسماء الأنواع، مثل: ["سيمنس", "كيبل", "سلك"]' },
          exclude: { type: 'array', items: { type: 'integer' }, description: 'أرقام مواد من نتيجة سابقة لهذه الأداة ليست مما يطلبه الزبون، لتُحذف من القائمة (اختياري)' },
        },
        required: ['types'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'browse_products',
      description:
        'نظرة عامة على مواد المحل: الأقسام وعدد موادها ونماذج متوفرة بأسعار المفرد. استعمله حين يسأل الزبون سؤالاً عاماً ' +
        'مثل «شنو عدكم» أو «شنو المواد الموجودة» أو «عدكم شي للمطبخ»، أو ليختار من قسم معيّن (category).',
      parameters: { type: 'object', properties: { category: { type: 'string', description: 'اسم قسم من نتيجة سابقة (اختياري)' } } },
    },
  },
  {
    type: 'function',
    function: {
      name: 'get_product',
      description: 'تفاصيل مادة واحدة برقمها (id) من نتيجة بحث سابقة.',
      parameters: { type: 'object', properties: { id: { type: 'integer' } }, required: ['id'] },
    },
  },
  {
    type: 'function',
    function: {
      name: 'save_customer_info',
      description: 'احفظ ما ذكره الزبون عن نفسه (الاسم، الهاتف، العنوان) لاستعماله في الطلب.',
      parameters: {
        type: 'object',
        properties: { name: { type: 'string' }, phone: { type: 'string' }, address: { type: 'string' } },
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'quote_order',
      description:
        'احسب مجموع الطلب بدقة قبل ذكره للزبون: سعر الوحدة × الكمية لكل مادة، والمجموع الكلي (بدون أجور التوصيل). ' +
        'استدعِه كلما حدد الزبون المواد والكميات أو غيّرها، وانقل له summary حرفياً. لا تحسب بنفسك.',
      parameters: {
        type: 'object',
        properties: { items: ITEMS_SCHEMA },
        required: ['items'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'create_order',
      description: 'سجّل طلب شراء بعد أن يؤكد الزبون المواد والكميات والمجموع (quote_order)، وبعد حفظ اسمه وهاتفه. المحل يؤكد الطلب لاحقاً. يعيد المجموع نفسه.',
      parameters: {
        type: 'object',
        properties: {
          items: ITEMS_SCHEMA,
          note: { type: 'string' },
        },
        required: ['items'],
      },
    },
  },
  {
    type: 'function',
    function: {
      name: 'handoff_to_human',
      description: 'حوّل المحادثة لموظف حقيقي: إذا طلب الزبون ذلك، أو اشتكى، أو سأل عما لا تعرف جوابه.',
      parameters: {
        type: 'object',
        properties: {
          reason: { type: 'string' },
          question: {
            type: 'string',
            description: 'إن كان السبب أنك لا تعرف جواب سؤال عن المحل (توصيل، دفع، ضمان، عنوان...): اكتب السؤال باختصار كما سأله الزبون، ليجيب عنه صاحب المحل مرة واحدة',
          },
        },
        required: ['reason'],
      },
    },
  },
];

/** شكل مختصر لمادة كما يراها النموذج. الكمية الدقيقة والكلفة لا تصله أبداً (فلا يستطيع ذكرها لأي زبون). */
const MONTH = 30.44 * 86400e3;

/**
 * توفر المادة حسب طريقة المحل:
 * - qty (الافتراضي): من الكمية المرفوعة، والرقم نفسه لا يخرج للنموذج أبداً.
 * - period: لا كميات؛ المادة متوفرة إن أضيفت خلال آخر availMonths شهراً، أو جعلها صاحب المحل «متاحة حتى» تاريخ لم يمرّ.
 * - sellOutOfStock (من «السماح ببيع المنتجات النافذة» في البرنامج): المحل يبيع بلا متابعة للكمية،
 *   فكل مادة في الكاتالوج متوفرة، ولا حد لكمية الطلب. «مدة التوفر» إن اختارها صاحب المحل تبقى هي الحاكمة.
 */
export function stockOf(p, settings = {}, now = Date.now()) {
  if (settings.stockMode === 'period') {
    const months = Number(settings.availMonths ?? 0);
    const marked = Number(p?.avail_until ?? 0) > now;
    const recent = months > 0 && Number(p?.added_at ?? 0) > now - months * MONTH;
    return marked || recent ? { ok: true, label: 'متوفر' } : { ok: false, label: 'غير متوفر' };
  }
  if (settings.sellOutOfStock === true) return { ok: true, label: 'متوفر' };
  const low = Number(settings.lowStock ?? 3);
  const qty = Number(p?.qty ?? 0);
  if (!(qty > 0)) return { ok: false, label: 'غير متوفر' };
  return { ok: true, label: qty <= low ? 'كمية قليلة: أكّد مع المحل قبل الوعد' : 'متوفر', qty };
}

/** مادة اختارها البحث الذكي بديلاً قريباً، لا ما طلبه الزبون بالضبط. */
export function markClose(view, close) {
  return close?.has(Number(view?.id)) ? { ...view, similar_not_exact: true } : view;
}

export function productView(p, settings = {}) {
  if (!p) return null;
  const v = {
    id: p.pid,
    name: p.name,
    unit: p.unit || undefined,
    retail: p.retail ?? undefined,
    wholesale: p.wholesale && p.wholesale > 0 ? p.wholesale : undefined,
    stock: stockOf(p, settings).label,
  };
  if (p.category) v.category = p.category;
  const also = [p.aliases, ...readNames(p.ai_names)].filter(Boolean).join('، ');
  if (also) v.also_called = String(also).slice(0, 120);
  if (p.about) v.about = String(p.about).slice(0, 120);
  return v;
}

/** يطرح من كمية كل مادة ما حجزته طلبات زبائن آخرين لم تُفوتر بعد (في نظام الكمية فقط). */
export async function withReserved(store, shopId, settings, rows) {
  if (settings.stockMode === 'period' || settings.sellOutOfStock === true || !rows.length) return rows;
  const reserved = await store.reservedQty(shopId, rows.map((p) => p.pid)).catch(() => new Map());
  return rows.map((p) => (reserved.get(Number(p.pid)) ? { ...p, qty: Number(p.qty ?? 0) - reserved.get(Number(p.pid)) } : p));
}

/**
 * عند تفعيل «اقتراح مواد مرتبطة»: لكل مادة من أول مادتين، مادة أو مادتان تُشتريان معها عادةً
 * (من «البحث الذكي» في البرنامج)، متوفرتان فقط، باسمهما وسعر المفرد.
 */
export async function attachRelated(store, shopId, settings, rows, views) {
  if (!settings.suggestRelated || !rows.length) return views;
  const shown = new Set(rows.map((p) => Number(p.pid)));
  const want = new Map();
  for (const p of rows.slice(0, 2)) {
    const ids = String(p.related ?? '').split(',').map(Number).filter((n) => Number.isInteger(n) && !shown.has(n));
    if (ids.length) want.set(Number(p.pid), ids);
  }
  if (!want.size) return views;
  const all = await withReserved(store, shopId, settings, await store.getProducts(shopId, [...want.values()].flat()).catch(() => []));
  const byId = new Map(all.map((p) => [Number(p.pid), p]));
  return views.map((v) => {
    const pick = (want.get(Number(v.id)) ?? [])
      .map((id) => byId.get(id))
      .filter((p) => p && Number(p.retail) > 0 && stockOf(p, settings).ok)
      .slice(0, 2)
      .map((p) => ({ id: p.pid, name: p.name, retail: p.retail }));
    return pick.length ? { ...v, suggest_with: pick } : v;
  });
}

/** يخلط المواد بين الأقسام (واحدة من كل قسم بالدور) حتى تظهر للزبون تشكيلة لا قسم واحد. */
function mixCategories(rows) {
  const groups = new Map();
  for (const p of rows) {
    const k = p.category || '';
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(p);
  }
  const lists = [...groups.values()];
  const out = [];
  for (let i = 0; out.length < rows.length; i++) for (const l of lists) if (l[i]) out.push(l[i]);
  return out;
}

/**
 * نظرة عامة على المواد المتوفرة: الأقسام وعدد موادها، ونماذج بأسعار المفرد (بلا كميات).
 * [category]: يحصر النماذج في قسم واحد (مطابقة مرنة بعد التطبيع).
 */
export async function browse(store, shopId, settings, category) {
  const all = await withReserved(store, shopId, settings, await store.catalogSample(shopId));
  const ok = all.filter((p) => Number(p.retail) > 0 && stockOf(p, settings).ok);
  const cats = new Map();
  for (const p of ok) if (p.category) cats.set(p.category, (cats.get(p.category) ?? 0) + 1);
  const want = normalizeArabic(String(category ?? '')).trim();
  const pool = want ? ok.filter((p) => normalizeArabic(String(p.category ?? '')).includes(want)) : mixCategories(ok);
  return {
    available_count: ok.length,
    categories: [...cats].sort((a, b) => b[1] - a[1]).slice(0, 12).map(([name, count]) => ({ name, count })),
    examples: pool.slice(0, 12).map((p) => ({ id: p.pid, name: p.name, retail: p.retail, category: p.category || undefined })),
    hint: 'اعرض على الزبون الأقسام أو 4 إلى 8 مواد منها بأسعارها بجملة أو قائمة قصيرة، واسأله شنو يحتاج بالضبط. لا تذكر أي كمية.',
  };
}

/**
 * ينفّذ أداة. [ctx]: { store, shopId, settings, conv, platform, notify }
 * @returns {Promise<{result: any, handoff?: boolean, orderId?: number}>}
 */
export async function runTool(name, args, ctx) {
  const { store, shopId, settings } = ctx;
  switch (name) {
    case 'search_products': {
      const query = String(args?.query ?? '');
      const found = await smartSearch({ store, llm: ctx.llm, budget: ctx.searchBudget, shopId, text: query, limit: 6 });
      const rows = await withReserved(store, shopId, settings, found.rows);
      if (rows.length) {
        const views = rows.map((p) => markClose(productView(p, settings), found.close));
        return { result: await attachRelated(store, shopId, settings, rows, views) };
      }
      // كلمة لم تجد شيئاً: إن سجّل الزبون طلباً بعدها، تصير اسماً آخر لمادته (learning.js)
      if (learns(ctx)) await noteMiss(store, { shopId, convId: ctx.conv.id, query });
      return {
        result: {
          found: 0,
          hint: 'لا نتيجة بهذه الكلمات. جرّب صيغة أخرى (المفرد، كلمة أساسية واحدة، الماركة بلغة أخرى، اسم شائع آخر) قبل أن تقول للزبون إنها غير موجودة.',
        },
      };
    }
    case 'find_types': {
      const words = String(args?.words ?? args?.word ?? args?.query ?? '').slice(0, 200);
      const types = await findTypes({ store, shopId, text: words, limit: 30 });
      if (!types.length) {
        return { result: { found: 0, hint: 'لا نوع قريب من هذه الكلمات. جرّب المفرد أو اسماً آخر للمادة، أو search_products.' } };
      }
      // مثالان من كل نوع بوصفهما وأسمائهما الشائعة، ليقرأها النموذج ويفكر (الوصف مولَّد وقد يخطئ؛ الاسم هو المرجع)
      const ex = new Map((await store.getProducts(shopId, types.flatMap((t) => t.examplePids ?? []), 90).catch(() => [])).map((p) => [Number(p.pid), p]));
      const out = types.map(({ examplePids = [], examples, ...t }) => ({
        ...t,
        examples: examplePids.map((id) => ex.get(id)).filter(Boolean).map((p) => {
          const also = [p.aliases, ...readNames(p.ai_names)].filter(Boolean).join('، ');
          return { name: p.name, ...(also ? { also_called: clip(also, 80) } : {}), ...(p.about ? { about: clip(String(p.about), 90) } : {}) };
        }),
      }));
      return {
        result: {
          types: out,
          hint: 'about و also_called مولَّدة وقد تخطئ (مثل «واير» على حامل الكيبل)؛ اسم المادة هو المرجع. ' +
            'اختر الأنواع التي هي نفسها ما يطلبه الزبون (لا ملحقاتها) ثم list_type_items بها.',
        },
      };
    }
    case 'list_type_items': {
      const { keys, unknown, rows } = await typeItems(store, shopId, args?.types);
      const all = await withReserved(store, shopId, settings, rows.slice(0, TYPES.MAX_LIST));
      const drop = new Set((Array.isArray(args?.exclude) ? args.exclude : []).map(Number));
      const ok = all.filter((p) => stockOf(p, settings).ok && !drop.has(Number(p.pid)));
      if (!ok.length) {
        return { result: { found: 0, unknown, hint: unknown.length ? 'أسماء الأنواع يجب أن تكون كما أعادها find_types.' : 'لا مواد متوفرة من هذه الأنواع حالياً.' } };
      }
      const list = ok.map((p) => ({ pid: Number(p.pid), name: String(p.name), retail: p.retail }));
      const more = rows.length > TYPES.MAX_LIST;
      ctx.list = { list, more, types: keys };
      return {
        result: {
          count: list.length,
          more,
          types: keys,
          ...(unknown.length ? { unknown } : {}),
          // الأسماء ليتأكد النموذج منها (بلا أسعار)، والوصف حين تكون القائمة قصيرة
          items: ok.map((p) => (ok.length <= 40 && p.about ? { id: Number(p.pid), name: p.name, about: clip(String(p.about), 60) } : { id: Number(p.pid), name: p.name })),
          hint: `تأكد أن كل هذه مما يطلبه الزبون (وإلا فأعد الاستدعاء مع exclude). ثم اكتب سطراً قصيراً فيه العدد (${list.length}${more ? ' أو أكثر' : ''} نوع)، ` +
            'ثم الرمز {{القائمة}} وحده في سطر، ثم اسأله أي نوع يريد. لا تكتب الأسماء بنفسك ولا الأسعار.',
        },
      };
    }
    case 'browse_products': {
      return { result: await browse(store, shopId, settings, args?.category) };
    }
    case 'get_product': {
      const p = await store.getProduct(shopId, args?.id);
      if (!p) return { result: { error: 'رقم مادة غير موجود' }, fault: `get_product ${clipId(args?.id)}` };
      const [row] = await withReserved(store, shopId, settings, [p]);
      const [view] = await attachRelated(store, shopId, settings, [row], [productView(row, settings)]);
      return { result: view };
    }
    case 'save_customer_info': {
      const facts = await store.mergeFacts(ctx.conv.id, {
        name: args?.name,
        phone: cleanPhone(args?.phone),
        address: args?.address,
      });
      return { result: { saved: facts } };
    }
    case 'quote_order': {
      const q = await priceItems(store, shopId, args?.items, settings);
      if (q.error) return { result: { error: q.error }, fault: q.fault };
      // السلة تُحفظ في الخادم: إن أرسل الزبون بياناته بعدها ونسي النموذج create_order، يسجّله الخادم منها.
      const cart = q.items.map(({ id, qty, price_kind }) => ({ id, qty, price: price_kind }));
      ctx.conv.facts = await store.setCart(ctx.conv.id, { items: cart, at: Date.now() });
      return { result: { lines: q.items, total: q.total, delivery: 'غير محسوبة', summary: q.summary }, quoted: q };
    }
    case 'create_order': {
      const conv = await store.getConversation(ctx.conv.id);
      const f = conv?.facts ?? {};
      if (!f.name || !f.phone) return { result: { error: 'احفظ اسم الزبون ورقم هاتفه أولاً (save_customer_info)' } };
      // زبون واحد لا يحجز المخزن كله: حد للطلبات المفتوحة في المحادثة (كل طلب يحجز كميته 3 أيام)
      if ((await store.openOrdersOf(ctx.conv.id).catch(() => 0)) >= MAX_OPEN_ORDERS) {
        return { result: { error: `للزبون ${MAX_OPEN_ORDERS} طلبات تنتظر تأكيد المحل. لا تسجّل طلباً جديداً؛ قل له إن المحل سيتواصل معه لتثبيت طلباته، ويمكنه إضافة المواد عند الاتصال.` } };
      }
      const q = await priceItems(store, shopId, args?.items, settings);
      if (q.error) return { result: { error: q.error }, fault: q.fault };
      const items = q.items.map(({ id, name, qty, unit, price_kind, unit_price }) => ({ id, name, qty, unit, price_kind, unit_price }));
      const orderId = await store.createOrder({
        shopId,
        convId: ctx.conv.id,
        platform: ctx.platform,
        customerName: f.name,
        phone: f.phone,
        address: f.address,
        items,
        note: args?.note ? String(args.note).slice(0, 500) : null,
      });
      ctx.conv.facts = await store.setCart(ctx.conv.id, null);
      if (learns(ctx)) await learnFromOrder(store, { shopId, convId: ctx.conv.id, pids: items.map((i) => i.id) }).catch(() => null);
      await ctx.notify?.(`🛒 طلب جديد #${orderId} (${ctx.platform})\n${f.name} — ${f.phone}\n` +
        q.items.map((i) => `• ${i.name} × ${fmt(i.qty)} = ${fmt(i.line_total)}`).join('\n') + `\nالمجموع: ${fmt(q.total)} دينار (بدون التوصيل)`);
      return {
        result: { ok: true, order_id: orderId, status: 'بانتظار تأكيد المحل', total: q.total, summary: q.summary },
        orderId,
        quoted: q,
      };
    }
    case 'handoff_to_human': {
      const hours = Number(settings.handoffHours ?? 12);
      await store.setState(ctx.conv.id, 'human', new Date(Date.now() + hours * 3600e3).toISOString());
      await ctx.notify?.(`🙋 زبون يحتاج موظفاً (${ctx.platform}): ${ctx.conv.user_name ?? ''}\nالسبب: ${String(args?.reason ?? '').slice(0, 300)}`);
      // سؤال لم يعرف جوابه ← قائمة «أسئلة تنتظر جوابك» في برنامج المحل
      const question = unknownQuestion(args, ctx.lastTurn);
      if (question && learns(ctx)) await addOpenQuestion(store, { shopId, convId: ctx.conv.id, question }).catch(() => false);
      return { result: { ok: true, note: 'أخبر الزبون بلطف أن موظفاً سيرد عليه قريباً' }, handoff: true };
    }
    default:
      return { result: { error: `أداة غير معروفة: ${name}` }, fault: `unknown tool ${clipId(name)}` };
  }
}

/** التعلّم من محادثات الزبائن فقط؛ تجربة صاحب المحل من البرنامج لا تُعلّم الموظف. */
const learns = (ctx) => !!ctx.conv?.id && ctx.conv.platform !== 'test' && ctx.platform !== 'test';
const clipId = (v) => String(v ?? '').slice(0, 40);

const UNKNOWN = /اتاكد|أتأكد|اتأكد|لا اعرف|لا أعرف|ما اعرف|ما أعرف|ما اعرفه|غير مكتوب|غير معروف|لا توجد معلوم|لا تتوفر معلوم|ليس لدي|معلومات المحل|لا اعلم|لا أعلم/;

/** السؤال الذي لم يعرف الموظف جوابه: من النموذج، أو آخر رسالة للزبون إن قال السبب إنه لا يعرف. */
export function unknownQuestion(args, lastTurn) {
  const q = String(args?.question ?? '').trim();
  if (q.length >= 3) return q;
  if (UNKNOWN.test(String(args?.reason ?? '')) && lastTurn) return String(lastTurn).replace(/^\[بصمة صوتية\]\s*/, '').trim();
  return null;
}

/** يجمع ألف الأرقام بفواصل: 10000 → 10,000 (والكسور حتى منزلتين). */
export function fmt(n) {
  const v = Math.round(Number(n) * 100) / 100;
  const [i, f] = String(Math.abs(v)).split('.');
  return (v < 0 ? '-' : '') + i.replace(/\B(?=(\d{3})+(?!\d))/g, ',') + (f ? '.' + f : '');
}

/** اسم الوحدة للعدّ: قطعة/قطع، متر/أمتار… */
function unitWord(unit, qty) {
  const u = String(unit ?? '').trim();
  const many = !(qty > 0 && qty <= 1) && !(qty >= 11);
  if (!u || /قطع|piece|pcs/i.test(u)) return qty === 1 ? 'قطعة' : many ? 'قطع' : 'قطعة';
  if (/متر|meter|^m$/i.test(u)) return qty === 1 ? 'متر' : many ? 'أمتار' : 'متر';
  return u;
}

/**
 * المادة باسمها: نتائج الأدوات لا تبقى في السجل، فالنموذج في الأدوار اللاحقة يعرف الاسم لا الرقم.
 * يُقبل التطابق التام بعد التطبيع، أو نتيجة بحث وحيدة؛ وإلا null (لا تخمين بين مادتين).
 */
async function productByName(store, shopId, name) {
  const n = normalizeArabic(String(name ?? '').replace(/[«»"]/g, ' ')).trim();
  if (!n) return null;
  const rows = await store.searchProducts(shopId, n, 6);
  const exact = rows.filter((r) => normalizeArabic(r.name).trim() === n);
  const hit = exact.length === 1 ? exact[0] : rows.length === 1 ? rows[0] : null;
  return hit ? store.getProduct(shopId, hit.pid) : null;
}

/**
 * يسعّر بنود الطلب من أسعار المحل الحيّة (الخادم هو من يحسب، لا النموذج).
 * يدمج البنود المكررة لنفس المادة ونفس نوع السعر.
 * @returns {Promise<{error?: string, items?: any[], total?: number, summary?: string}>}
 */
export async function priceItems(store, shopId, rawItems, settings = {}) {
  const list = Array.isArray(rawItems) ? rawItems.slice(0, 30) : [];
  const byKey = new Map();
  const wanted = new Map();
  for (const it of list) {
    const qty = Number(it?.qty);
    if (!(qty > 0) || qty > 1e6) return { error: `كمية غير صحيحة للمادة ${it?.id}` };
    const p = (it?.id != null && (await store.getProduct(shopId, it.id))) || (await productByName(store, shopId, it?.name));
    if (!p) return { error: `المادة ${it?.name ?? it?.id ?? ''} غير موجودة أو غير محددة. ابحث عنها أولاً بـ search_products`, fault: `item not found ${clipId(it?.id ?? 'by name')}` };
    const kind = it.price === 'wholesale' && p.wholesale > 0 ? 'wholesale' : 'retail';
    const unitPrice = Number(kind === 'wholesale' ? p.wholesale : p.retail) || 0;
    if (!(unitPrice > 0)) return { error: `لا يوجد سعر للمادة «${p.name}»: حوّل الزبون لموظف (handoff_to_human)`, fault: `no price pid=${p.pid}` };
    const want = (wanted.get(p.pid)?.qty ?? 0) + qty;
    wanted.set(p.pid, { p, qty: want });
    const key = `${p.pid}:${kind}`;
    const prev = byKey.get(key);
    if (prev) prev.qty += qty;
    else byKey.set(key, { id: p.pid, name: p.name, qty, unit: p.unit || undefined, price_kind: kind, unit_price: unitPrice });
  }
  // الكمية تُفحص في الخادم: النموذج لا يعرف الرقم، فيقول فقط إنها غير متوفرة.
  // ما طلبه زبائن آخرون ولم يُفوتر بعد محجوز ويُطرح من الموجود.
  const reserved = settings.stockMode === 'period' ? new Map() : await store.reservedQty(shopId, [...wanted.keys()]).catch(() => new Map());
  for (const { p, qty } of wanted.values()) {
    const st = stockOf({ ...p, qty: Number(p.qty ?? 0) - (reserved.get(Number(p.pid)) ?? 0) }, settings);
    if (!st.ok) return { error: `«${p.name}» غير متوفرة حالياً. قل للزبون إنها غير متوفرة حالياً، ولا تسجّل طلبها.`, unavailable: true };
    if (st.qty != null && qty > st.qty) {
      return {
        error: `الكمية المطلوبة من «${p.name}» غير متوفرة حالياً. قل للزبون: «هذه الكمية غير متوفرة حالياً» واسأله إن كان يريد كمية أقل. لا تذكر ولا تخمّن الكمية الموجودة.`,
        unavailable: true,
      };
    }
  }
  const items = [...byKey.values()].map((x) => ({ ...x, line_total: Math.round(x.qty * x.unit_price * 100) / 100 }));
  if (!items.length) return { error: 'الطلب بلا مواد' };
  const total = Math.round(items.reduce((a, x) => a + x.line_total, 0) * 100) / 100;
  const lines = items.map((x) => {
    const one = unitWord(x.unit, 1);
    const head = x.qty === 1
      ? `${one} ${/ة$/.test(one) ? 'وحدة' : 'واحد'} من «${x.name}» بـ ${fmt(x.unit_price)}`
      : `${fmt(x.qty)} ${unitWord(x.unit, x.qty)} من «${x.name}»، ال${one} بـ ${fmt(x.unit_price)}`;
    return items.length > 1 && x.qty !== 1 ? `${head} = ${fmt(x.line_total)}` : head;
  });
  const summary =
    items.length === 1
      ? `طلبت ${lines[0]}، المجموع ${fmt(total)} دينار بدون أجور التوصيل.`
      : `طلبت:\n${lines.map((l) => `• ${l}`).join('\n')}\nالمجموع الكلي ${fmt(total)} دينار بدون أجور التوصيل.`;
  return { items, total, summary };
}

function cleanPhone(p) {
  if (!p) return p;
  const iq = extractIraqiPhone(p);
  if (iq) return iq;
  const d = asciiDigits(p).replace(/[^\d+]/g, '');
  return d.length >= 7 ? d.slice(0, 16) : undefined;
}
