// lib/erp/hr/hr_store.dart
//
// 🗄️ جداول الموارد البشرية (محلية): الموظفون، الحضور، السلف، قسائم الرواتب، المسابقات،
// وإعداد التفعيل (مطفأ حتى يفعّله المدير). صرف المال (سلفة أو راتب) يمر عبر سندات المحاسبة
// المعتمدة (VouchersService) داخل الحفظ نفسه — لا يكتب هذا الملف في الصناديق مباشرة.
//
// 💰 السلفة ذمة على الموظف لا مصروف (كأنظمة ERP): سند صرف على «سلف الموظفين» (أصل)،
//    وعند صرف الراتب: سند مصروف بالصافي + قيد تسوية «مدين الرواتب / دائن سلف الموظفين»
//    بالسلف المخصومة — فمصروف الشهر = الأساسي + المكافأة − الخصم في شهره، والموظف الذي
//    يغادر وعليه سلفة تبقى ذمته ظاهرة. (السلف القديمة المسجّلة مصروفاً تُخصم بلا قيد كما كانت.)

import 'package:sqflite/sqflite.dart';

import '../../accounting/ledger.dart' show JournalLineInput, Ledger;
import '../../accounting/vouchers_service.dart';
import '../../services/auth_service.dart';
import '../../services/database_service.dart';
import '../erp_common.dart';
import 'hr_models.dart';

class HrStore {
  HrStore({Future<Database> Function()? db}) : _getDb = db ?? (() => DatabaseService().database);
  final Future<Database> Function() _getDb;
  static int _readyGen = -1;

