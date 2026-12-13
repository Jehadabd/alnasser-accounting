// 🧰 أدوات الموظف الذكي: النموذج لا يرى الكاتالوج كاملاً؛ يطلب ما يحتاجه فقط (توفير توكنات،
// وأسعار حيّة). كل أداة تعيد JSON مختصراً، وكل ما يمس المال يبقى «طلباً» ينتظر موافقة المحل.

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
      name: 'create_order',
      description: 'سجّل طلب شراء بعد أن يؤكد الزبون المواد والكميات، وبعد حفظ اسمه وهاتفه. المحل يؤكد الطلب لاحقاً.',
      parameters: {
        type: 'object',
        properties: {
          items: {
            type: 'array',
            items: {
              type: 'object',
              properties: {
                id: { type: 'integer' },
                qty: { type: 'number' },
                price: { type: 'string', enum: ['retail', 'wholesale'] },
              },
              required: ['id', 'qty'],
            },
          },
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
      parameters: { type: 'object', properties: { reason: { type: 'string' } }, required: ['reason'] },
    },
  },
];

/** شكل مختصر لمادة كما يراها النموذج. الكمية الدقيقة تُخفى إلا إن سمح المحل. */
export function productView(p, settings = {}) {
  if (!p) return null;
  const low = Number(settings.lowStock ?? 3);
  const qty = Number(p.qty ?? 0);
  const v = {
    id: p.pid,
    name: p.name,
    unit: p.unit || undefined,
    retail: p.retail ?? undefined,
    wholesale: p.wholesale && p.wholesale > 0 ? p.wholesale : undefined,
    stock: qty <= 0 ? 'غير متوفر' : qty <= low ? 'كمية قليلة: أكّد مع المحل قبل الوعد' : 'متوفر',
  };
  if (settings.showQty && qty > 0) v.qty = qty;
  if (p.category) v.category = p.category;
  if (p.aliases) v.also_called = String(p.aliases).slice(0, 120);
  return v;
}

/**
 * ينفّذ أداة. [ctx]: { store, shopId, settings, conv, platform, notify }
 * @returns {Promise<{result: any, handoff?: boolean, orderId?: number}>}
 */
export async function runTool(name, args, ctx) {
  const { store, shopId, settings } = ctx;
  switch (name) {
    case 'search_products': {
      const rows = await store.searchProducts(shopId, String(args?.query ?? ''), 6);
      if (rows.length) return { result: rows.map((p) => productView(p, settings)) };
      return {
        result: {
          found: 0,
          hint: 'لا نتيجة بهذه الكلمات. جرّب صيغة أخرى (المفرد، كلمة أساسية واحدة، الماركة بلغة أخرى، اسم شائع آخر) قبل أن تقول للزبون إنها غير موجودة.',
        },
      };
    }
    case 'get_product': {
      const p = await store.getProduct(shopId, args?.id);
      return { result: p ? productView(p, settings) : { error: 'رقم مادة غير موجود' } };
    }
    case 'save_customer_info': {
      const facts = await store.mergeFacts(ctx.conv.id, {
        name: args?.name,
        phone: cleanPhone(args?.phone),
        address: args?.address,
      });
      return { result: { saved: facts } };
    }
    case 'create_order': {
      const conv = await store.getConversation(ctx.conv.id);
      const f = conv?.facts ?? {};
      if (!f.name || !f.phone) return { result: { error: 'احفظ اسم الزبون ورقم هاتفه أولاً (save_customer_info)' } };
      const items = [];
      for (const it of Array.isArray(args?.items) ? args.items.slice(0, 30) : []) {
        const p = await store.getProduct(shopId, it.id);
        const qty = Number(it.qty);
        if (!p || !(qty > 0)) return { result: { error: `مادة أو كمية غير صحيحة: ${it.id}` } };
        const kind = it.price === 'wholesale' && p.wholesale > 0 ? 'wholesale' : 'retail';
        items.push({ id: p.pid, name: p.name, qty, price_kind: kind, unit_price: kind === 'wholesale' ? p.wholesale : p.retail });
      }
      if (!items.length) return { result: { error: 'الطلب بلا مواد' } };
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
      await ctx.notify?.(`🛒 طلب جديد #${orderId} (${ctx.platform})\n${f.name} — ${f.phone}\n` +
        items.map((i) => `• ${i.name} × ${i.qty}`).join('\n'));
      return { result: { ok: true, order_id: orderId, status: 'بانتظار تأكيد المحل' }, orderId };
    }
    case 'handoff_to_human': {
      const hours = Number(settings.handoffHours ?? 12);
      await store.setState(ctx.conv.id, 'human', new Date(Date.now() + hours * 3600e3).toISOString());
      await ctx.notify?.(`🙋 زبون يحتاج موظفاً (${ctx.platform}): ${ctx.conv.user_name ?? ''}\nالسبب: ${String(args?.reason ?? '').slice(0, 300)}`);
      return { result: { ok: true, note: 'أخبر الزبون بلطف أن موظفاً سيرد عليه قريباً' }, handoff: true };
    }
    default:
      return { result: { error: `أداة غير معروفة: ${name}` } };
  }
}

function cleanPhone(p) {
  if (!p) return p;
  const d = String(p).replace(/[٠-٩]/g, (x) => String('٠١٢٣٤٥٦٧٨٩'.indexOf(x))).replace(/[^\d+]/g, '');
  return d.length >= 7 ? d.slice(0, 16) : undefined;
}
