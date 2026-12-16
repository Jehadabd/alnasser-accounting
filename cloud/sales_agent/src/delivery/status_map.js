// 🚦 حالة الشركة (رقم + نص) ← حالة موحّدة للوحة التوصيل في البرنامج.
//
// الوسيط لا يوثّق جدولاً ثابتاً للأرقام (قائمته «statuses» تتغيّر)، والموثّق فقط: 1 = الطلب ما زال
// عند التاجر. فالتصنيف بالنص، والترتيب مهم: «تم تسليم الراجع للتاجر» راجعة لا واصلة،
// و«تسليم جزئي» مشكلة لا واصلة. نص لا نعرفه ⇒ «في الطريق» ويظهر نصه الأصلي كما هو.
// ⚠️ لم يُختبر على حالات الوسيط الحقيقية بعد — الأنماط من صياغات شركات التوصيل الشائعة.

export const STATES = ['pending', 'out', 'issue', 'delivered', 'returned', 'cancelled'];
/** حالات انتهت: لا تُستعلم بعدها. */
export const FINAL = new Set(['delivered', 'returned', 'cancelled']);
/** حالات يُنبَّه عنها صاحب المحل. */
export const ALERT = new Set(['delivered', 'returned', 'issue']);

const norm = (s) =>
  String(s ?? '')
    .replace(/[ً-ْـ]/g, '') // تشكيل وتطويل
    .replace(/[أإآ]/g, 'ا')
    .replace(/ة/g, 'ه')
    .replace(/ى/g, 'ي')
    .replace(/\s+/g, ' ')
    .trim();

const RULES = [
  ['cancelled', /ملغي|الغاء|الغي|ملغا/],
  // «راجع» أول الكلمة: «قيد المراجعة» ليست راجعة
  ['returned', /(?:^| )(?:ال)?(?:راجع|مرتجع)|ارجاع|استرجاع|رجع للتاجر|اعيد للتاجر/],
  ['issue', /مؤجل|تاجيل|لا يرد|لايرد|مغلق|رفض|جزئي|مشكله|تغيير|خطا|غير صحيح|معلق|لم يتم|متعذر|لا يمكن/],
  ['delivered', /تم التسليم|تم تسليم|سلم للزبون|سلمت|(?:^| )واصل(?: |$)|تم التوصيل|استلمها الزبون/], // «واصل» كلمة وحدها: «التواصل» ليست تسليماً
];

export function mapStatus(statusId, statusText) {
  const t = norm(statusText);
  for (const [state, re] of RULES) if (re.test(t)) return state;
  if (String(statusId ?? '') === '1') return 'pending';
  return t || statusId != null ? 'out' : 'pending';
}

const LABEL = {
  pending: 'بانتظار المندوب',
  out: 'في الطريق',
  issue: 'فيها مشكلة',
  delivered: 'وصلت',
  returned: 'راجعة',
  cancelled: 'ملغاة',
};
export const stateLabel = (s) => LABEL[s] ?? s;
