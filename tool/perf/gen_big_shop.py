# مولّد «محل 20 سنة»: مخطط البرنامج الحالي منسوخ من قاعدة الاختبار + بيانات واقعية.
import sqlite3, random, os, sys, time, datetime, heapq
SRC, DST = sys.argv[1], sys.argv[2]
YEARS = int(os.environ.get('YEARS', 20)); PER_DAY = int(os.environ.get('PER_DAY', 60))
N_P = int(os.environ.get('PRODUCTS', 8000)); N_C = int(os.environ.get('CUSTOMERS', 15000))
random.seed(20)
t0 = time.time()
if os.path.exists(DST): os.remove(DST)
src = sqlite3.connect(f'file:{SRC}?mode=ro&immutable=1', uri=True)
db = sqlite3.connect(DST)
for p in ['journal_mode=OFF', 'synchronous=OFF', 'cache_size=-400000', 'locking_mode=EXCLUSIVE', 'temp_store=MEMORY']:
    db.execute('PRAGMA ' + p)
GEN = {'customers','products','invoices','invoice_items','transactions','stock_movements','journal_entries','journal_lines',
       'financial_audit_log','journal_history','fin_black_box','invoice_snapshots','invoice_edit_events','suppliers',
       'purchase_invoices','purchase_invoice_items','products_fts'}
FK = {'invoice_id','customer_id','product_id','entry_id','supplier_id','return_id','product_sync_uuid','source_id','party_id'}
objs = src.execute("select type,name,tbl_name,sql from sqlite_master where sql is not null and name not like 'sqlite_%'").fetchall()
tables = [o for o in objs if o[0]=='table' and not (o[1].startswith('products_fts_'))]
for _, n, _, sql in tables: db.execute(sql)
db.execute(f"ATTACH 'file:{SRC}?mode=ro&immutable=1' AS src")
copied = []
for _, n, _, _ in tables:
    if n in GEN or n.startswith('products_fts'): continue
    cols = [r[1] for r in src.execute(f'pragma table_info("{n}")')]
    if set(cols) & FK: continue
    db.execute(f'INSERT INTO main."{n}" SELECT * FROM src."{n}"'); copied.append(n)
db.commit(); db.execute('DETACH src')
db.execute(f"PRAGMA user_version = {src.execute('pragma user_version').fetchone()[0]}")
acc = {code: i for i, code in src.execute('select id, code from accounts')}
CASH, AR, SALES, COGS, INV = acc['1101'], acc['1201'], acc['41'], acc['51'], acc['1301']
snap_tpl = [r[0] for r in src.execute("select items_json from invoice_snapshots where snapshot_type='original' limit 200")]
ev_tpl = src.execute("select items_before, items_after from invoice_edit_events where items_before is not null limit 100").fetchall()
jh_tpl = src.execute("select entry_json, lines_json from journal_history limit 100").fetchall()
au_tpl = [r[0] for r in src.execute("select new_values from financial_audit_log where entity_type='invoice' and new_values is not null limit 100")]
print('schema+config', len(copied), 'tables', round(time.time()-t0,1), 's', flush=True)

start = datetime.datetime(2026 - YEARS, 1, 1, 8)
days = YEARS * 365
def iso(d): return d.isoformat(timespec='microseconds')
def c(x): return int(round(x * 100))
# المواد
prods = []
for i in range(1, N_P + 1):
    cost = random.choice([250, 500, 750, 1000, 1500, 2500, 5000, 7500, 12000, 25000])
    prods.append((i, f'مادة {i} {random.choice(["كيبل","مفتاح","سويج","لمبة","بلك","قاطع","سلك","حنفية","انبوب","برغي"])}', 'قطعة',
                  cost * 1.25, cost, f'p{i:06d}', f'mada {i}', iso(start), c(cost*1.25), c(cost)))
db.executemany('INSERT INTO products (id,name,unit,unit_price,cost_price,sync_uuid,name_norm,created_at,unit_price_cents,cost_price_cents) VALUES (?,?,?,?,?,?,?,?,?,?)', prods)
stock = {i: 0.0 for i in range(1, N_P + 1)}
mv = []
for i in range(1, N_P + 1):
    q = random.randint(20, 200); stock[i] += q
    mv.append((f'opening_p{i:06d}', f'p{i:06d}', q, 'opening', None, iso(start)))
# الزبائن والموردون
db.executemany('INSERT INTO customers (id,name,phone,sync_uuid,created_at,is_created_by_me,current_total_debt) VALUES (?,?,?,?,?,1,0)',
               [(i, f'زبون {i}', f'0770{i:07d}', f'c{i:06d}', iso(start)) for i in range(1, N_C + 1)])
