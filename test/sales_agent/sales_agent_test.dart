// test/sales_agent/sales_agent_test.dart
//
// 🛍️ الموظف الذكي (جانب البرنامج): مفاتيح الروابط مطابقة لخادم السحابة (الأمثلة نفسها في
// cloud/sales_agent/test/unit.test.js)، ورفع ما تغيّر فقط، والطلبات مسودات.
// التشغيل: flutter test test/sales_agent/sales_agent_test.dart

import 'package:alnaser/sales_agent/link_key.dart';
import 'package:alnaser/sales_agent/sales_agent_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('مفاتيح الروابط = خادم السحابة', () {
    expect(linkKeyOf('https://www.tiktok.com/@shop/video/7310123456789012345?is_from_webapp=1'), 'tiktok:7310123456789012345');
    expect(linkKeyOf('https://www.instagram.com/reel/Cx1Ab_9z/?igsh=abc'), 'instagram:Cx1Ab_9z');
    expect(linkKeyOf('https://instagram.com/p/DAbCdEf/'), 'instagram:DAbCdEf');
    expect(linkKeyOf('https://www.facebook.com/shop/videos/123456789012/'), 'facebook:123456789012');
    expect(linkKeyOf('https://m.facebook.com/watch/?v=9876543210'), 'facebook:9876543210');
    expect(linkKeyOf('https://example.com/x'), isNull);
    expect(isShortLink('https://vm.tiktok.com/ZMabc/'), isTrue);
    expect(isShortLink('https://www.tiktok.com/@s/video/7310123456789012345'), isFalse);
    expect(linkPlatform('instagram:Cx1'), 'instagram');
  });

  test('الفرق: الجديد والمعدّل والمحذوف فقط', () {
    final a = {'id': 1, 'name': 'سماعة', 'retail': 15000, 'qty': 3};
    final b = {'id': 2, 'name': 'شاحن', 'retail': 12000, 'qty': 1};
    final d1 = SalesAgentStore.diff([a, b], {});
    expect(d1.changed.length, 2);
    final pushed = d1.fps;
    expect(SalesAgentStore.diff([a, b], pushed).changed, isEmpty, reason: 'لا تغيير = لا رفع');
    final d3 = SalesAgentStore.diff([{...a, 'qty': 2}], pushed);
    expect(d3.changed.map((p) => p['id']), [1], reason: 'تغيّر الكمية يُرفع');
    expect(d3.deleted, [2], reason: 'مادة اختفت = حذف');
  });

  test('القاعدة: كاتالوج، روابط، بصمات، طلبات مسودة', () async {
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT)');
    await db.execute('''CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, unit TEXT, unit_price REAL, price1 REAL,
        price2 REAL, stock_quantity REAL, category_id INTEGER, barcode TEXT, is_deleted INTEGER DEFAULT 0)''');
    await db.insert('categories', {'id': 1, 'name': 'سماعات'});
    await db.insert('products', {'id': 1, 'name': 'سماعة X9', 'unit': 'قطعة', 'unit_price': 14000, 'price1': 15000, 'price2': 13000, 'stock_quantity': 25, 'category_id': 1});
    await db.insert('products', {'id': 2, 'name': 'كيبل', 'unit_price': 3000, 'price1': 0, 'stock_quantity': 0});
    await db.insert('products', {'id': 3, 'name': 'قديم', 'price1': 1, 'is_deleted': 1});

    final cat = await SalesAgentStore.currentCatalog(db);
    expect(cat.map((p) => p['id']), [1, 2], reason: 'المحذوفة لا تُرفع');
    expect([cat[0]['retail'], cat[0]['wholesale'], cat[0]['category'], cat[1]['retail']], [15000, 13000, 'سماعات', 3000]);

    expect(await SalesAgentStore.addLink(db, 1, 'https://www.tiktok.com/@s/video/7310000000000000001'), isNull);
    expect(await SalesAgentStore.addLink(db, 2, 'https://www.tiktok.com/@s/video/7310000000000000001?x=1'), 'هذا المنشور مربوط بمادة أخرى');
    expect(await SalesAgentStore.addLink(db, 2, 'https://example.com'), isNotNull);
    expect((await SalesAgentStore.links(db)).single['product_name'], 'سماعة X9');

    final d = SalesAgentStore.diff(cat, await SalesAgentStore.pushedFingerprints(db));
    await SalesAgentStore.markPushed(db, d.fps, d.deleted);
    expect(SalesAgentStore.diff(cat, await SalesAgentStore.pushedFingerprints(db)).changed, isEmpty);

    // الأسماء الأخرى: تُنظف، تُرفع مع المادة، وتغيّرها يعيد رفع المادة فقط
    expect(SalesAgentStore.splitAliases(' هدفون ,سماعه، سماعه\n  Headphones '), ['هدفون', 'سماعه', 'Headphones']);
    await SalesAgentStore.setAliases(db, 1, 'هدفون، سماعة اذن');
    expect(await SalesAgentStore.aliasesOf(db, 1), 'هدفون، سماعة اذن');
    final cat2 = await SalesAgentStore.currentCatalog(db);
    expect(cat2[0]['aliases'], 'هدفون، سماعة اذن');
    expect(SalesAgentStore.diff(cat2, await SalesAgentStore.pushedFingerprints(db)).changed.map((p) => p['id']), [1]);
    expect((await SalesAgentStore.allAliases(db)).single['product_name'], 'سماعة X9');
    await SalesAgentStore.setAliases(db, 1, '  ');
    expect(await SalesAgentStore.aliasesOf(db, 1), '');

    await SalesAgentStore.saveOrders(db, [
      {'id': 5, 'platform': 'facebook', 'customer_name': 'علي', 'phone': '0770', 'items': [{'id': 1, 'qty': 2, 'unit_price': 15000}]},
    ]);
    await SalesAgentStore.saveOrders(db, [{'id': 5, 'customer_name': 'مكرر', 'items': []}]);
    expect(await SalesAgentStore.lastOrderId(db), 5);
    expect(await SalesAgentStore.openOrdersCount(db), 1);
    await SalesAgentStore.setOrderStatus(db, 5, 'done');
    expect(await SalesAgentStore.openOrdersCount(db), 0);
    expect((await db.query('sqlite_master', where: "name = 'invoices'")), isEmpty, reason: 'لا فواتير');
    await db.close();
  });
}
