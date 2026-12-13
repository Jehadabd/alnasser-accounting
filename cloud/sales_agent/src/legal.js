// 📄 صفحات عامة تطلبها ميتا قبل نشر التطبيق: سياسة الخصوصية وشروط الخدمة.
//
//   GET /privacy   سياسة الخصوصية (عربي + English)
//   GET /terms     شروط الخدمة (عربي + English)
//
// نص ثابت بلا بيانات من القاعدة. عدّل CONTACT إن تغيّر بريد التواصل.

const CONTACT = 'jehad.dev2001@gmail.com';
const UPDATED = '2026-12-13';

const STYLE = `body{font-family:system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif;background:#f5f7fb;color:#1e293b;margin:0;line-height:1.8}
main{max-width:760px;margin:0 auto;padding:28px 20px 60px}
h1{color:#0f3460;font-size:26px;margin:0 0 4px}h2{color:#0f3460;font-size:18px;margin:26px 0 6px}
.muted{color:#64748b;font-size:14px}section{background:#fff;border:1px solid #e2e8f0;border-radius:16px;padding:8px 22px 18px;margin-top:18px}
ul{padding-inline-start:22px}a{color:#0f3460}`;

function page(title, ar, en) {
  return `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title><style>${STYLE}</style></head>
<body><main>
<section dir="rtl" lang="ar">${ar}</section>
<section dir="ltr" lang="en">${en}</section>
</main></body></html>`;
}

const PRIVACY_AR = `<h1>سياسة الخصوصية</h1><p class="muted">الموظف الذكي للمبيعات (alnsser) • آخر تحديث ${UPDATED}</p>
<p>هذه الخدمة تساعد المحلات على الرد على رسائل زبائنها وتعليقاتهم في فيسبوك وإنستغرام وواتساب. توضح هذه الصفحة ما نجمعه ولماذا وكيف يُحذف.</p>
<h2>ما الذي نجمعه</h2><ul>
<li>من صاحب المحل: اسم الصفحة أو الحساب المربوط ورقمه، ورمز الوصول الذي تمنحه ميتا عند الربط.</li>
<li>من زبائن المحل: نص الرسائل والتعليقات المرسلة إلى صفحة المحل، والاسم الظاهر ومعرّف الحساب كما ترسلها ميتا، وما يكتبه الزبون بنفسه عند الطلب مثل رقم الهاتف والعنوان.</li>
<li>بيانات المواد والأسعار التي يرفعها المحل من برنامجه.</li></ul>
<h2>كيف نستخدمها</h2><ul>
<li>لكتابة الرد على الزبون وإرساله باسم المحل، وتسجيل طلبات الزبائن ليراها المحل.</li>
<li>يُرسل نص المحادثة إلى مزوّد الذكاء الاصطناعي الذي يختاره المحل (مثل Groq أو Google Gemini أو OpenRouter) لكتابة الرد فقط.</li>
<li>لا نبيع البيانات، ولا نستخدمها للإعلانات، ولا نشاركها مع أي جهة أخرى غير ما سبق.</li></ul>
<h2>الحماية والاحتفاظ</h2><ul>
<li>رموز الوصول ومفاتيح الخدمات تُحفظ مشفّرة.</li>
<li>تُختصر المحادثات القديمة إلى ملخص وتُحذف رسائلها الأصلية.</li>
<li>عند فك ربط الصفحة أو إلغاء صلاحية التطبيق من إعدادات فيسبوك، يُحذف الربط ورمز الوصول.</li></ul>
<h2>طلب حذف البيانات</h2>
<p>لحذف بياناتك راسلنا على <a href="mailto:${CONTACT}">${CONTACT}</a>، أو أزل التطبيق من إعدادات فيسبوك: «الإعدادات والخصوصية» ثم «تطبيقات ومواقع». نحذف البيانات خلال 30 يوماً من الطلب.</p>
<h2>التواصل</h2><p><a href="mailto:${CONTACT}">${CONTACT}</a></p>`;