  Future<Database> _db() async {
    final db = await _getDb();
    if (_readyGen != DatabaseService.openGeneration) {
      await ensureSchema(db);
      _readyGen = DatabaseService.openGeneration;
    }
    return db;
  }

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS hr_settings (k TEXT PRIMARY KEY, v TEXT)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hr_employees (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL, phone TEXT, job TEXT,
        salary_fils INTEGER NOT NULL DEFAULT 0 CHECK (salary_fils >= 0),
        username TEXT, active INTEGER NOT NULL DEFAULT 1, start_date TEXT
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hr_attendance (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        employee_id INTEGER NOT NULL, day TEXT NOT NULL,
        in_at TEXT, out_at TEXT, note TEXT,
        UNIQUE (employee_id, day)
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hr_advances (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        employee_id INTEGER NOT NULL, date TEXT NOT NULL,
        amount_fils INTEGER NOT NULL CHECK (amount_fils > 0),
        note TEXT, voucher_id INTEGER, payslip_id INTEGER
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hr_payslips (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        employee_id INTEGER NOT NULL, month TEXT NOT NULL,
        base_fils INTEGER NOT NULL, bonus_fils INTEGER NOT NULL, deduction_fils INTEGER NOT NULL,
        advances_fils INTEGER NOT NULL, net_fils INTEGER NOT NULL,
        voucher_id INTEGER, paid_at TEXT, by_user TEXT,
        UNIQUE (employee_id, month)
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hr_competitions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL, from_day TEXT NOT NULL, to_day TEXT NOT NULL, prize TEXT
      )''');
  }

  // ───────────── التفعيل ─────────────

  Future<bool> enabled() async {
    final db = await _db();
    final r = await db.query('hr_settings', where: "k = 'enabled'");
    return r.isNotEmpty && r.first['v'] == '1';
  }

  Future<void> setEnabled(bool on) async {
    final db = await _db();
    await db.insert('hr_settings', {'k': 'enabled', 'v': on ? '1' : '0'}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ───────────── الموظفون ─────────────

  Future<List<HrEmployee>> employees({bool activeOnly = false}) async {
    final db = await _db();
    await linkAppUsers(db);
    return (await db.query('hr_employees', where: activeOnly ? 'active = 1' : null, orderBy: 'active DESC, name'))
        .map(HrEmployee.fromMap)
        .toList();
  }

  /// 👥 موظفو «الإعدادات ← إدارة الموظفين» (جدول users) يظهرون هنا.
  /// كل مستخدم (غير المدير) ليس له بطاقة موظف بنفس اسم الدخول تُنشأ له بطاقة:
  /// الاسم الظاهر (أو اسم الدخول)، المسمى الوظيفي، والراتب الشهري المسجّل له هناك.
  /// إضافة فقط — لا تعدّل بطاقة موجودة ولا سلفة ولا راتباً مصروفاً. يعيد عدد المضافين.
  Future<int> linkAppUsers([Database? given]) async {
    final db = given ?? await _db();
    try {
      final cols = {for (final r in await db.rawQuery('PRAGMA table_info(users)')) '${r['name']}'};
      if (!cols.contains('username')) return 0;
      String col(String c) => cols.contains(c) ? 'u.$c' : 'NULL';
      final rows = await db.rawQuery('''
        SELECT u.username, ${col('display_name')} AS dn, ${col('job_title')} AS job,
               ${col('monthly_salary')} AS sal, ${col('created_at')} AS created
        FROM users u
        WHERE COALESCE(u.role, '') != 'admin' AND TRIM(COALESCE(u.username, '')) != ''
          AND NOT EXISTS (SELECT 1 FROM hr_employees e
                          WHERE LOWER(TRIM(COALESCE(e.username, ''))) = LOWER(TRIM(u.username)))''');
      var n = 0;
      for (final r in rows) {
        final user = '${r['username']}'.trim();
        final dn = '${r['dn'] ?? ''}'.trim();
        final sal = (r['sal'] as num?)?.toDouble() ?? 0;
        await db.insert(
            'hr_employees',
            HrEmployee(
              name: dn.isEmpty ? user : dn,
              job: '${r['job'] ?? ''}'.trim(),
              salaryFils: sal > 0 ? (sal * 100).round() : 0,
              username: user,
              startDate: DateTime.tryParse('${r['created'] ?? ''}'),
            ).toMap());
        n++;
      }
      return n;
    } catch (_) {
      return 0; // قاعدة قديمة بلا جدول مستخدمين: لا شيء يُربط
    }
  }

  Future<int> saveEmployee(HrEmployee e) async {
    if (e.name.trim().isEmpty) throw ErpException('اكتب اسم الموظف');
    if (e.salaryFils < 0) throw ErpException('الراتب لا يكون سالباً');
    final db = await _db();
    if (e.id == null) return db.insert('hr_employees', e.toMap());
    await db.update('hr_employees', e.toMap(), where: 'id = ?', whereArgs: [e.id]);
    return e.id!;
  }

  // ───────────── الحضور ─────────────

  static String day(DateTime d) => isoDay(d).substring(0, 10);

  Future<Map<int, Map<String, Object?>>> attendanceOn(DateTime d) async {
    final db = await _db();
    return {
      for (final r in await db.query('hr_attendance', where: 'day = ?', whereArgs: [day(d)])) r['employee_id'] as int: r,
    };
  }

  /// يسجّل حضوراً (إن لم يُسجَّل) أو انصرافاً (بعد الحضور) لليوم.
  Future<String> punch(int employeeId, {DateTime? at}) async {
    final now = at ?? DateTime.now();
    final db = await _db();
    final cur = await db.query('hr_attendance', where: 'employee_id = ? AND day = ?', whereArgs: [employeeId, day(now)]);
    if (cur.isEmpty) {
      await db.insert('hr_attendance', {'employee_id': employeeId, 'day': day(now), 'in_at': now.toIso8601String()});
      return 'حضور';
    }
    await db.update('hr_attendance', {'out_at': now.toIso8601String()}, where: 'id = ?', whereArgs: [cur.first['id']]);
    return 'انصراف';
  }

  Future<List<Map<String, Object?>>> attendanceMonth(int employeeId, String month) async {
    final db = await _db();
    return db.query('hr_attendance', where: "employee_id = ? AND day LIKE ?", whereArgs: [employeeId, '$month-%'], orderBy: 'day');
  }

  // ───────────── السلف ─────────────

  /// السلف — بلا سلفة حُذف سندها من المحاسبة (المال لم يخرج ⇒ لا تُخصم من الراتب).
  Future<List<HrAdvance>> advances({int? employeeId}) async {
    final db = await _db();
    List<Map<String, Object?>> rows;
    try {
      rows = await db.rawQuery('''
        SELECT a.* FROM hr_advances a
        WHERE (? IS NULL OR a.employee_id = ?)
          AND NOT EXISTS (SELECT 1 FROM vouchers v WHERE v.id = a.voucher_id AND COALESCE(v.is_deleted, 0) = 1)
        ORDER BY a.date DESC, a.id DESC''', [employeeId, employeeId]);
    } catch (_) {
      // قاعدة بلا جدول سندات (اختبار) ⇒ كل السلف
      rows = await db.query('hr_advances',
          where: employeeId == null ? null : 'employee_id = ?', whereArgs: employeeId == null ? null : [employeeId], orderBy: 'date DESC, id DESC');
    }
    return [
      for (final r in rows)
        HrAdvance(r['id'] as int, r['employee_id'] as int, DateTime.tryParse('${r['date']}') ?? DateTime(2000),
            (r['amount_fils'] as num).toInt(), '${r['note'] ?? ''}', r['payslip_id'] as int?),
    ];
  }

  /// هل في الشجرة حساب «سلف الموظفين»؟ (إن وُجد لا يُسأل عن حساب مصروف عند صرف السلفة)
  Future<bool> advancesAccountReady() async => await _advancesAccount(await _db()) != null;

  /// يصرف سلفة: سند صرف على «سلف الموظفين» من [cashBoxId] ثم يسجّلها. [accountId] (مصروف)
  /// لا يُستعمل إلا في شجرة قديمة بلا ذلك الحساب. فشل التسجيل بعد السند ⇒ يُحذف السند.
  Future<void> payAdvance({
    required HrEmployee e,
    required int amountFils,
    required int cashBoxId,
    int? accountId,
    String note = '',
  }) async {
    if (amountFils <= 0) throw ErpException('أدخل مبلغ السلفة');
    final db = await _db();
    // ذمة على الموظف («سلف الموظفين») — وفي شجرة قديمة بلا هذا الحساب: مصروف كما كان
    final adv = await _advancesAccount(db);
    if (adv == null && accountId == null) throw ErpException('اختر حساب المصروف');
    final voucherId = await VouchersService().create(
      type: adv == null ? VoucherType.expense : VoucherType.payment,
      amount: amountFils / 100.0,
      date: DateTime.now(),
      cashBoxId: cashBoxId,
      accountId: adv ?? accountId!,
      description: 'سلفة: ${e.name}${note.trim().isEmpty ? '' : ' — ${note.trim()}'}',
      userId: AuthService().currentUser?.id,
    );
    try {
      await db.insert('hr_advances', {
        'employee_id': e.id,
        'date': DateTime.now().toIso8601String(),
        'amount_fils': amountFils,
        'note': note.trim(),
        'voucher_id': voucherId,
      });
    } catch (_) {
      // 🛡️ السند بلا سلفة مسجّلة كان يُنقص الصندوق ولا يُخصم من أي راتب ⇒ يُحذف
      try {
        await VouchersService().delete(voucherId, userId: AuthService().currentUser?.id);
      } catch (_) {}
      rethrow;
    }
  }

  static Future<int?> _advancesAccount(DatabaseExecutor db) async {
    try {
      return await Ledger.systemAccountId(db, 'employee_advances');
    } catch (_) {
      return null;
    }
  }

  // ───────────── الرواتب ─────────────

  Future<Map<int, Map<String, Object?>>> payslips(String month) async {
    final db = await _db();
    return {for (final r in await db.query('hr_payslips', where: 'month = ?', whereArgs: [month])) r['employee_id'] as int: r};
  }

  /// يصرف راتب شهر مرة واحدة: سند بالصافي ثم القسيمة ثم تعليم السلف «مخصومة».
  Future<void> payPayslip({
    required HrEmployee e,
    required Payslip p,
    required int cashBoxId,
    required int accountId,
  }) async {
    final err = p.error;
    if (err != null) throw ErpException(err);
    final db = await _db();
    final exists = await db.query('hr_payslips', where: 'employee_id = ? AND month = ?', whereArgs: [e.id, p.month]);
    if (exists.isNotEmpty) throw ErpException('راتب ${p.month} لـ${e.name} مصروف من قبل');
    // السلف من القاعدة لحظة الصرف (لا من الشاشة)
    final open = await advances(employeeId: e.id);
    final fresh = Payslip.openAdvances(open, e.id!, p.month);
    if (fresh != p.advancesFils) throw ErpException('تغيّرت السلف — أعد فتح الشاشة');
    final monthEndAt = Payslip.monthEnd(p.month);
    // السلف التي تُخصم الآن بأعيانها (السلفة الملغى سندها خارجها)
    final advIds = [
      for (final a in open)
        if (a.payslipId == null && !a.date.isAfter(monthEndAt)) a.id,
    ];
    // ما سُجّل منها ذمةً على «سلف الموظفين» (الجديدة) — يُقفل بقيد تسوية مع القسيمة
    final adv = await _advancesAccount(db);
    final monthEnd = Payslip.monthEnd(p.month).toIso8601String();
    var asAssetFils = 0;
    if (adv != null) {
      final r = await db.rawQuery('''
        SELECT COALESCE(SUM(a.amount_fils), 0) AS f FROM hr_advances a JOIN vouchers v ON v.id = a.voucher_id
        WHERE a.employee_id = ? AND a.payslip_id IS NULL AND a.date <= ? AND v.account_id = ?
          AND COALESCE(v.is_deleted, 0) = 0''', [e.id, monthEnd, adv]);
      asAssetFils = (r.first['f'] as num?)?.toInt() ?? 0;
    }
    int? voucherId;
    if (p.netFils > 0) {
      voucherId = await VouchersService().create(
        type: VoucherType.expense,
        amount: p.netFils / 100.0,
        date: DateTime.now(),
        cashBoxId: cashBoxId,
        accountId: accountId,
        description: 'راتب ${p.month}: ${e.name}',
        userId: AuthService().currentUser?.id,
      );
    }
    try {
      await db.transaction((txn) async {
        final id = await txn.insert('hr_payslips', {
          'employee_id': e.id,
          'month': p.month,
          'base_fils': p.baseFils,
          'bonus_fils': p.bonusFils,
          'deduction_fils': p.deductionFils,
          'advances_fils': p.advancesFils,
          'net_fils': p.netFils,
          'voucher_id': voucherId,
          'paid_at': DateTime.now().toIso8601String(),
          'by_user': currentUserName(),
        });
        if (advIds.isNotEmpty) {
          await txn.rawUpdate(
              'UPDATE hr_advances SET payslip_id = ? WHERE payslip_id IS NULL AND id IN (${List.filled(advIds.length, '?').join(',')})',
              [id, ...advIds]);
        }
        // 💰 مدين مصروف الرواتب / دائن سلف الموظفين — في المعاملة نفسها مع القسيمة
        if (adv != null && asAssetFils > 0) {
          await Ledger.writeEntry(txn,
              sourceType: 'hr_payslip',
              sourceId: id,
              date: DateTime.now(),
              description: 'خصم سلف ${e.name} من راتب ${p.month}',
              lines: [
                JournalLineInput(accountId: accountId, debit: asAssetFils / 100.0),
                JournalLineInput(accountId: adv, credit: asAssetFils / 100.0),
              ]);
        }
      });
    } catch (_) {
      // 🛡️ سند الراتب بلا قسيمة (ضغطتان من جهازين، أو فشل الكتابة) كان يُنقص الصندوق
      //    ويبقى الراتب «غير مصروف» فيُصرف ثانية ⇒ يُحذف السند
      if (voucherId != null) {
        try {
          await VouchersService().delete(voucherId, userId: AuthService().currentUser?.id);
        } catch (_) {}
      }
      rethrow;
    }
  }

  // ───────────── المسابقات ─────────────

  Future<List<Map<String, Object?>>> competitions() async {
    final db = await _db();
    return db.query('hr_competitions', orderBy: 'id DESC');
  }

  Future<void> addCompetition(String title, DateTime from, DateTime to, String prize) async {
    if (title.trim().isEmpty) throw ErpException('اكتب عنوان المسابقة');
    if (to.isBefore(from)) throw ErpException('نهاية المسابقة قبل بدايتها');
    final db = await _db();
    await db.insert('hr_competitions', {'title': title.trim(), 'from_day': day(from), 'to_day': day(to), 'prize': prize.trim()});
  }
}
