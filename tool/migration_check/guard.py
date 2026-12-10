# منفذ بايثون مطابق لـ migration_guard.dart (اللقطة + المقارنة) — للاختبار فقط
import sqlite3
def c_(v): return round((float(v) if v is not None else 0.0)*100)
def s_(v): return '' if v is None else str(v)
def colsof(db,t): return {r[1] for r in db.execute(f"pragma table_info('{t}')")}
class Snap: pass
def take(db, like=None):
  s=Snap(); s.custDebt={}; s.custUuid={}; s.custName={}; s.tx={}; s.txCust={}; s.inv={}; s.invCust={}; s.invNumber={}; s.extra={}; s.totalDebt=0; s.orphan=0; s.cols={}
  db.row_factory=sqlite3.Row
  def pick(t,w):
    if like: return like.cols.get(t,[])
    have=colsof(db,t); l=[x for x in w if x in have]; s.cols[t]=l; return l
  cc=pick('customers',['sync_uuid','name'])
  for r in db.execute('SELECT '+', '.join(['id','current_total_debt',*cc])+' FROM customers'):
    d=c_(r['current_total_debt']); s.custDebt[r['id']]=d; s.custUuid[r['id']]=r['sync_uuid'] if 'sync_uuid' in cc else None; s.custName[r['id']]=s_(r['name']); s.totalDebt+=d
  tc=pick('transactions',['balance_before_transaction','new_balance_after_transaction','transaction_type','is_deleted','invoice_id','transaction_date'])
  for r in db.execute('SELECT '+', '.join(['id','customer_id','amount_changed',*tc])+' FROM transactions'):
    parts=[str(c_(r['amount_changed']))]
    for c in tc:
      if c.startswith('balance') or c.startswith('new_balance'): parts.append('' if r[c] is None else str(c_(r[c])))
      elif c=='is_deleted': parts.append(str(int(r[c] or 0)))
      else: parts.append(s_(r[c]))
    s.tx[r['id']]='|'.join(parts); s.txCust[r['id']]=r['customer_id']
    if r['customer_id'] is None or r['customer_id'] not in s.custDebt: s.orphan+=1
  money=['total_amount','final_total','discount','amount_paid_on_invoice','return_amount','loading_fee']
  ic=pick('invoices',[*money,'payment_type','status','installer_name','invoice_date','is_deleted','invoice_number'])
  for r in db.execute('SELECT '+', '.join(['id','customer_id',*ic])+' FROM invoices'):
    parts=[]
    for c in ic:
      if c=='invoice_number': continue
      if c in money: parts.append('' if r[c] is None else str(c_(r[c])))
      elif c=='is_deleted': parts.append(str(int(r[c] or 0)))
      else: parts.append(s_(r[c]))
    s.inv[r['id']]='|'.join(parts); s.invCust[r['id']]=r['customer_id']; s.invNumber[r['id']]=r['invoice_number'] if 'invoice_number' in ic else None
  def cents(c): return f'CAST(ROUND(COALESCE({c},0)*100) AS INTEGER)'
  def agg(label,t,w,sqlf):
    c=pick(t,w)
    if like is None and not colsof(db,t): return
    if like is not None and not any(k.startswith(label) for k in like.extra): return
    try:
      for r in db.execute(sqlf(c)):
        keys=r.keys(); key=f"{label} {r['k']}" if len(keys)>1 and 'k' in keys else label
        s.extra[key]='|'.join(s_(r[k]) for k in keys if k!='k')
    except Exception as e: print('agg err',label,e)
  def items(c):
    f=['COUNT(*) AS n']
    if 'item_total' in c: f.append(f"SUM({cents('item_total')}) AS t")
    if 'quantity_individual' in c: f.append('SUM(CAST(ROUND(COALESCE(quantity_individual,0)*1000) AS INTEGER)) AS q')
    if 'quantity_large_unit' in c: f.append('SUM(CAST(ROUND(COALESCE(quantity_large_unit,0)*1000) AS INTEGER)) AS ql')
    return f"SELECT invoice_id AS k, {', '.join(f)} FROM invoice_items GROUP BY invoice_id"
  agg('أصناف الفاتورة','invoice_items',['item_total','quantity_individual','quantity_large_unit'],items)
  agg('نقاط المؤسس','installers',['total_points','total_billed_amount'],lambda c:'SELECT id AS k, '+', '.join(['name AS nm']+[f'{cents(x)} AS {x}' for x in c])+' FROM installers')
  agg('سجل النقاط','installer_points',['points'],lambda c:'SELECT COUNT(*) AS n'+(f", SUM({cents('points')}) AS p" if 'points' in c else '')+' FROM installer_points')
  agg('رصيد المورد','suppliers',['current_balance','opening_balance','total_debt_iqd','total_debt_usd'],lambda c:'SELECT id AS k FROM suppliers' if not c else 'SELECT id AS k, '+', '.join(f'{cents(x)} AS {x}' for x in c)+' FROM suppliers')
  agg('سندات القبض','customer_receipt_vouchers',['paid_amount','amount'],lambda c:'SELECT COUNT(*) AS n'+''.join(f', SUM({cents(x)}) AS {x}' for x in c)+' FROM customer_receipt_vouchers')
  agg('فواتير الموردين','supplier_invoices',['total_amount','amount_paid'],lambda c:'SELECT COUNT(*) AS n'+''.join(f', SUM({cents(x)}) AS {x}' for x in c)+' FROM supplier_invoices')
  agg('المرتجعات','returns',['total_amount','amount'],lambda c:'SELECT COUNT(*) AS n'+''.join(f', SUM({cents(x)}) AS {x}' for x in c)+' FROM returns')
  if like: s.cols.update(like.cols)
  db.row_factory=None
  return s
