// lib/services/database/dao/transaction_dao.dart
// عمليات CRUD للمعاملات المالية

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite/sqflite.dart';
import '../../../models/transaction.dart';
import '../../../models/customer.dart';
import '../../../utils/money_calculator.dart';
import '../../../utils/iqd.dart'; // 💵 دنانير صحيحة
import '../core/database_helpers.dart';
import '../business/customer_locking.dart';
import '../business/tx_author.dart';
import '../../sync/sync_security.dart';

/// DAO للمعاملات المالية - عمليات CRUD والأمان
class TransactionDao {
  final Future<Database> Function() getDatabase;
  final LockService lockingService;

  TransactionDao({
    required this.getDatabase,
    required this.lockingService,
  });

  /// إدراج معاملة جديدة مع التحققات الأمنية
  Future<int> insertTransaction(DebtTransaction transaction) async {
    final db = await getDatabase();
    
    // 🔒 الحصول على قفل للعميل
    final lockResult = await lockingService.acquireLock(resourceType: 'customer', resourceId: transaction.customerId);
    if (!lockResult.success) {
      throw Exception(lockResult.message ?? 'فشل الحصول على قفل العميل - يرجى المحاولة مرة أخرى');
    }
    
    try {
      // 🛡️ تفعيل الكتابة الفورية للقرص (أعلى مستوى أمان)
      // هذا يضمن أن البيانات تُكتب فعلياً على القرص قبل إرجاع النتيجة
      await db.rawQuery('PRAGMA synchronous = FULL');
      
      final result = await db.transaction((txn) async {
        // 🔒 0. فحص UUID لمنع المعاملات المكررة (حماية إضافية)
        if (transaction.transactionUuid != null && transaction.transactionUuid!.isNotEmpty) {
          final existingTx = await txn.query(
            'transactions',
            columns: ['id'],
            where: 'transaction_uuid = ?',
            whereArgs: [transaction.transactionUuid],
            limit: 1,
          );
          if (existingTx.isNotEmpty) {
            debugPrint('⚠️ تم اكتشاف معاملة مكررة بنفس UUID: ${transaction.transactionUuid}');
            // إرجاع ID المعاملة الموجودة بدلاً من إضافة مكررة
            return existingTx.first['id'] as int;
          }
        }
        
        // 1. جلب العميل
        final List<Map<String, dynamic>> customerMaps = await txn.query(
          'customers',
          where: 'id = ?',
          whereArgs: [transaction.customerId],
          limit: 1,
        );
        if (customerMaps.isEmpty) {
          throw Exception('لم يتم العثور على العميل');
        }
        final customer = Customer.fromMap(customerMaps.first);

        // 2. 🛡️ الرصيد قبل المعاملة = مجموع المعاملات الفعّالة (مصدر الحقيقة الوحيد).
        //
        // كان الكود يقارن الرصيد المخزّن بـ new_balance_after_transaction لآخر
        // معاملة **بالتاريخ**، ويرمي «خطأ أمني حرج» عند الفرق. لكن المزامنة
        // تُدرج معاملات قديمة التاريخ (سُجّلت أوفلاين على جهاز آخر) فيصبح
        // «آخر صف بالتاريخ» غير آخر صف أُدرج، فيختلف الرقمان دون أي تلف —
        // وكان المستخدم يُمنع من إضافة أي معاملة لهذا العميل.
        // (المحاكاة: tools/sync_sim سيناريو 40)
        final sumRows = await txn.rawQuery(
          'SELECT COALESCE(SUM(amount_changed), 0) AS total FROM transactions '
          'WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
          [transaction.customerId],
        );
        double verifiedBalanceBefore =
            (sumRows.first['total'] as num?)?.toDouble() ?? 0.0;
        if ((verifiedBalanceBefore - customer.currentTotalDebt).abs() > 0.01) {
          debugPrint('🛡️ رصيد العميل ${transaction.customerId} المخزّن '
              '(${customer.currentTotalDebt}) ≠ مجموع معاملاته '
              '($verifiedBalanceBefore) — اعتُمد المجموع');
        }

        // 💵 مبلغ يكتبه المستخدم (لا معاملة فاتورة ولا واردة): دينار صحيح، والنصف
        //    لصالح المحل. استثناء واحد: عميل في رصيده كسر قديم يُقبل منه كسر يجعل
        //    رصيده صحيحاً (Iqd.ledgerAmount) — هكذا يُصفّى الكسر العالق.
        if (transaction.invoiceId == null &&
            (transaction.invoiceSyncUuid ?? '').isEmpty &&
            !transaction.isUploaded) {
          final iqdAmount = Iqd.ledgerAmount(transaction.amountChanged, verifiedBalanceBefore);
          // مبلغ مكتوب صار صفراً بالتقريب (أقل من نصف دينار) = لا معاملة، لا «صفر» صامت
          if (iqdAmount == 0 && transaction.amountChanged.abs() > 0.0001) {
            throw Exception('المبلغ أقل من نصف دينار — المبالغ تُحفظ بالدينار الصحيح');
          }
          if (iqdAmount != transaction.amountChanged) {
            transaction = transaction.copyWith(amountChanged: iqdAmount);
          }
        }
        
        // 3. حساب الرصيد الجديد
        double newBalanceAfterTransaction = MoneyCalculator.add(
          verifiedBalanceBefore, 
          transaction.amountChanged
        );
        
        // 🔒 التحقق المزدوج
        final verification = MoneyCalculator.verifyTransaction(
          balanceBefore: verifiedBalanceBefore,
          amountChanged: transaction.amountChanged,
          expectedBalanceAfter: newBalanceAfterTransaction,
        );
        
        if (!verification.isValid) {
          throw Exception('خطأ في التحقق الحسابي: ${verification.errorMessage}');
        }
        
        // 🔒 حساب Checksum
        final checksum = MoneyCalculator.calculateTransactionChecksum(
          customerId: transaction.customerId,
          amount: transaction.amountChanged,
          balanceBefore: verifiedBalanceBefore,
          balanceAfter: newBalanceAfterTransaction,
          date: transaction.transactionDate,
        );
        
        // 4. تجهيز المعاملة وتوليد المعرفات
        String? newSyncUuid = transaction.syncUuid;
        String? newTxUuid = transaction.transactionUuid;
        
        if ((newSyncUuid == null || newSyncUuid.isEmpty) && 
            (newTxUuid == null || newTxUuid.isEmpty)) {
          final generated = SyncSecurity.generateUuid();
          newSyncUuid = generated;
          newTxUuid = generated;
        } else if (newSyncUuid == null || newSyncUuid.isEmpty) {
          newSyncUuid = newTxUuid;
        } else if (newTxUuid == null || newTxUuid.isEmpty) {
          newTxUuid = newSyncUuid;
        }

        final updatedTransaction = transaction.copyWith(
          balanceBeforeTransaction: verifiedBalanceBefore,
          newBalanceAfterTransaction: newBalanceAfterTransaction,
          syncUuid: newSyncUuid,
          transactionUuid: newTxUuid,
        );
        
        // 5. إدراج المعاملة
        final transactionMap = updatedTransaction.toMap();
        transactionMap['checksum'] = checksum;
        final id = await txn.insert('transactions', await TxAuthor.stamped(txn, transactionMap));

        // 6. تحديث رصيد العميل
        await txn.update(
          'customers',
          {
            'current_total_debt': newBalanceAfterTransaction,
            'last_modified_at': DateTime.now().toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [transaction.customerId],
        );
        
        // 🔒 التحقق بعد الحفظ
        final List<Map<String, dynamic>> verifyCustomer = await txn.query(
          'customers',
          columns: ['current_total_debt'],
          where: 'id = ?',
          whereArgs: [transaction.customerId],
          limit: 1,
        );
        
        if (verifyCustomer.isNotEmpty) {
          final savedBalance = (verifyCustomer.first['current_total_debt'] as num).toDouble();
          if (!MoneyCalculator.areEqual(savedBalance, newBalanceAfterTransaction)) {
            throw Exception(
              'خطأ أمني حرج بعد الحفظ: الرصيد المحفوظ ($savedBalance) '
              '≠ الرصيد المتوقع ($newBalanceAfterTransaction)'
            );
          }
        }

        // 🔗 «الرصيد قبل/بعد» أعلاه يفترض أن المعاملة آخر سطر في كشف العميل. معاملة تاريخها
        //    أقدم من سطر موجود تنزل في منتصف الكشف (وصل قبض بتاريخ سابق، معاملة قديمة تصل
        //    بالمزامنة، أو وصل تُسقط ثانيته أجزاءها بعد سطر كُتب في الثانية نفسها من شاشة
        //    أخرى) فتنحرف سلسلة الكشف لها ولما بعدها. السلسلة بترتيب الكشف داخل المعاملة نفسها —
        //    كما يفعل التعديل. عمودا العرض فقط وللصفوف المنحرفة فقط: لا مبلغ ولا دين ولا رفع.
        //    (اختبار الشاشات seats_test و statement_chain_test — 2026-12-05)
        await rechainIn(txn, transaction.customerId);

        return id;
      });
      
      // 🛡️ ضمان الكتابة الفورية للقرص (WAL Checkpoint)
      // هذا يضمن أن المعاملة محفوظة على القرص الدائم وليس في الذاكرة
      try {
        await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
      } catch (_) {
        // تجاهل أي خطأ في الـ checkpoint - الـ transaction نجحت
      }
      
      // 🔌 لا إعادة إلى NORMAL: الاتصال مشترك، وإنزاله هنا كان يجعل حفظاً آخر يجري في
      //    اللحظة نفسها يُنهى قبل أن يصل القرص (DatabaseConfig.applyPragmas: FULL دائماً).
      
      return result;
    } finally {
      lockingService.releaseLock(resourceType: 'customer', resourceId: transaction.customerId);
    }
  }

  /// جلب معاملة بالمعرف
  Future<DebtTransaction?> getTransactionById(int id) async {
    final db = await getDatabase();
    try {
      final maps = await db.query('transactions', where: 'id = ?', whereArgs: [id], limit: 1);
      if (maps.isNotEmpty) {
        return DebtTransaction.fromMap(maps.first);
      }
      return null;
    } catch (e) {
      throw Exception(DatabaseHelpers.handleDatabaseError(e));
    }
  }

  /// جلب معاملات العميل
  Future<List<DebtTransaction>> getCustomerTransactions(
    int customerId, {
    String orderBy = 'transaction_date DESC, id DESC',
    bool includeDeleted = false,
  }) async {
    final db = await getDatabase();
    try {
      final whereClause = includeDeleted
          ? 'customer_id = ?'
          : 'customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)';
      final List<Map<String, dynamic>> maps = await db.query(
        'transactions',
        where: whereClause,
        whereArgs: [customerId],
        orderBy: orderBy,
      );
      return List.generate(maps.length, (i) => DebtTransaction.fromMap(maps[i]));
    } catch (e) {
      throw Exception(DatabaseHelpers.handleDatabaseError(e));
    }
  }

  /// جلب معاملة الدين المرتبطة بفاتورة
  Future<DebtTransaction?> getInvoiceDebtTransaction(int invoiceId) async {
    final db = await getDatabase();
    try {
      final List<Map<String, dynamic>> maps = await db.query(
        'transactions',
        where: 'invoice_id = ? AND amount_changed > 0',
        whereArgs: [invoiceId],
        orderBy: 'created_at ASC',
        limit: 1,
      );
      if (maps.isNotEmpty) {
        return DebtTransaction.fromMap(maps.first);
      }
    } catch (e) {
      debugPrint('Error getting invoice debt transaction for invoice $invoiceId: $e');
    }
    return null;
  }

  /// تحديث معاملة يدوية
  /// تحديث معاملة يدوية
  Future<void> updateManualTransaction(DebtTransaction updated, {bool fromSync = false}) async {
    final db = await getDatabase();
    if (updated.id == null) {
      throw Exception('لا يمكن تعديل معاملة بدون معرّف');
    }

    // 🔒 الحصول على قفل للعميل
    final lockResult = await lockingService.acquireLock(resourceType: 'customer', resourceId: updated.customerId);
    if (!lockResult.success) {
      throw Exception(lockResult.message ?? 'فشل الحصول على قفل العميل - يرجى المحاولة مرة أخرى');
    }

    try {
      // 🛡️ تفعيل الكتابة الفورية (تجاوز الـ RAM)
      await db.rawQuery('PRAGMA synchronous = FULL');

      await db.transaction((txn) async {
        final oldTxRes = await txn.query('transactions', where: 'id = ?', whereArgs: [updated.id], limit: 1);
        if (oldTxRes.isEmpty) {
          throw Exception('لم يتم العثور على المعاملة المراد تعديلها');
        }
        final oldTx = DebtTransaction.fromMap(oldTxRes.first);

        if (oldTx.invoiceId != null) {
          throw Exception('لا يمكن تعديل معاملة مرتبطة بفاتورة من هنا');
        }

        // 🔥 حماية الملكية: لا تعديل محلي لمعاملة من إنشاء جهاز آخر (إلا من المزامنة)
        if (!fromSync && !oldTx.isCreatedByMe) {
          throw Exception('هذه المعاملة أُنشئت على جهاز آخر ولا يمكن تعديلها من هذا الجهاز.');
        }

        // 💵 المبلغ الجديد دينار صحيح (كما في insertTransaction)، والكسر يُقبل فقط
        //    إن جعل رصيد العميل صحيحاً. التعديل الوارد بالمزامنة يُكتب كما جاء.
        if (!fromSync) {
          final sumRows = await txn.rawQuery(
            'SELECT COALESCE(SUM(amount_changed), 0) AS total FROM transactions '
            'WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
            [oldTx.customerId],
          );
          final sumNow = (sumRows.first['total'] as num?)?.toDouble() ?? 0.0;
          final others = sumNow -
              (((oldTxRes.first['is_deleted'] as num?)?.toInt() ?? 0) == 1 ? 0.0 : oldTx.amountChanged);
          final iqdAmount = Iqd.ledgerAmount(updated.amountChanged, others);
          if (iqdAmount == 0 && updated.amountChanged.abs() > 0.0001) {
            throw Exception('المبلغ أقل من نصف دينار — المبالغ تُحفظ بالدينار الصحيح');
          }
          if (iqdAmount != updated.amountChanged) {
            updated = updated.copyWith(amountChanged: iqdAmount);
          }
          // 🛡️ كما في تعديل الفاتورة: يُمنع تعديل يُنقص رصيد العميل إلى ما دون الصفر
          assertNotNegative(before: sumNow, after: others + updated.amountChanged, what: 'تعديل هذه المعاملة');
        }

        // جلب المعاملات السابقة لحساب الرصيد
        // 🛡️ استبعاد المحذوفة منطقياً: بدونها تدخل مبالغ معاملات محذوفة في
        // سلسلة الأرصدة التراكمية فتنحرف عن مجموع المعاملات الحقيقي.
        final transactionsRes = await txn.query(
          'transactions',
          where: 'customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
          whereArgs: [oldTx.customerId],
          orderBy: 'transaction_date ASC, id ASC'
        );
        final transactions = transactionsRes.map((map) => DebtTransaction.fromMap(map)).toList();
        
        int currentIndex = transactions.indexWhere((t) => t.id == oldTx.id);
        if (currentIndex == -1) {
           // قد يكون تم حذفها بواسطة جلسة أخرى، لكن القفل يمنع ذلك
           throw Exception('لم يتم العثور على المعاملة في القائمة');
        }
        
        double balanceBeforeTransaction = 0.0;
        if (currentIndex > 0) {
          balanceBeforeTransaction = transactions[currentIndex - 1].newBalanceAfterTransaction ?? 0.0;
        }
        
        final String newType = updated.amountChanged >= 0 ? 'manual_debt' : 'manual_payment';
        final double newBalanceAfter = MoneyCalculator.add(balanceBeforeTransaction, updated.amountChanged);
        
        // تحديث المعاملة الحالية
        await txn.update(
          'transactions',
          {
            'amount_changed': updated.amountChanged,
            'transaction_note': updated.transactionNote,
            'transaction_date': updated.transactionDate.toIso8601String(),
            'transaction_type': newType,
            'new_balance_after_transaction': newBalanceAfter,
            'balance_before_transaction': balanceBeforeTransaction,
            // 🔥 is_uploaded: التعديل المحلي يعيد الطابور (0)، المزامنة لا (1)
            'is_uploaded': fromSync ? 1 : 0,
            // 🛡️ تعديل بعد استعادة نسخة احتياطية = نية جديدة لا تُستبدل بنسخة السحابة
            if (!fromSync) 'restored_mark': 0,
          },
          where: 'id = ?',
          whereArgs: [updated.id],
        );
        
        // تحديث أرصدة المعاملات اللاحقة
        if (currentIndex < transactions.length - 1) {
          double runningBalance = newBalanceAfter;
          for (int i = currentIndex + 1; i < transactions.length; i++) {
            double newBalance = MoneyCalculator.add(runningBalance, transactions[i].amountChanged);
            // نحسب checksum أيضاً هنا لضمان السلامة
            await txn.update(
              'transactions',
              {
                'balance_before_transaction': runningBalance,
                'new_balance_after_transaction': newBalance,
              },
              where: 'id = ?',
              whereArgs: [transactions[i].id],
            );
            runningBalance = newBalance;
          }
        }

        // 🔗 التاريخ قد تغيّر فتغيّر موضع المعاملة: السلسلة بالترتيب الجديد
        await rechainIn(txn, oldTx.customerId);
      });

      // إعادة حساب رصيد العميل بناءً على التعديلات
      // هذه الدالة ستقوم بحساب الرصيد النهائي وتحديث العميل
      await recalculateAndApplyCustomerDebt(updated.customerId);

      // 🛡️ ضمان الحفظ الفوري
      try { await db.rawQuery('PRAGMA wal_checkpoint(FULL)'); } catch (_) {}
      
      // 🔌 لا إعادة إلى NORMAL (DatabaseConfig.applyPragmas: FULL دائماً)

    } catch (e) {
      throw Exception(DatabaseHelpers.handleDatabaseError(e));
    } finally {
      lockingService.releaseLock(resourceType: 'customer', resourceId: updated.customerId);
    }
  }

  /// 🛡️ قاعدة الرصيد السالب (كما في InvoiceController.validateDebtChangeWontCauseNegativeBalance):
  /// يُرفض التغيير فقط إن كان هو نفسه يُنقص رصيد العميل إلى ما دون الصفر. عميل رصيده
  /// سالب أصلاً لا يُمنع من تعديل يزيد رصيده أو لا يغيّره.
  /// 🔗 سلسلة «الرصيد قبل/بعد» لكل معاملات العميل بالترتيب الذي يعرضه كشفه
  /// (التاريخ ثم الرقم): قبل كل معاملة = بعد سابقتها، وبعدها = قبلها + مبلغها.
  ///
  /// لماذا: تعديل معاملة كان يحسب السلسلة بترتيبها **القديم** (يُقرأ قبل حفظ التاريخ
  /// الجديد)، فإن تغيّر تاريخها انحرف «الرصيد قبل/بعد» لها ولما بعدها — في الكشف
  /// وتفاصيل الشهر وحوار التعديل و«إشعار مدين» المطبوع. المجموع لم يتأثر قط.
  /// (اختبار الفاتورة الواحدة: one_invoice_history_test — «كشف الحساب»)
  ///
  /// لا يغيّر مبلغاً ولا نوعاً ولا رصيد العميل ولا حالة الرفع: عمودا السلسلة فقط،
  /// ويكتب الصف الذي يختلف فقط. يعيد عدد الصفوف المنحرفة؛ و[dryRun] يعدّها بلا كتابة
  /// (أداة «تشخيص الأخطاء»: فحص سلسلة الأرصدة وإصلاحها).
  static Future<int> rechainIn(DatabaseExecutor db, int customerId, {bool dryRun = false}) async {
    final rows = await db.query(
      'transactions',
      columns: ['id', 'amount_changed', 'balance_before_transaction', 'new_balance_after_transaction'],
      where: 'customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
      whereArgs: [customerId],
      orderBy: 'transaction_date ASC, id ASC',
    );
    double running = 0.0;
    var drifted = 0;
    for (final r in rows) {
      final amount = (r['amount_changed'] as num?)?.toDouble() ?? 0.0;
      final after = MoneyCalculator.add(running, amount);
      final b0 = (r['balance_before_transaction'] as num?)?.toDouble();
      final a0 = (r['new_balance_after_transaction'] as num?)?.toDouble();
      if (b0 == null || a0 == null || (b0 - running).abs() > 0.0001 || (a0 - after).abs() > 0.0001) {
        drifted++;
        if (!dryRun) {
          await db.update(
            'transactions',
            {'balance_before_transaction': running, 'new_balance_after_transaction': after},
            where: 'id = ?',
            whereArgs: [r['id']],
          );
        }
      }
      running = after;
    }
    return drifted;
  }

  static void assertNotNegative({required double before, required double after, required String what}) {
    if (after < before - 0.005 && after < -0.01) {
      String f(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2);
      throw Exception('لا يمكن $what: رصيد العميل سيصبح ${f(after)} (سالباً). '
          'رصيده الحالي ${f(before)}.');
    }
  }

  /// تحويل نوع المعاملة
  Future<void> convertTransactionType(int transactionId) async {
    final db = await getDatabase();
    
    try {
      final transaction = await getTransactionById(transactionId);
      if (transaction == null) {
        throw Exception('لم يتم العثور على المعاملة المراد تحويلها');
      }
      
      if (transaction.invoiceId != null) {
        throw Exception('لا يمكن تحويل نوع معاملة مرتبطة بفاتورة');
      }

      // 🛡️ حماية الملكية (كما في التعديل): تحويل معاملة جهاز آخر محلياً كان
      // يقلب رصيد هذا الجهاز وحده ولا يصل لأي جهاز — تباعد دائم بضعف المبلغ.
      if (!transaction.isCreatedByMe) {
        throw Exception('هذه المعاملة أُنشئت على جهاز آخر ولا يمكن تحويلها من هذا الجهاز.');
      }

      // 🛡️ كما في تعديل الفاتورة: تحويل دين إلى تسديد لا يجعل رصيد العميل سالباً
      {
        final sumRows = await db.rawQuery(
          'SELECT COALESCE(SUM(amount_changed), 0) AS total FROM transactions '
          'WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
          [transaction.customerId],
        );
        final sumNow = (sumRows.first['total'] as num?)?.toDouble() ?? 0.0;
        assertNotNegative(
            before: sumNow, after: sumNow - 2 * transaction.amountChanged, what: 'تحويل هذه المعاملة إلى تسديد');
      }

      final transactions = await getCustomerTransactions(
        transaction.customerId, 
        orderBy: 'transaction_date ASC, id ASC'
      );
      
      int currentIndex = transactions.indexWhere((t) => t.id == transactionId);
      if (currentIndex == -1) {
        throw Exception('لم يتم العثور على المعاملة في قائمة معاملات العميل');
      }
      
      double balanceBeforeTransaction = 0.0;
      if (currentIndex > 0) {
        balanceBeforeTransaction = transactions[currentIndex - 1].newBalanceAfterTransaction ?? 0.0;
      }
      
      final double newAmount = -transaction.amountChanged;
      final String newType = newAmount >= 0 ? 'manual_debt' : 'manual_payment';
      final double newBalanceAfter = MoneyCalculator.add(balanceBeforeTransaction, newAmount);
      
      await db.update(
        'transactions',
        {
          'amount_changed': newAmount,
          'transaction_type': newType,
          'new_balance_after_transaction': newBalanceAfter,
          'balance_before_transaction': balanceBeforeTransaction,
          // 🛡️ بدون هذا لا يُرفع التحويل أبداً: كان الجهاز يعرض −X وبقية
          // الأجهزة +X إلى الأبد (المحاكاة: سيناريو 32).
          'is_uploaded': 0,
          'restored_mark': 0,
        },
        where: 'id = ?',
        whereArgs: [transactionId],
      );
      
      // تحديث أرصدة المعاملات اللاحقة
      if (currentIndex < transactions.length - 1) {
        double runningBalance = newBalanceAfter;
        for (int i = currentIndex + 1; i < transactions.length; i++) {
          await db.update(
            'transactions',
            {
              'balance_before_transaction': runningBalance,
              'new_balance_after_transaction': MoneyCalculator.add(runningBalance, transactions[i].amountChanged),
            },
            where: 'id = ?',
            whereArgs: [transactions[i].id],
          );
          runningBalance = MoneyCalculator.add(runningBalance, transactions[i].amountChanged);
        }
      }

      // 🔗 كانت السلسلة تُبنى على «بعد» المعاملة السابقة كما هو مخزّن (وقد يكون منحرفاً)
      await rechainIn(db, transaction.customerId);

      await recalculateAndApplyCustomerDebt(transaction.customerId);
    } catch (e) {
      throw Exception(DatabaseHelpers.handleDatabaseError(e));
    }
  }

  /// إعادة حساب وتطبيق رصيد العميل
  Future<double> recalculateAndApplyCustomerDebt(int customerId) async {
    final lockResult = await lockingService.acquireLock(resourceType: 'customer', resourceId: customerId);
    if (!lockResult.success) {
      throw Exception(lockResult.message ?? 'فشل الحصول على قفل العميل لإعادة الحساب');
    }
    
    try {
      final db = await getDatabase();
      final res = await db.rawQuery(
        'SELECT COALESCE(SUM(amount_changed), 0) AS total FROM transactions WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0);',
        [customerId]
      );
      final double total = ((res.first['total'] as num?) ?? 0).toDouble();

      await db.update(
        'customers',
        {
          'current_total_debt': total,
          'last_modified_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [customerId],
      );
      
      return total;
    } finally {
      lockingService.releaseLock(resourceType: 'customer', resourceId: customerId);
    }
  }

  /// إعادة حساب أرصدة المعاملات لعميل معين
  Future<void> recalculateCustomerTransactionBalances(int customerId) async {
    final lockResult = await lockingService.acquireLock(resourceType: 'customer', resourceId: customerId);
    if (!lockResult.success) {
      throw Exception(lockResult.message ?? 'فشل الحصول على قفل العميل لإعادة حساب الأرصدة');
    }
    
    try {
      final db = await getDatabase();
      final transactions = await getCustomerTransactions(customerId, orderBy: 'transaction_date ASC, id ASC');
      
      double runningBalance = 0.0;
      
      for (final transaction in transactions) {
        final double balanceBefore = runningBalance;
        runningBalance = MoneyCalculator.add(runningBalance, transaction.amountChanged);
        
        final checksum = MoneyCalculator.calculateTransactionChecksum(
          customerId: customerId,
          amount: transaction.amountChanged,
          balanceBefore: balanceBefore,
          balanceAfter: runningBalance,
          date: transaction.transactionDate,
        );
        
        await db.update(
          'transactions',
          {
            'balance_before_transaction': balanceBefore,
            'new_balance_after_transaction': runningBalance,
            'checksum': checksum,
          },
          where: 'id = ?',
          whereArgs: [transaction.id],
        );
      }
    } finally {
      lockingService.releaseLock(resourceType: 'customer', resourceId: customerId);
    }
  }

  /// جلب المعاملات لفترة معينة
  Future<List<DebtTransaction>> getTransactionsForPeriod(
    DateTime start, 
    DateTime end
  ) async {
    final db = await getDatabase();
    try {
      final maps = await db.query(
        'transactions',
        where: 'transaction_date >= ? AND transaction_date <= ? AND (is_deleted IS NULL OR is_deleted = 0)',
        whereArgs: [start.toIso8601String(), end.toIso8601String()],
        orderBy: 'transaction_date DESC',
      );
      return maps.map((m) => DebtTransaction.fromMap(m)).toList();
    } catch (e) {
      throw Exception(DatabaseHelpers.handleDatabaseError(e));
    }
  }

  /// جلب إحصائيات المعاملات
  Future<Map<String, dynamic>> getTransactionStats(int customerId) async {
    final db = await getDatabase();
    try {
      final totalDebts = await db.rawQuery('''
        SELECT COALESCE(SUM(amount_changed), 0) as total 
        FROM transactions 
        WHERE customer_id = ? AND amount_changed > 0 AND (is_deleted IS NULL OR is_deleted = 0)
      ''', [customerId]);
      
      final totalPayments = await db.rawQuery('''
        SELECT COALESCE(SUM(-amount_changed), 0) as total 
        FROM transactions 
        WHERE customer_id = ? AND amount_changed < 0 AND (is_deleted IS NULL OR is_deleted = 0)
      ''', [customerId]);
      
      final count = await db.rawQuery('''
        SELECT COUNT(1) as count FROM transactions WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)
      ''', [customerId]);
      
      return {
        'total_debts': ((totalDebts.first['total'] as num?) ?? 0).toDouble(),
        'total_payments': ((totalPayments.first['total'] as num?) ?? 0).toDouble(),
        'transaction_count': (count.first['count'] as int?) ?? 0,
      };
    } catch (e) {
      return {};
    }
  }
}
