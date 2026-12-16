// lib/erp/delivery/delivery_postings.dart
//
// 📒 قيود التوصيل في سجل الديون بعد كل تسوية (الترتيب يجعل حساب الشركة يتصفّر):
//   1) نقل الدين: فاتورة «الوسيط» المسلَّمة دينٌ على الزبون، لكن الزبون دفع للمندوب، فصارت الشركة
//      هي المدينة لك. معاملتان: الزبون − المبلغ، الشركة + المبلغ؛ وطرفاهما في الدفتر على حساب
//      «ديون منقولة إلى شركات التوصيل» الذي يتصفّر دائماً.
//   2) أجور يتحملها المحل: تُنزَل من دين الشركة وتُرحَّل مصروف «أجور شركات التوصيل».
//   3) وصل قبض بالصافي (شاشة الوصل) ⇒ رصيد الشركة صفر.
// كل معاملة بمعرّف محجوز قبل تسجيلها ⇒ انقطاع في المنتصف ثم إعادة لا يكرر شيئاً.
// لا شيء هنا يُرسل للإنترنت.

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;
import 'package:uuid/uuid.dart';

import '../debts/customer_money.dart' show CustomerTxKind;
import '../erp_common.dart';
import 'delivery_models.dart';
import 'delivery_store.dart';

/// يسجّل معاملة على حساب في سجل الديون (المسار الأصلي CustomerMoney.post). [amount] بالدينار وبإشارته.
typedef PostCustomerTx = Future<String> Function({
  required int customerId,
  required double amount,
  required CustomerTxKind kind,
  required String note,
  required DateTime date,
  required String refType,
  required int refId,
  required String presetUuid,
});

/// ما ينتظر التسجيل على حسابات الشركة وزبائنها.
class PendingPostings {
  const PendingPostings(this.transfers, this.fees);
  final List<({int orderId, int settlementId, int customerId, int amountFils, String invoiceNumber, DateTime at})> transfers;
  final List<({int id, int feeFils, DateTime settledAt})> fees;

  bool get isEmpty => transfers.isEmpty && fees.isEmpty;
  int get transferFils => transfers.fold(0, (s, t) => s + t.amountFils);
  int get feeFils => fees.fold(0, (s, f) => s + f.feeFils);
}

class DeliveryPostings {
  DeliveryPostings({DeliveryStore? store, required this.post, String Function()? newUuid})
      : store = store ?? DeliveryStore(),
        _uuid = newUuid ?? (() => const Uuid().v4());

  final DeliveryStore store;
  final PostCustomerTx post;
  final String Function() _uuid;

  /// اسم حساب «الوسيط» في سجل الديون حين يُنشأ تلقائياً.
  static const waseetAccountName = 'الوسيط — شركة توصيل';

  Future<PendingPostings> pending(int companyId) async =>
      PendingPostings(await store.pendingTransfers(companyId), await store.unpostedFees(companyId));

  /// يسجّل كل ما ينتظر: نقل الديون أولاً ثم الأجور. يعيد عدد المعاملات المسجّلة الآن.
  /// خطأ في معاملة يوقف ما بعدها (والمسجّل قبلها يبقى، والإعادة تكمل من حيث توقفت).
  Future<int> postAll(DeliveryCompany c) async {
    final account = c.customerId;
    if (account == null) throw ErpException('اربط ${c.name} بحساب في سجل الديون أولاً');
    final p = await pending(c.id!);
    var n = 0;
    for (final t in p.transfers) {
      if (t.customerId == account) throw ErpException('حساب الزبون هو حساب الشركة نفسه — فاتورة ${t.invoiceNumber}');
      final inv = t.invoiceNumber.isEmpty ? '#${t.orderId}' : t.invoiceNumber;
      final amount = fromFils(t.amountFils);
      await post(
        customerId: t.customerId,
        amount: -amount,
        kind: CustomerTxKind.deliveryTransfer,
        note: 'فاتورة $inv سُلّمت عبر ${c.name} ودفعها الزبون للمندوب — انتقل دينها إلى الشركة',
        date: t.at,
        refType: 'delivery_order',
        refId: t.orderId,
        presetUuid: await store.transferUuid(t.orderId, 'out_uuid', _uuid),
      );
      await post(
        customerId: account,
        amount: amount,
        kind: CustomerTxKind.deliveryTransfer,
        note: 'فاتورة $inv سلّمتها الشركة وقبضت مبلغها من الزبون',
        date: t.at,
        refType: 'delivery_order',
        refId: t.orderId,
        presetUuid: await store.transferUuid(t.orderId, 'in_uuid', _uuid),
      );
      n += 2;
    }
    for (final f in p.fees) {
      await post(
        customerId: account,
        amount: -fromFils(f.feeFils),
        kind: CustomerTxKind.deliveryFee,
        note: 'أجور توصيل ${c.name} يتحملها المحل — تسوية رقم ${f.id}',
        date: f.settledAt,
        refType: 'delivery_settlement',
        refId: f.id,
        presetUuid: await store.feeTxUuid(f.id, _uuid),
      );
      n++;
    }
    return n;
  }

  /// يربط شركة «الوسيط» بحساب في سجل الديون إن لم تكن مربوطة: حساب بالاسم نفسه إن وُجد،
  /// وإلا يُنشأ عبر [create] (المسار الأصلي لإضافة عميل). الشركات اليدوية يربطها المستخدم بنفسه.
  Future<DeliveryCompany> ensureAccount(
      DeliveryCompany c, DatabaseExecutor db, Future<int> Function(String name) create) async {
    if (c.customerId != null || !c.isWaseet) return c;
    final r = await db.query('customers',
        columns: ['id'], where: 'name = ? AND COALESCE(is_deleted, 0) = 0', whereArgs: [waseetAccountName], orderBy: 'id', limit: 1);
    final id = r.isNotEmpty ? (r.first['id'] as num).toInt() : await create(waseetAccountName);
    final linked = c.copyWith(customerId: id);
    await store.saveCompany(linked);
    return linked;
  }
}