db.executemany('INSERT INTO suppliers (id,name,currency,created_at,updated_at) VALUES (?,?,?,?,?)', [(i, f'مورد {i}', 'IQD', iso(start), iso(start)) for i in range(1, 151)])
# الحركة اليومية
inv, items, txs, snaps, audit, je, jl, ev, jh, pinv, pitems = [], [], [], [], [], [], [], [], [], [], []
iid = itid = jid = jlid = piid = piit = 0
pending = []  # (date, customer, amount) تسديدات لاحقة
seq = {}
def entry(date, desc, st, sid, lines):
    global jid, jlid
    jid += 1
    je.append((jid, jid, iso(date), desc, st, sid, f'{st}|{sid}', iso(date)))
    for a, d, cr, pt, pid in lines:
        jlid += 1; jl.append((jlid, jid, a, d, cr, pt, pid, 'IQD'))
def flush():
    global inv, items, txs, snaps, audit, je, jl, ev, jh, pinv, pitems, mv
    db.executemany('INSERT INTO invoices (id,invoice_date,total_amount,final_total,customer_name,customer_id,amount_paid_on_invoice,discount,loading_fee,status,payment_type,created_at,last_modified_at,invoice_uuid,version,is_created_by_me,invoice_number,invoice_year,invoice_month,total_amount_cents,final_total_cents,amount_paid_cents,is_deleted,monthly_sequence_number) VALUES (?,?,?,?,?,?,?,0,0,?,?,?,?,?,?,1,?,?,?,?,?,?,0,?)', inv)
    db.executemany('INSERT INTO invoice_items (id,invoice_id,product_name,unit,unit_price,cost_price,quantity_individual,applied_price,item_total,product_id,actual_cost_price,product_sync_uuid,unique_id,units_in_large_unit,quantity_large_unit,item_total_cents,unit_price_cents,applied_price_cents,cost_price_cents) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,1,0,?,?,?,?)', items)
    db.executemany('INSERT INTO invoice_snapshots (invoice_id,version_number,snapshot_type,customer_name,invoice_date,payment_type,total_amount,discount,amount_paid,loading_fee,items_json,created_at) VALUES (?,?,?,?,?,?,?,0,?,0,?,?)', snaps)
    db.executemany("INSERT INTO financial_audit_log (operation_type,entity_type,entity_id,new_values,created_at) VALUES (?,?,?,?,?)", audit)
    db.executemany('INSERT INTO journal_entries (id,entry_number,entry_date,description,source_type,source_id,source_hash,created_at) VALUES (?,?,?,?,?,?,?,?)', je)
    db.executemany('INSERT INTO journal_lines (id,entry_id,account_id,debit,credit,party_type,party_id,currency) VALUES (?,?,?,?,?,?,?,?)', jl)
    db.executemany('INSERT INTO invoice_edit_events (invoice_id,event_date,invoice_date,total_before,total_after,items_before,items_after,edited_at,created_at,summary) VALUES (?,?,?,?,?,?,?,?,?,?)', ev)
    db.executemany('INSERT INTO journal_history (entry_id,entry_number,entry_date,description,source_type,source_id,action,reason,archived_at,entry_json,lines_json) VALUES (?,?,?,?,?,?,?,?,?,?,?)', jh)
    db.executemany('INSERT INTO purchase_invoices (id,invoice_number,supplier_id,total_amount,paid_amount,currency,status,date,last_modified_at) VALUES (?,?,?,?,?,?,?,?,?)', pinv)
    db.executemany('INSERT INTO purchase_invoice_items (id,invoice_id,product_id,unit_name,quantity,unit_price,conversion_factor,total_price,received_quantity) VALUES (?,?,?,?,?,?,1,?,?)', pitems)
    db.executemany('INSERT INTO stock_movements (movement_uuid,product_sync_uuid,delta,kind,note,created_at) VALUES (?,?,?,?,?,?)', mv)
    db.commit()
    inv, items, txsx, snaps, audit, je, jl, ev, jh, pinv, pitems, mv = [], [], None, [], [], [], [], [], [], [], [], []