def verify(b,db):
  a=take(db,like=b); out=[]
  add=out.append
  byu={}
  for i,u in a.custUuid.items():
    if u: byu.setdefault(u,i)
  m={}
  for i in b.custDebt:
    if i in a.custDebt: m[i]=i
    else:
      u=b.custUuid.get(i); to=byu.get(u) if u else None
      if to is not None: m[i]=to
      else: add(f'اختفى العميل {b.custName[i]} #{i}')
  exp={}
  for f,t in m.items(): exp[t]=exp.get(t,0)+b.custDebt[f]
  for i,cv in exp.items():
    if a.custDebt.get(i,0)!=cv: add(f'تغير رصيد #{i}: {cv} -> {a.custDebt.get(i,0)}')
  for i,cv in a.custDebt.items():
    if i not in exp and cv!=0: add(f'عميل جديد #{i}')
  co=lambda x: -1 if x is None else m.get(x,x)
  for i,sig in b.tx.items():
    s=a.tx.get(i)
    if s is None: add(f'حذفت معاملة #{i}')
    elif s!=sig: add(f'تغيرت معاملة #{i}: {sig} -> {s}')
    elif (a.txCust.get(i) if a.txCust.get(i) is not None else -1)!=co(b.txCust.get(i)): add(f'انتقلت معاملة #{i}')
  for i in a.tx:
    if i not in b.tx: add(f'أضيفت معاملة #{i}')
  for i,sig in b.inv.items():
    s=a.inv.get(i)
    if s is None: add(f'حذفت فاتورة #{i}')
    elif s!=sig: add(f'تغيرت فاتورة #{i}: {sig} -> {s}')
    elif (a.invCust.get(i) if a.invCust.get(i) is not None else -1)!=co(b.invCust.get(i)): add(f'انتقلت فاتورة #{i}')
    n=b.invNumber.get(i)
    if n and a.invNumber.get(i)!=n: add(f'تغير رقم فاتورة #{i}: {n} -> {a.invNumber.get(i)}')
  for i in a.inv:
    if i not in b.inv: add(f'أضيفت فاتورة #{i}')
  for k,v in b.extra.items():
    if a.extra.get(k)!=v: add(f'تغير {k}: {v} -> {a.extra.get(k)}')
  if b.totalDebt!=a.totalDebt and not out: add('تغير المجموع')
  return out,a
