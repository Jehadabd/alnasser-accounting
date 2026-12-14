// lib/sales_agent/company_info.dart
//
// 🏢 معلومات المحل التي يعرّف بها الموظف الذكي نفسه = معلومات الشركة في إعدادات البرنامج
// (تصميم القائمة: الاسم، العنوان، الهواتف، ووصف النشاط). مصدر واحد للحقيقة: من يغيّرها في
// الإعدادات تتغير عند الموظف مع المزامنة القادمة، بلا حقول مكررة يُنسى تحديثها.
// ما ليس في معلومات الشركة (الدوام، التوصيل، الدفع، معلومات إضافية) يبقى في شاشة الموظف.
// ومعها «السماح ببيع المنتجات النافذة» (الفاتورة والطباعة): المحل الذي يبيع بلا متابعة كمية
// لا يقول موظفه «ماكو» لمادة كميتها 0.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_settings.dart';
import '../services/settings_manager.dart';

class CompanyInfo {
  const CompanyInfo({
    required this.shopName,
    required this.address,
    required this.phones,
    required this.about,
    this.sellOutOfStock = false,
  });

  final String shopName;
  final String address;
  final String phones;
  final String about;

  /// «السماح ببيع المنتجات النافذة»: كل مادة تُعتبر متوفرة عند الموظف مهما كانت كميتها.
  final bool sellOutOfStock;

  static const _kSig = 'sales_agent_company_sig';

  /// الحقول كما تُرسل للخادم (نفس أسماء إعدادات الموظف).
  Map<String, Object> toSettings() =>
      {'shopName': shopName, 'address': address, 'phones': phones, 'about': about, 'sellOutOfStock': sellOutOfStock};

  bool get isEmpty => shopName.isEmpty && address.isEmpty && phones.isEmpty && about.isEmpty;

  /// يبني المعلومات من الإعدادات. اسم الشركة في القائمة مزخرف بالتطويل («الــنــاصــر»)،
  /// والموظف يكتبه للزبون بلا تطويل. الهواتف من تصميم القائمة (بتسمياتها)، وإلا القديمة.
  static CompanyInfo fromSettings(AppSettings s) {
    final d = s.invoiceDesign;
    final phones = d.labeledPhones.isNotEmpty ? d.labeledPhones.take(4).toList() : s.phoneNumbers.where((p) => p.trim().isNotEmpty).take(4).toList();
    return CompanyInfo(
      shopName: clean(d.companyName),
      address: clean(d.companyAddress),
      phones: phones.map(clean).where((p) => p.isNotEmpty).join('، '),
      about: clean(s.companyDescription),
      sellOutOfStock: s.allowNegativeStock,
    );
  }

  /// يزيل التطويل (ـ) والمسافات الزائدة، ويقص إلى حد الخادم (200 حرف).
  static String clean(String v) {
    final t = v.replaceAll('ـ', '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > 200 ? t.substring(0, 200) : t;
  }

  static Future<CompanyInfo> read() async => fromSettings(await SettingsManager.getAppSettings());

  /// بصمة ما أُرسل آخر مرة: لا يُرسل شيء إن لم تتغير معلومات الشركة.
  String get signature => jsonEncode(toSettings());

  static Future<bool> changedSinceLastPush(CompanyInfo info) async =>
      (await SharedPreferences.getInstance()).getString(_kSig) != info.signature;

  static Future<void> markPushed(CompanyInfo info) async =>
      (await SharedPreferences.getInstance()).setString(_kSig, info.signature);
}
