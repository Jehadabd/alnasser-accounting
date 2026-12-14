// معلومات المحل عند الموظف = معلومات الشركة في الإعدادات، والروابط المختصرة تُفك إلى مفتاح ثابت.
import 'package:alnaser/models/app_settings.dart';
import 'package:alnaser/models/invoice_design_settings.dart';
import 'package:alnaser/sales_agent/company_info.dart';
import 'package:alnaser/sales_agent/link_key.dart';
import 'package:alnaser/sales_agent/short_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('الاسم بلا تطويل، الهواتف بتسمياتها، والنشاط من الوصف', () {
    final s = AppSettings(
      companyDescription: '  لتجارة المواد   الكهربائية ',
      invoiceDesign: const InvoiceDesignSettings(
        companyName: 'الــــــنــــــاصــــــر',
        companyAddress: 'الموصل - الجدعة',
        phoneNumbers: ['07701234567', '', '07801234567'],
        phoneLabels: ['كهربائيات', '', ''],
      ),
    );
    final i = CompanyInfo.fromSettings(s);
    expect(i.shopName, 'الناصر');
    expect(i.about, 'لتجارة المواد الكهربائية');
    expect(i.address, 'الموصل - الجدعة');
    expect(i.phones, 'كهربائيات: 07701234567، 07801234567');
    expect(i.toSettings().keys.toSet(), {'shopName', 'address', 'phones', 'about', 'sellOutOfStock'});
    expect(i.sellOutOfStock, isFalse);
  });

  test('«السماح ببيع المنتجات النافذة» يصل للموظف ويغيّر البصمة فيُرسل', () {
    final off = CompanyInfo.fromSettings(AppSettings(invoiceDesign: const InvoiceDesignSettings(companyName: 'م')));
    final on = CompanyInfo.fromSettings(AppSettings(allowNegativeStock: true, invoiceDesign: const InvoiceDesignSettings(companyName: 'م')));
    expect(on.toSettings()['sellOutOfStock'], isTrue);
    expect(off.toSettings()['sellOutOfStock'], isFalse);
    expect(on.signature == off.signature, isFalse);
  });

  test('بلا هواتف في تصميم القائمة: الأرقام القديمة', () {
    final s = AppSettings(phoneNumbers: const ['0770', ' '], invoiceDesign: const InvoiceDesignSettings(companyName: 'م'));
    expect(CompanyInfo.fromSettings(s).phones, '0770');
  });

  test('البصمة تتغير بتغير أي حقل فقط', () {
    const a = CompanyInfo(shopName: 'أ', address: 'ب', phones: 'ج', about: 'د');
    const b = CompanyInfo(shopName: 'أ', address: 'ب', phones: 'ج', about: 'د');
    const c = CompanyInfo(shopName: 'أ', address: 'ب2', phones: 'ج', about: 'د');
    expect(a.signature, b.signature);
    expect(a.signature == c.signature, isFalse);
  });

  test('رابط منشور pfbid ومفتاح og:url من صفحة المشاركة', () {
    expect(linkKeyOf('https://www.facebook.com/alnasser/posts/pfbid0abcdefghijklmnop'), 'facebookpfbid:pfbid0abcdefghijklmnop');
    expect(linkPlatform('facebookpfbid:pfbid0abc'), 'facebook');
    expect(linkKeyOf('https://www.facebook.com/share/p/BBB/'), 'facebookshare:BBB');
    expect(pageUrlOf('<meta property="og:url" content="https://www.facebook.com/reel/1234567890">'), 'https://www.facebook.com/reel/1234567890');
    expect(pageUrlOf('<link rel="canonical" href="https://www.instagram.com/reel/Cx1Ab_9z/">'), 'https://www.instagram.com/reel/Cx1Ab_9z/');
    expect(pageUrlOf('<p>login</p>'), isNull);
  });
}