for d in range(days):
    day = start + datetime.timedelta(days=d)
    # مشتريات: 3 فواتير يومياً
    for _ in range(3):
        piid += 1; tot = 0
        for _ in range(4):
            p = random.randint(1, N_P); q = random.randint(10, 60); piit += 1
            tot += q * prods[p-1][4]; stock[p] += q
            pitems.append((piit, piid, p, 'قطعة', q, prods[p-1][4], q * prods[p-1][4], q))
            mv.append((f'pm{piit}', f'p{p:06d}', q, 'purchase', 'فاتورة شراء', iso(day)))
        paid = tot if random.random() < 0.5 else 0
        pinv.append((piid, f'P{piid}', random.randint(1, 150), tot, paid, 'IQD', 'confirmed', iso(day), iso(day)))
    for k in range(PER_DAY):
        when = day + datetime.timedelta(minutes=k * (600 // PER_DAY))
        iid += 1; cust = random.randint(1, N_C); credit = random.random() < 0.4
        key = (when.year, when.month); seq[key] = seq.get(key, 0) + 1
        total = cost = 0
        for _ in range(random.randint(1, 6)):
            p = random.randint(1, N_P); q = random.randint(1, 5); pr = prods[p-1]; itid += 1
            line = q * pr[3]; total += line; cost += q * pr[4]; stock[p] -= q
            items.append((itid, iid, pr[1], 'قطعة', pr[3], pr[4], q, pr[3], line, p, pr[4], pr[5], f'u{itid}', c(line), c(pr[3]), c(pr[3]), c(pr[4])))
        paid = total if not credit else round(total * random.choice([0, 0, 0.25, 0.5]))
        pt = 'دين' if credit else 'نقد'
        inv.append((iid, iso(when), total, total, f'زبون {cust}', cust, paid, 'محفوظة', pt, iso(when), iso(when), f'inv_{iid}', 1,
                    f'1{when.year}{when.month}{seq[key]}', when.year, when.month, c(total), c(total), c(paid), seq[key]))
        snaps.append((iid, 1, 'original', f'زبون {cust}', iso(when), pt, total, paid, random.choice(snap_tpl), iso(when)))
        audit.append(('invoice_create', 'invoice', iid, random.choice(au_tpl), iso(when)))
        audit.append(('invoice_create', 'customer', cust, '{"debt":0}', iso(when)))
        lines = [(CASH, paid, 0, None, None)] if paid else []
        if total - paid > 0: lines.append((AR, total - paid, 0, 'customer', cust))
        lines += [(SALES, 0, total, None, None), (COGS, cost, 0, None, None), (INV, 0, cost, None, None)]
        entry(when, f'فاتورة بيع #{iid}', 'invoice', iid, lines)
        if credit and total - paid > 0:
            txs.append([cust, total - paid, iso(when), iid, 'invoice_debt_sync', f'recon_inv_{iid}'])
            if random.random() < 0.75:
                pay_day = when + datetime.timedelta(days=random.randint(3, 90))
                txs.append([cust, -(total - paid), iso(pay_day), None, 'manual_payment', f'pay_{iid}'])
        if random.random() < 0.03:  # تعديل نادر كالواقع
            for v in range(2, 2 + random.randint(1, 2)):
                b, a = random.choice(ev_tpl); ej, lj = random.choice(jh_tpl)
                ev.append((iid, iso(when), iso(when), total, total, b, a, iso(when), iso(when), 'تعديل'))
                jh.append((jid, jid, iso(when), 'قيد مستبدل', 'invoice', iid, 'replaced', 'تعديل فاتورة', iso(when), ej, lj))
                snaps.append((iid, v, 'after_edit', f'زبون {cust}', iso(when), pt, total, paid, random.choice(snap_tpl), iso(when)))
    if d % 365 == 364:
        flush(); print('year', d // 365 + 1, 'invoices', iid, round(time.time()-t0), 's', flush=True)
flush()
# المعاملات بترتيب زمني لكل زبون: الرصيد قبل/بعد، والصندوق الأسود، وقيود التسديد
end = start + datetime.timedelta(days=days)
txs = [t for t in txs if t[2] < iso(end)]
txs.sort(key=lambda t: (t[0], t[2]))
bal = {}; rows = []; bb = []
for n, (cust, amt, date, inv_id, typ, uid) in enumerate(txs, 1):
    b0 = bal.get(cust, 0.0); b1 = b0 + amt; bal[cust] = b1
    rows.append((n, cust, amt, date, inv_id, typ, uid, uid, b0, b1, date, c(amt), c(b0), c(b1)))
    bb.append((date[:19], 'debt', cust, inv_id, uid, typ, date, b0, b1, b1))
    if typ == 'manual_payment':
        entry(datetime.datetime.fromisoformat(date), 'تسديد', 'customer_tx', n, [(CASH, -amt, 0, None, None), (AR, 0, -amt, 'customer', cust)])
db.executemany('INSERT INTO transactions (id,customer_id,amount_changed,transaction_date,invoice_id,transaction_type,transaction_uuid,sync_uuid,balance_before_transaction,new_balance_after_transaction,created_at,amount_changed_cents,balance_before_cents,new_balance_after_cents,is_deleted,is_created_by_me) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,1)', rows)
db.executemany('INSERT INTO fin_black_box (at,kind,customer_id,invoice_id,tx_uuid,tx_type,tx_date,old_value,new_value,tx_sum) VALUES (?,?,?,?,?,?,?,?,?,?)', bb)
db.executemany('UPDATE customers SET current_total_debt = ?, current_total_debt_cents = ? WHERE id = ?', [(v, c(v), k) for k, v in bal.items()])
db.executemany('UPDATE products SET stock_quantity = ? WHERE id = ?', [(v, k) for k, v in stock.items()])
flush()
print('data done', iid, 'invoices', len(rows), 'tx', round(time.time()-t0), 's', flush=True)
for typ in ('index', 'view'):
    for o in objs:
        if o[0] == typ and not o[1].startswith('products_fts'):
            try: db.execute(o[3])
            except Exception as e: print('skip', o[1], e)
db.execute("INSERT INTO products_fts(products_fts) VALUES('rebuild')")
for o in objs:
    if o[0] == 'trigger':
        try: db.execute(o[3])
        except Exception as e: print('skip trg', o[1], e)
db.commit()
db.execute('PRAGMA journal_mode=WAL'); db.execute('ANALYZE'); db.commit(); db.close()
print('done', round(os.path.getsize(DST)/1048576), 'MB', round(time.time()-t0), 's')
