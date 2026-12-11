# 🛍️ الموظف الذكي للمبيعات (Cloudflare Worker)

يرد على زبائن **فيسبوك ماسنجر، إنستغرام، واتساب** باسم المحل 24 ساعة، حتى والحاسبة مطفأة.
الأسعار والتوفر من مواد البرنامج (تُرفع تلقائياً)، والطلبات تنزل للبرنامج **مسودات** بانتظار موافقتك.

## البنية
```
ميتا (FB/IG/WA) ──webhook──▶ Worker ──▶ D1 (كاتالوج، محادثات، طلبات)
                                │  └──▶ نموذج الذكاء (Gemini / Groq / OpenRouter) + أدوات بحث
برنامج الحاسبة ──License──▶ /api/v1 (رفع المواد والروابط، سحب الطلبات، تجربة)
                                └──▶ تيليجرام (تنبيه طلب جديد / زبون يطلب موظفاً)
```
- **الهوية:** ترخيص البرنامج الموقَّع نفسه (Ed25519). مسموح للمالك، ولمن فُتح له «الذكاء» أو «المزامنة».
- **الأسرار** (رموز ميتا، مفاتيح الذكاء، بوت تيليجرام) مشفّرة AES-GCM في القاعدة بـ `ENC_KEY`.
- **توفير التوكنات:** لا كاتالوج في التعليمات؛ بحث عند الحاجة (6 مواد)، ذاكرة = آخر 8 رسائل + ملخص،
  الرابط المسجّل يُطابق بلا نموذج، وحد يومي لكل محل.

## النشر (مرة واحدة، مجاني بلا بطاقة)
```bash
cd cloud/sales_agent
npx wrangler login
npx wrangler d1 create sales_agent          # انسخ database_id إلى wrangler.toml
npx wrangler d1 migrations apply sales_agent --remote
npx wrangler secret put ENC_KEY             # 64 حرف hex:  node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
npx wrangler secret put META_APP_SECRET     # App Secret من لوحة تطبيق ميتا
npx wrangler secret put META_VERIFY_TOKEN   # أي نص تختاره، وتكتبه نفسه في لوحة ميتا
npx wrangler secret put META_APP_ID         # App ID (ليميّز ردودنا عن رد صاحب المحل اليدوي)
npx wrangler deploy
```
ثم في لوحة تطبيق ميتا ← Webhooks: الرابط `https://<worker>/webhooks/meta` والرمز `META_VERIFY_TOKEN`،
واشترك في `messages` (و`messaging_postbacks`, `message_echoes`) للصفحة وإنستغرام وواتساب.

## الاختبارات
```bash
npm test     # node:test بلا اعتماديات (D1 مزيف فوق node:sqlite، نموذج وميتا مزيفان)
```

## غير مدعوم بعد
- **تيك توك:** المنصة محجوزة في القنوات؛ المحوّل يُكتب بعد موافقة تيك توك على صلاحية الرسائل.
- **مطابقة صورة الزبون بصور المواد:** الآن النموذج يصف الصورة ويبحث بالاسم، ويسأل إن لم يتأكد.