const PRIVACY_EN = `<h1>Privacy Policy</h1><p class="muted">Sales Agent (alnsser) • Last updated ${UPDATED}</p>
<p>This service helps shops reply to their customers' messages and comments on Facebook, Instagram and WhatsApp. This page explains what we collect, why, and how it is deleted.</p>
<h2>What we collect</h2><ul>
<li>From the shop owner: the name and ID of the linked Page or account, and the access token Meta grants when linking.</li>
<li>From the shop's customers: the text of messages and comments sent to the shop's Page, the display name and account ID as provided by Meta, and details the customer types when ordering, such as a phone number and address.</li>
<li>Product and price data the shop uploads from its own software.</li></ul>
<h2>How we use it</h2><ul>
<li>To write and send replies to customers on the shop's behalf, and to record customer orders for the shop.</li>
<li>Conversation text is sent to the AI provider the shop selects (such as Groq, Google Gemini or OpenRouter) only to generate the reply.</li>
<li>We do not sell data, use it for advertising, or share it with anyone other than the above.</li></ul>
<h2>Security and retention</h2><ul>
<li>Access tokens and service keys are stored encrypted.</li>
<li>Older conversations are condensed into a summary and their original messages are deleted.</li>
<li>When a Page is unlinked, or the app is removed from Facebook settings, the link and access token are deleted.</li></ul>
<h2>Data deletion</h2>
<p>To delete your data, email <a href="mailto:${CONTACT}">${CONTACT}</a>, or remove the app in Facebook under Settings &amp; privacy, then Apps and websites. We delete data within 30 days of the request.</p>
<h2>Contact</h2><p><a href="mailto:${CONTACT}">${CONTACT}</a></p>`;

const TERMS_AR = `<h1>شروط الخدمة</h1><p class="muted">الموظف الذكي للمبيعات (alnsser) • آخر تحديث ${UPDATED}</p><ul>
<li>الخدمة ترد على زبائن المحل آلياً بالاعتماد على المواد والأسعار والمعلومات التي يرفعها المحل، والمحل مسؤول عن صحتها.</li>
<li>الردود يكتبها نموذج ذكاء اصطناعي وقد تخطئ. يستطيع المحل إيقاف الرد الآلي أو مراجعة ردود التعليقات قبل إرسالها في أي وقت.</li>
<li>الطلبات المسجّلة مسودات فقط، ولا تُعد بيعاً حتى يؤكدها المحل.</li>
<li>يلتزم المحل بسياسات ميتا، ولا يستخدم الخدمة لرسائل مزعجة أو مضللة.</li>
<li>قد نوقف الخدمة أو نعدّلها، وننشر أي تغيير على هذه الصفحة.</li>
<li>للتواصل: <a href="mailto:${CONTACT}">${CONTACT}</a></li></ul>`;

const TERMS_EN = `<h1>Terms of Service</h1><p class="muted">Sales Agent (alnsser) • Last updated ${UPDATED}</p><ul>
<li>The service replies to a shop's customers automatically, based on the products, prices and information the shop uploads. The shop is responsible for their accuracy.</li>
<li>Replies are written by an AI model and may contain mistakes. The shop can pause automatic replies, or review comment replies before they are sent, at any time.</li>
<li>Recorded orders are drafts only, and are not a sale until the shop confirms them.</li>
<li>The shop must follow Meta's policies and must not use the service for spam or misleading messages.</li>
<li>We may change or suspend the service, and will post any change on this page.</li>
<li>Contact: <a href="mailto:${CONTACT}">${CONTACT}</a></li></ul>`;

const HEADERS = {
  'content-type': 'text/html; charset=utf-8',
  'cache-control': 'public, max-age=3600',
  'x-content-type-options': 'nosniff',
  'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'",
};

/** يعيد صفحة قانونية لـ GET /privacy أو /terms، أو null لغيرهما. */
export function legalPage(request, url) {
  if (request.method !== 'GET' && request.method !== 'HEAD') return null;
  if (url.pathname === '/privacy') return new Response(page('سياسة الخصوصية • Privacy Policy', PRIVACY_AR, PRIVACY_EN), { headers: HEADERS });
  if (url.pathname === '/terms') return new Response(page('شروط الخدمة • Terms of Service', TERMS_AR, TERMS_EN), { headers: HEADERS });
  return null;
}
