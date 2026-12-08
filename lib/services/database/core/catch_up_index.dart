// lib/services/database/core/catch_up_index.dart
//
// ⏱️ «التدارك عند كل تشغيل» بلا مرور على الجدول كله.
//
// عند كل فتح للقاعدة تبحث خطوات قديمة عن صفوف ناقصة لتكملها (أعمدة المبلغ بالفلس،
// معرّف المادة في بنود قديمة، هوية معاملات قديمة). شرط البحث كان يُقرأ على كل صفوف
// الجدول في كل تشغيل: مع 20 سنة (1.5 مليون بند) ثوانٍ قبل ظهور البرنامج.
//
// الحل هندسة قواعد بيانات بحتة، بلا أي تغيير في المنطق أو النتائج:
// فهرس جزئي (Partial Index) بالشرط نفسه حرفياً. الفهرس لا يحوي إلا الصفوف التي
// تحقق الشرط (أي التي تحتاج تداركاً — عادة صفر)، فيقرأ SQLite الفهرس الصغير بدل
// الجدول. كل صف جديد ناقص يدخل الفهرس تلقائياً لحظة كتابته، من أي مسار.
// الاستعلام والفهرس يُبنيان من النص نفسه هنا، فلا يمكن أن يختلفا.
// اسم الفهرس يحمل بصمة الشرط: تغيير الشرط = فهرس جديد مطابق.

import 'package:sqflite/sqflite.dart';

class CatchUpIndex {
  CatchUpIndex._();

  /// بصمة قصيرة ثابتة (FNV-1a 32) لنص الشرط.
  static String _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  static String nameFor(String table, String where) => 'pix_cu_${table}_${_hash(where)}';

  /// ينشئ الفهرس الجزئي إن لم يوجد. عمود ناقص في قاعدة قديمة ⇒ لا فهرس (والاستعلام
  /// يعمل كما كان، بمرور كامل).
  static Future<bool> ensure(DatabaseExecutor db, String table, String where) async {
    try {
      await db.execute('CREATE INDEX IF NOT EXISTS ${nameFor(table, where)} ON $table(id) WHERE $where');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// `UPDATE table SET set WHERE where` عبر الفهرس الجزئي للشرط نفسه.
  static Future<int> update(DatabaseExecutor db, String table, String set, String where) async {
    await ensure(db, table, where);
    return db.rawUpdate('UPDATE $table SET $set WHERE $where');
  }
}
