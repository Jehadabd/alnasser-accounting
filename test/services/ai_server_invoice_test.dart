// test/services/ai_server_invoice_test.dart
//
// 💳 فاتورة المورد بذكاء الباقة: كل طلبات النموذج (القراءة + المطابقة) تمر بالخادم بالتذكرة،
// ولا يُستعمل أي مفتاح للمحل ولا يخرج طلب لمزوّد مباشرة. كل فاتورة بجلستها (لا حالة عامة).

import 'dart:convert';
import 'dart:typed_data';

import 'package:alnaser/models/product.dart';
import 'package:alnaser/owner/ai_invoice/ai_invoice_engine.dart';
import 'package:alnaser/owner/ai_invoice/ai_invoice_service.dart' show AiInvoiceResult;
import 'package:alnaser/owner/ai_invoice/ai_server_invoice.dart';
import 'package:alnaser/sales_agent/sales_agent_client.dart' show SalesAgentException;
import 'package:alnaser/services/ai_models/ai_models_config.dart';
import 'package:alnaser/services/ai_models/ai_router.dart';
import 'package:alnaser/services/ai_models/ai_vision_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AiModelsStore.memorySecureForTest = {};
    AiModelsStore.resetForTest();
    AiRouter.resetForTest();
  });
  Product lamp() => Product(id: 3, name: 'مصباح ليد 12 واط ابيض', unit: 'piece', unitPrice: 0, price1: 0, createdAt: DateTime(2026), lastModifiedAt: DateTime(2026));

  /// رد خادم وهمي: أول طلب قراءة (اسم [name])، والثاني مطابقة.
  AiServerSend fakeServer(String name, List<String> log, {Duration delay = Duration.zero}) {
    var n = 0;
    return (messages, timeout) async {
      await Future<void>.delayed(delay);
      log.add(jsonEncode(messages));
      n++;
      if (n == 1) {
        return jsonEncode({
          'line_items': [
            {'row_no': 1, 'original_name': name, 'qty': 2, 'price': 1000, 'amount': 2000}
          ],
          'rows_count': 1,
        });
      }
      return jsonEncode({
        'lines': [
          {'i': 0, 'matched_product_id': 3, 'confidence': 0.95, 'reason': 'تطابق'}
        ]
      });
    };
  }

  Future<AiInvoiceResult> read(AiServerSession s) => AiInvoiceEngine.run(
        chainOverride: s.chain,
        keysOverride: s.keys,
        complete: s.complete,
        bytes: Uint8List.fromList([137, 80, 78, 71]),
        mimeType: 'image/png',
        products: [lamp()],
        aliases: const [],
        supplierId: null,
      );

  test('القراءة والمطابقة عبر الخادم بالتذكرة، وبلا أي طلب لمزوّد', () async {
    // المحل عنده مفتاح Groq: يجب ألا يُستعمل
    await AiModelsStore.saveConfig(AiModelsConfig(models: [AiModelEntry(provider: AiProvider.groq, model: 'q')]));
    await AiModelsStore.addKey(AiProvider.groq, 'gsk_test_0123456789');
    AiVisionClient.clientForTest = MockClient((req) async => fail('طلب مباشر لمزوّد: ${req.url}'));
    final log = <String>[];
    var closed = false;
    final s = AiServerSession('TICKET1234567890', 12, 100, send: fakeServer('مصباح ليد 12 واط', log), onClose: () => closed = true);
    final r = await read(s);
    expect(log.length, 2, reason: 'قراءة ثم مطابقة');
    expect([for (final m in log) m.contains('image_url')], [true, false], reason: 'الصورة للقارئ فقط');
    expect(r.lines.single.productId, 3);
    expect(s.chain.single.shownName, 'ذكاء الباقة (12 من 100)');
    s.close();
    expect(closed, isTrue);
  });

  test('فاتورتان في الوقت نفسه: كل واحدة بتذكرتها وخادمها ولا تتداخلان', () async {
    final logA = <String>[];
    final logB = <String>[];
    final a = AiServerSession('TICKET_A_123456', 1, 100, send: fakeServer('مصباح ليد 12 واط', logA, delay: const Duration(milliseconds: 30)));
    final b = AiServerSession('TICKET_B_123456', 2, 100, send: fakeServer('مصباح ليد 12 واط', logB));
    final rs = await Future.wait([read(a), read(b)]);
    expect(logA.length, 2);
    expect(logB.length, 2);
    expect(rs.every((r) => r.lines.single.productId == 3), isTrue);
  });

  test('رد الخادم بخطأ يتحول خطأ نموذج مفهوماً (429 = نفد الرصيد)، والـ PDF يُرفض قبل الإرسال', () async {
    final s = AiServerSession('TICKET_C_123456', 1, 1, send: (m, t) async => throw SalesAgentException('انتهى رصيد الفواتير', 429));
    await expectLater(
      s.complete(provider: AiProvider.openrouter, model: 'm', apiKey: 'plan', prompt: 'p'),
      throwsA(isA<AiCallException>().having((e) => e.kind, 'kind', AiErrorKind.quota)),
    );
    await expectLater(
      s.complete(provider: AiProvider.openrouter, model: 'm', apiKey: 'plan', prompt: 'p', files: [AiBlob(Uint8List.fromList([37, 80, 68, 70]), 'application/pdf')]),
      throwsA(isA<AiCallException>().having((e) => e.kind, 'kind', AiErrorKind.badRequest)),
    );
  });
}
