# محاكاة خطوات الهجرة التي تكتب بيانات (منقولة من database_migrations.dart)
import sqlite3
def addcol(db,t,c,ty):
  if c not in {r[1] for r in db.execute(f'pragma table_info({t})')}: db.execute(f'ALTER TABLE {t} ADD COLUMN {c} {ty}')
def migrate(db, device_num=1):
  # dropLegacyUniqueInvoiceNumber
  for ix in db.execute("PRAGMA index_list('invoices')").fetchall():
    if ix[2]!=1: continue
    cols=[r[2] for r in db.execute(f"PRAGMA index_info('{ix[1]}')")]
    if cols==['invoice_number'] and ix[3]=='c': db.execute(f'DROP INDEX "{ix[1]}"')
  db.execute('CREATE INDEX IF NOT EXISTS idx_invoices_number ON invoices(invoice_number)')
  for t,c,ty in [('customers','current_total_debt_cents','INTEGER DEFAULT 0'),('customers','tombstoned','INTEGER DEFAULT 0'),('transactions','restored_mark','INTEGER DEFAULT 0'),('invoices','restored_mark','INTEGER DEFAULT 0'),('transactions','amount_changed_cents','INTEGER DEFAULT 0'),('transactions','balance_before_cents','INTEGER DEFAULT 0'),('transactions','new_balance_after_cents','INTEGER DEFAULT 0'),('invoices','total_amount_cents','INTEGER DEFAULT 0'),('invoices','final_total_cents','INTEGER DEFAULT 0'),('invoices','is_deleted','INTEGER DEFAULT 0')]:
    addcol(db,t,c,ty)
  db.execute('UPDATE customers SET tombstoned = 1 WHERE is_deleted = 1 AND (tombstoned IS NULL OR tombstoned = 0)')
  # mergeDuplicateCustomerIdentities
  for u,keep in db.execute("SELECT sync_uuid, MIN(id) FROM customers WHERE sync_uuid IS NOT NULL AND sync_uuid != '' GROUP BY sync_uuid HAVING COUNT(*) > 1").fetchall():
    for (dup,) in db.execute('SELECT id FROM customers WHERE sync_uuid=? AND id!=?',(u,keep)).fetchall():
      db.execute('UPDATE transactions SET customer_id=? WHERE customer_id=?',(keep,dup))
      db.execute('UPDATE invoices SET customer_id=? WHERE customer_id=?',(keep,dup))
      db.execute('UPDATE customer_receipt_vouchers SET customer_id=? WHERE customer_id=?',(keep,dup))
      db.execute('DELETE FROM customers WHERE id=?',(dup,))
    s=db.execute('SELECT COALESCE(SUM(amount_changed),0) FROM transactions WHERE customer_id=? AND (is_deleted IS NULL OR is_deleted=0)',(keep,)).fetchone()[0]
    db.execute('UPDATE customers SET current_total_debt=? WHERE id=?',(s,keep))
  db.execute("UPDATE invoices SET invoice_year = CAST(strftime('%Y', invoice_date) AS INTEGER), invoice_month = CAST(strftime('%m', invoice_date) AS INTEGER) WHERE invoice_year IS NULL OR invoice_month IS NULL")
  # _migrateInvoiceNumbers (keep-number)
  db.execute('DROP INDEX IF EXISTS idx_invoices_unique_composite')
  rows=db.execute("""SELECT id, invoice_date, creator_device_id, invoice_number, monthly_sequence_number, invoice_year, invoice_month FROM invoices
   WHERE invoice_number IS NULL OR invoice_number = '' OR monthly_sequence_number IS NULL OR invoice_year IS NULL OR invoice_month IS NULL
   ORDER BY creator_device_id ASC, CAST(strftime('%Y', invoice_date) AS INTEGER) ASC, CAST(strftime('%m', invoice_date) AS INTEGER) ASC, invoice_date ASC, id ASC""").fetchall()
  taken=set(); tcomp=set()
  for n,d,y,mo,s in db.execute("SELECT invoice_number, creator_device_id, invoice_year, invoice_month, monthly_sequence_number FROM invoices WHERE invoice_number IS NOT NULL AND invoice_number <> ''"):
    taken.add(str(n))
    if s is not None: tcomp.add(f'{d}|{y}|{mo}|{s}')
  counters={}
  for id_,date,dev,num,seq0,y,mo in rows:
    devs=dev or ''
    if devs: eff=int(devs) if devs.isdigit() else device_num
    else: eff=device_num; devs=str(device_num)
    import datetime
    dt=datetime.datetime.fromisoformat(date[:26])
    y=y or dt.year; mo=mo or dt.month
    g=f'{devs}|{y}|{mo}'
    ex=str(num or '').strip(); keep=bool(ex) and ex!='null'
    seq=counters.get(g,0)+1
    while ((not keep) and f'{eff}{y}{mo}{seq}' in taken) or f'{devs}|{y}|{mo}|{seq}' in tcomp: seq+=1
    counters[g]=seq
    ns=ex if keep else f'{eff}{y}{mo}{seq}'
    taken.add(ns); tcomp.add(f'{devs}|{y}|{mo}|{seq}')
    db.execute('UPDATE invoices SET invoice_number=?, monthly_sequence_number=?, invoice_year=?, invoice_month=?, creator_device_id=? WHERE id=?',(ns,seq,y,mo,devs,id_))
  db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_invoices_unique_composite ON invoices(creator_device_id, invoice_year, invoice_month, monthly_sequence_number)')
  # cents
  db.execute("UPDATE customers SET current_total_debt_cents = CAST(ROUND(current_total_debt * 100) AS INTEGER) WHERE current_total_debt_cents = 0 AND current_total_debt != 0")
  db.execute("UPDATE transactions SET amount_changed_cents = CAST(ROUND(amount_changed * 100) AS INTEGER) WHERE amount_changed_cents = 0 AND amount_changed != 0")
  # sanitize uuids (مبسّط: توحيد الهوية)
  db.execute("UPDATE transactions SET sync_uuid = transaction_uuid, is_uploaded = 0 WHERE transaction_uuid IS NOT NULL AND transaction_uuid != '' AND (sync_uuid IS NULL OR sync_uuid != transaction_uuid)")
  # purge drive leftovers
  for t in ['sync_operations','sync_applied_operations','sync_audit_log']:
    try: db.execute(f'DELETE FROM {t}')
    except Exception: pass
  db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_customers_sync_uuid ON customers(sync_uuid) WHERE sync_uuid IS NOT NULL AND sync_uuid != \'\'')
  db.commit()
