// test/inventory/inventory_hub_audit_test.dart
//
// 📦 فحص «إدخال البضاعة» و«المخزون» (p280) — بكود التطبيق نفسه:
//   • الباركود الداخلي: خانة تحقق EAN-13، الصيغة 29+جهاز+تسلسل، عدم التكرار
//     (باركود أساسي ولو لمادة محذوفة، إضافي، رمز مادة)، وتجنّب كود الميزان.
//   • الباركود الداخلي يُقرأ بقارئ المسح (ScanLookup) فور حفظه.
//   • متوسط الكلفة في سندات الإدخال/الإخراج: (الرصيد × الكلفة) يتغيّر بقيمة السطر
//     نفسها التي يقيدها الدفتر، والإلغاء يعيده كما كان.
// التشغيل: flutter test test/inventory/inventory_hub_audit_test.dart

import 'package:alnaser/services/barcode/internal_barcode.dart';
import 'package:alnaser/services/barcode/scan_lookup.dart';
import 'package:alnaser/services/cost_method_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('الباركود الداخلي — صيغة EAN-13', () {
    test('خانة التحقق تطابق المعيار (أمثلة GS1 معروفة)', () {
      expect(InternalBarcode.checkDigit('400638133393'), 1);
      expect(InternalBarcode.checkDigit('590123412345'), 7);
      expect(InternalBarcode.isValidEan13('4006381333931'), isTrue);
      expect(InternalBarcode.isValidEan13('4006381333932'), isFalse);
      expect(InternalBarcode.isValidEan13('400638133393'), isFalse); // 12 خانة
      expect(InternalBarcode.isValidEan13('40063813339a1'), isFalse);
    });

    test('الصيغة: 29 + رقم الجهاز (3) + تسلسل (7) + تحقق', () {
      final c = InternalBarcode.compose(1, 1);
      expect(c, '2900100000017');
      expect(c.length, 13);
      expect(InternalBarcode.isValidEan13(c), isTrue);
      expect(InternalBarcode.isInternal(c), isTrue);
      expect(InternalBarcode.compose(999, 123), '2999900001232');
      expect(InternalBarcode.slotOf(1001), 1);
      expect(() => InternalBarcode.compose(1000, 1), throwsArgumentError);
      expect(() => InternalBarcode.compose(1, 0), throwsArgumentError);
    });

    test('تصادم الميزان: يُرفض الرمز الذي يقرؤه الميزان كمادة موزونة معرّفة', () {
      // البادئة 2، كود 5 خانات، قيمة 5: '2900100001007' ⇒ كود 90010 وقيمة 00010
      final c = InternalBarcode.compose(1, 100);
      expect(c, '2900100001007');
      expect(
          InternalBarcode.collidesWithScale(c, scalePrefix: '2', pluLength: 5, valueLength: 5, scaleCodes: {90010}),
          isTrue);
      expect(
          InternalBarcode.collidesWithScale(c, scalePrefix: '2', pluLength: 5, valueLength: 5, scaleCodes: {12}),
          isFalse);
      // قيمة صفرية لا يقرؤها الميزان: التسلسل 1 ⇒ القيمة 00000
      expect(
          InternalBarcode.collidesWithScale(InternalBarcode.compose(1, 1),
              scalePrefix: '2', pluLength: 5, valueLength: 5, scaleCodes: {90010}),
          isFalse);
      // بادئة ميزان أخرى
      expect(
          InternalBarcode.collidesWithScale(c, scalePrefix: '21', pluLength: 5, valueLength: 5, scaleCodes: {90010}),
          isFalse);
    });
  });

  group('الباركود الداخلي — التوليد على قاعدة بيانات', () {
    sqfliteFfiInit();
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(singleInstance: false));
      await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, barcode TEXT, is_deleted INTEGER DEFAULT 0)');
      await db.execute(
          'CREATE TABLE product_details (product_id INTEGER, item_code TEXT, min_role TEXT, is_scale_item INTEGER, scale_code TEXT)');
      await db.execute('CREATE TABLE product_barcodes (product_id INTEGER, barcode TEXT UNIQUE)');
    });
    tearDown(() => db.close());

    test('أول رمز للجهاز، ثم التالي بعد أعلى تسلسل مستعمل', () async {
      expect(await InternalBarcode.next(db, slot: 1), InternalBarcode.compose(1, 1));
      await db.insert('products', {'id': 1, 'name': 'أ', 'barcode': InternalBarcode.compose(1, 7)});
      expect(await InternalBarcode.next(db, slot: 1), InternalBarcode.compose(1, 8));
      // جهاز آخر له تسلسله المستقل
      expect(await InternalBarcode.next(db, slot: 2), InternalBarcode.compose(2, 1));
    });

    test('لا يتكرر: باركود مادة محذوفة، باركود إضافي، رمز مادة', () async {
      await db.insert('products', {'id': 1, 'name': 'محذوفة', 'barcode': InternalBarcode.compose(1, 1), 'is_deleted': 1});
      expect(await InternalBarcode.next(db, slot: 1), InternalBarcode.compose(1, 2));
      await db.insert('product_barcodes', {'product_id': 1, 'barcode': InternalBarcode.compose(1, 2)});
      expect(await InternalBarcode.next(db, slot: 1), InternalBarcode.compose(1, 3));
      // رمز مادة يساوي الرمز التالي (لا يدخل في حساب أعلى تسلسل لكنه محجوز)
      await db.insert('product_details', {'product_id': 1, 'item_code': InternalBarcode.compose(1, 3)});
      expect(await InternalBarcode.next(db, slot: 1), InternalBarcode.compose(1, 4));
    });

    test('يتخطّى الرمز الذي يقرؤه الميزان كمادة موزونة معرّفة', () async {
      await db.insert('products', {'id': 9, 'name': 'جبن'});
      await db.insert('product_details', {'product_id': 9, 'is_scale_item': 1, 'scale_code': '90010'});
      // آخر تسلسل مستعمل 99 ⇒ 100..999999 كلها تُقرأ ككود الميزان 90010 بقيمة موجبة ⇒ تُتخطّى
      await db.insert('products', {'id': 1, 'name': 'أ', 'barcode': InternalBarcode.compose(1, 99)});
      final c = await InternalBarcode.next(db, slot: 1);
      expect(c, InternalBarcode.compose(1, 1000000));
      expect(
          InternalBarcode.collidesWithScale(c,
              scalePrefix: '2', pluLength: 5, valueLength: 5, scaleCodes: {90010}),
          isFalse);
    });

    test('الرمز المولَّد بعد حفظه يُقرأ بالمسح (ScanLookup) للمادة نفسها', () async {
      final c = await InternalBarcode.next(db, slot: 1);
      await db.insert('products', {'id': 5, 'name': 'مادة بلا باركود سابقاً', 'barcode': c});
      expect(await ScanLookup.ids(db, c, isAdmin: true), [5]);
    });
  });

  group('متوسط الكلفة في سندات الإدخال/الإخراج = الدفتر', () {
    test('إدخال بكلفة مختلفة ثم إلغاؤه: القيمة تتحرك بقيمة السطر وتعود', () {
      const stock = 10.0, cost = 1000.0;
      // سند إدخال 5 × 1600 (القيد: +8000 على المخزون)
      final avg = CostMethodPolicy.average(stock: stock, cost: cost, qty: 5, newCost: 1600);
      expect(avg, closeTo(1200, 1e-9));
      expect((stock + 5) * avg - stock * cost, closeTo(5 * 1600, 1e-6));
      // إلغاؤه: يخرج 5 بكلفته ⇒ تعود الكلفة 1000
      final back = CostMethodPolicy.averageWithout(stock: stock + 5, cost: avg, qty: 5, unitCost: 1600);
      expect(back, closeTo(1000, 1e-9));
    });

    test('سند إخراج بكلفة غير المتوسط: الباقي × الكلفة = القيمة − قيمة السطر', () {
      const stock = 20.0, cost = 500.0;
      final next = CostMethodPolicy.averageWithout(stock: stock, cost: cost, qty: 4, unitCost: 700)!;
      expect((stock - 4) * next, closeTo(stock * cost - 4 * 700, 1e-6));
      // إلغاء الإخراج: يعود 4 × 700 ⇒ الكلفة كما كانت
      final back = CostMethodPolicy.average(stock: stock - 4, cost: next, qty: 4, newCost: 700);
      expect(back, closeTo(500, 1e-9));
    });

    test('إخراج كامل الرصيد: لا يُعكس (تبقى الكلفة)', () {
      expect(CostMethodPolicy.averageWithout(stock: 3, cost: 100, qty: 3, unitCost: 100), isNull);
    });
  });
}
