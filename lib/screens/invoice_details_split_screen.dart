import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart'; 
import '../models/purchase_invoice.dart';
import '../models/purchase_invoice_item.dart';
import '../services/purchase_service.dart';
import 'create_purchase_invoice_screen.dart';
import 'suppliers/supplier_ui.dart' show cancelPurchaseInvoiceFlow, invoiceStatusLabel;
import '../accounting/screens/acc_ui.dart' show accAppBar, accRoute;

class InvoiceDetailsSplitScreen extends StatefulWidget {
  final int invoiceId;

  const InvoiceDetailsSplitScreen({Key? key, required this.invoiceId}) : super(key: key);

  @override
  State<InvoiceDetailsSplitScreen> createState() => _InvoiceDetailsSplitScreenState();
}

class _InvoiceDetailsSplitScreenState extends State<InvoiceDetailsSplitScreen> {
  static final NumberFormat _moneyFmt = NumberFormat('#,##0.##', 'en_US');
  static final NumberFormat _qtyFmt = NumberFormat('#,##0.###', 'en_US');

  bool _isLoading = true;
  String? _error;
  PurchaseInvoice? _invoice;
  List<PurchaseInvoiceItem> _items = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    final service = context.read<PurchaseService>();
    try {
      final items = await service.getInvoiceItems(widget.invoiceId);
      final invoice = await service.getInvoiceById(widget.invoiceId);
      // 🛡️ الشاشة قد تُغلق أثناء التحميل (setState بعد الإغلاق يرمي خطأ)
      if (!mounted) return;
      setState(() {
        _items = items;
        _invoice = invoice;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'تعذّر تحميل الفاتورة: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('تفاصيل الفاتورة')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? '', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadData,
                icon: const Icon(Icons.refresh),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    if (_invoice == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('تفاصيل الفاتورة')),
        body: const Center(child: Text('الفاتورة غير موجودة')),
      );
    }

    final inv = _invoice!;
    final cancelled = inv.status == 'cancelled';
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: accAppBar(
        'فاتورة شراء ${inv.invoiceNumber}',
        icon: Icons.receipt_long_rounded,
        subtitle: 'الحالة: ${invoiceStatusLabel(inv.status)}',
        actions: [
          if (!cancelled)
            IconButton(
              icon: const Icon(Icons.edit_rounded),
              tooltip: 'تعديل الفاتورة',
              onPressed: () async {
                await Navigator.push(context, accRoute<void>(CreatePurchaseInvoiceScreen(existingInvoice: inv)));
                if (mounted) _loadData(); // Reload after edit
              },
            ),
          if (!cancelled)
            IconButton(
              icon: const Icon(Icons.block_rounded, color: Color(0xFFFCA5A5)),
              tooltip: 'إلغاء الفاتورة',
              onPressed: () async {
                if (await cancelPurchaseInvoiceFlow(context, inv) && mounted) _loadData();
              },
            ),
        ],
      ),
      body: Row(
        children: [
          // ⬅️ Left: Attachment (50%)
          Expanded(
            flex: 12,
            child: _buildLeftAttachmentPane(),
          ),
          
          const VerticalDivider(width: 1, color: Colors.black12),

          // ➡️ Right: Data (50%)
          Expanded(
            flex: 10,
            child: _buildRightDataPane(),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftAttachmentPane() {
    final path = _invoice?.attachmentPath;
    if (path == null) {
      return Container(
        color: Colors.white,
        child: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.insert_drive_file_outlined, size: 64, color: Colors.grey),
              SizedBox(height: 16),
              Text('لا يوجد ملف مرفق لهذه الفاتورة', style: TextStyle(color: Colors.grey)),
            ],
          ),
        ),
      );
    }

    final file = File(path);
    if (!file.existsSync()) {
      return const Center(child: Text('الملف المرفق غير موجود على هذا الجهاز'));
    }

    final ext = path.split('.').last.toLowerCase();
    
    // 📄 PDF Preview
    if (ext == 'pdf') {
      return PdfPreview(
        build: (format) => file.readAsBytes(),
        useActions: false,
        canChangePageFormat: false,
        canChangeOrientation: false,
        canDebug: false,
        loadingWidget: const Center(child: CircularProgressIndicator()),
      );
    }
    
    // 🖼️ Image Preview
    if (['jpg', 'jpeg', 'png'].contains(ext)) {
      return Container(
        color: Colors.black,
        child: InteractiveViewer(
          child: Image.file(file, fit: BoxFit.contain),
        ),
      );
    }

    return Center(child: Text('نوع الملف غير مدعوم للعرض المباشر: $ext'));
  }

  Widget _buildRightDataPane() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSummarySection(),
          const SizedBox(height: 32),
          _buildItemsSection(),
        ],
      ),
    );
  }

  Widget _buildSummarySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('ملخص المبالغ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: _buildValueCard('الإجمالي', _invoice!.totalAmount, Colors.blue)),
            const SizedBox(width: 12),
            Expanded(child: _buildValueCard('الواصل', _invoice!.paidAmount, Colors.green)),
            const SizedBox(width: 12),
            // المسودة والملغاة لا دين عليها: المتبقي صفر (كان يُعرض الإجمالي كأنه دين)
            Expanded(
                child: _buildValueCard(
                    'المتبقي', _invoice!.status == 'confirmed' ? _invoice!.remainingAmount : 0, Colors.red,
                    isBold: true)),
          ],
        ),
        const SizedBox(height: 12),
        _buildStatusRow(),
      ],
    );
  }

  Widget _buildStatusRow() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 20, color: Colors.blueGrey),
          const SizedBox(width: 8),
          const Text('حالة الفاتورة:', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: _getStatusColor(_invoice!.status).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              _invoice!.statusArabic,
              style: TextStyle(color: _getStatusColor(_invoice!.status), fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'cancelled': return Colors.red;
      case 'draft': return Colors.grey;
      case 'confirmed': return Colors.blue;
      case 'partial': return Colors.orange;
      case 'paid': return Colors.green;
      default: return Colors.blue;
    }
  }

  Widget _buildValueCard(String title, double value, Color color, {bool isBold = false}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 10, offset: const Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 11, color: Colors.grey[500])),
          const SizedBox(height: 4),
          Text(
            '${_formatNumber(value)} ${_invoice!.currency}',
            style: TextStyle(
              fontSize: 14, 
              fontWeight: isBold ? FontWeight.bold : FontWeight.w600, 
              color: isBold ? color : const Color(0xFF1E293B)
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemsSection() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 15, offset: const Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
           Padding(
            padding: const EdgeInsets.all(20.0),
            child: Row(
              children: [
                const Icon(Icons.inventory_2_outlined, color: Colors.blue),
                const SizedBox(width: 12),
                const Text('أصناف الفاتورة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const Spacer(),
                Text('${_items.length} أصناف', style: TextStyle(color: Colors.grey[500])),
              ],
            ),
          ),
          const Divider(height: 1),
          Material(type: MaterialType.transparency, child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _items.length,
            separatorBuilder: (context, index) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final item = _items[index];
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                title: Text(item.productName ?? 'منتج غير معروف', style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${_qtyFmt.format(item.quantity)} ${item.unitName} × ${_formatNumber(item.unitPrice)}'),
                trailing: Text(
                  '${_formatNumber(item.totalPrice)} ${_invoice!.currency}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              );
            },
          )),
        ],
      ),
    );
  }

  // #,##0.## — مبالغ الدولار تحتفظ بكسورها (كانت تُقرَّب لرقم صحيح)
  String _formatNumber(double number) => _moneyFmt.format(number);
}
