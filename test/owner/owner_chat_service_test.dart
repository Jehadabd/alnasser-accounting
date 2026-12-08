// اختبار «رسائل المالك» على كود البرنامج نفسه: العنوان، المفتاح، وحزمة الخادم.
import 'dart:convert';

import 'package:alnaser/owner/owner_chat/owner_chat_service.dart';
import 'package:archive/archive.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('normalizeUrl يأخذ الأصل فقط ويضيف https', () {
    expect(OwnerChatService.normalizeUrl('chat.example.com'), 'https://chat.example.com');
    expect(OwnerChatService.normalizeUrl(' https://chat.example.com/ws?k=1 '), 'https://chat.example.com');
    expect(OwnerChatService.normalizeUrl('https://chat.example.com:443/'), 'https://chat.example.com');
    expect(OwnerChatService.normalizeUrl('http://192.168.1.5:8080/x'), 'http://192.168.1.5:8080');
    expect(OwnerChatService.normalizeUrl(''), isNull);
    expect(OwnerChatService.normalizeUrl('ftp://x.com'), isNull);
  });

  test('المفتاح ثابت بين الاستدعاءات ويتغير عند الطلب فقط', () async {
    final a = await OwnerChatService.key();
    expect(a.length, 32);
    expect(await OwnerChatService.key(), a);
    final b = await OwnerChatService.rotateKey();
    expect(b, isNot(a));
    expect(await OwnerChatService.key(), b);
  });

  test('رابط الآيفون يحمل المفتاح في الجزء بعد # (لا يصل للخادم في السجلات)', () {
    expect(OwnerChatService.iphoneLink('https://c.example.com', 'abc'), 'https://c.example.com/#k=abc');
  });

  test('الحزمة فيها كل ملفات الخادم و‎.env بالمفتاح الحالي', () async {
    final key = await OwnerChatService.key();
    final zip = ZipDecoder().decodeBytes(await OwnerChatService.buildZip());
    final names = zip.files.map((f) => f.name).toSet();
    for (final f in OwnerChatService.files) {
      expect(names, contains(f), reason: f);
    }
    final env = utf8.decode(zip.findFile('.env')!.content as List<int>);
    expect(env.trim(), 'ACCESS_KEY=$key');
    final server = utf8.decode(zip.findFile('server.js')!.content as List<int>);
    expect(server, contains("app: 'owner-chat'"));
  });

  test('عنوان مساحة Hugging Face يُبنى بقاعدتها', () {
    expect(OwnerChatService.hfHost('Jihad_Ali/alnaser-owner-chat'), 'https://jihad-ali-alnaser-owner-chat.hf.space');
    expect(OwnerChatService.hfHost('abc/alnaser-owner-chat'), 'https://abc-alnaser-owner-chat.hf.space');
  });

  test('README المساحة يعلن Docker على المنفذ 8080 (ما يقرأه Hugging Face)', () {
    final r = OwnerChatService.hfReadme();
    expect(r.startsWith('---\n'), isTrue);
    expect(r, contains('sdk: docker\n'));
    expect(r, contains('app_port: 8080\n'));
  });

  test('الأيقونات تُرفع نصاً (icons.json) لا صوراً ثنائية', () async {
    expect(OwnerChatService.files.where((f) => f.endsWith('.png')), isEmpty);
    final zip = ZipDecoder().decodeBytes(await OwnerChatService.buildZip());
    final icons = jsonDecode(utf8.decode(zip.findFile('public/icons.json')!.content as List<int>)) as Map;
    expect(icons.keys, containsAll(['icon-180.png', 'icon-192.png', 'icon-512.png', 'icon-maskable-512.png']));
  });

  test('رمز ليس من Hugging Face يُرفض قبل أي اتصال', () async {
    await expectLater(OwnerChatService.deployHf('abc', (_) {}), throwsA(isA<OwnerChatDeployException>()));
    expect(await OwnerChatService.hfToken(), '');
  });
}
