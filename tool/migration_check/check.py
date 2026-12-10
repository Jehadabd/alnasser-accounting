# فحص قاعدة debt_book قبل نقل مستخدم: يحاكي الهجرة على نسخة ويقارن الديون.
#   python check.py "C:\path\debt_book.db"
# الملف الأصلي لا يُمسّ (يُنسخ إلى مجلد مؤقت).
import sqlite3, shutil, sys, tempfile, os
from guard import take, verify
from migsim import migrate
src = sys.argv[1]
tmp = os.path.join(tempfile.mkdtemp(), 'copy.db'); shutil.copy(src, tmp)
db = sqlite3.connect(tmp)
print('quick_check:', db.execute('PRAGMA quick_check').fetchone()[0])
bad = db.execute("""select count(*) from customers c where abs(coalesce(c.current_total_debt,0) -
  (select coalesce(sum(amount_changed),0) from transactions t where t.customer_id=c.id and coalesce(t.is_deleted,0)=0)) > 0.005""").fetchone()[0]
print('عملاء رصيدهم لا يساوي مجموع معاملاتهم (في الملف نفسه):', bad)
before = take(db); migrate(db); problems, after = verify(before, db)
print(f'عملاء {len(after.custDebt)} | معاملات {len(after.tx)} | فواتير {len(after.inv)} | معاملات بلا عميل {after.orphan} | مجموع الديون {after.totalDebt/100:,.2f}')
print('النتيجة:', 'مطابق 100%' if not problems else f'{len(problems)} اختلاف')
for p in problems[:30]: print('  ', p)
