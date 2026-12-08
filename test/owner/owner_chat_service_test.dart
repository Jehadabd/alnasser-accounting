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

  test('render.yaml: مجاني، Docker، الأسرار تُطلب عند الإنشاء، ومستودع الحالة باسم الحساب', () {
    final y = OwnerChatService.renderYaml('jihad');
    expect(y, contains('    plan: free\n'));
    expect(y, contains('    runtime: docker\n'));
    expect(y, contains('    healthCheckPath: /ping\n'));
    expect(y, contains('      - key: ACCESS_KEY\n        sync: false\n'));
    expect(y, contains('      - key: GH_TOKEN\n        sync: false\n'));
    expect(y, contains('        value: jihad/alnaser-owner-chat-state\n'));
    expect(y, isNot(contains(RegExp(r'ghp_|github_pat_')))); // لا أسرار في المستودع العام
  });

  test('رابط Deploy to Render يشير إلى مستودع الكود', () {
    expect(OwnerChatService.renderDeployUrl('jihad'), 'https://render.com/deploy?repo=https://github.com/jihad/alnaser-owner-chat');
  });

  test('الأيقونات تُرفع نصاً (icons.json) لا صوراً ثنائية، و config.js موجود', () async {
    expect(OwnerChatService.files.where((f) => f.endsWith('.png')), isEmpty);
    final zip = ZipDecoder().decodeBytes(await OwnerChatService.buildZip());
    final icons = jsonDecode(utf8.decode(zip.findFile('public/icons.json')!.content as List<int>)) as Map;
    expect(icons.keys, containsAll(['icon-180.png', 'icon-192.png', 'icon-512.png', 'icon-maskable-512.png']));
    expect(utf8.decode(zip.findFile('public/config.js')!.content as List<int>), contains("window.OC_ENGINE = '';"));
  });

  test('ملفات الواجهة المستقلة تشير إلى المحرك، وإعدادات المنصات لا تخزّن sw.js', () {
    expect(OwnerChatService.uiConfig('https://x.onrender.com'), contains('window.OC_ENGINE = "https://x.onrender.com";'));
    expect(OwnerChatService.netlifyHeaders(), contains('/sw.js\n  Cache-Control: no-cache'));
    expect((jsonDecode(OwnerChatService.vercelJson()) as Map)['headers'], isNotEmpty);
    expect(((jsonDecode(OwnerChatService.firebaseJson()) as Map)['hosting'] as Map)['public'], '.');
  });

  test('رمز ليس من GitHub يُرفض قبل أي اتصال ولا يُحفظ', () async {
    await expectLater(OwnerChatService.deployGithub('hf_abc', (_) {}), throwsA(isA<OwnerChatDeployException>()));
    expect(await OwnerChatService.ghToken(), '');
  });

  test('رمز Northflank فارغ/قصير يُرفض قبل أي اتصال ولا يُحفظ', () async {
    await expectLater(OwnerChatService.deployNorthflank('ghp_x', 'abc', (_) {}), throwsA(isA<OwnerChatDeployException>()));
    expect(await OwnerChatService.nfToken(), '');
  });

  test('رابط Northflank يُستخرج من الرد أياً كان موضعه', () {
    expect(
      OwnerChatService.findCodeRunHost({
        'data': {
          'ports': [
            {'name': 'p01', 'dns': 'p01--owner-chat--abc123.code.run'}
          ]
        }
      }),
      'https://p01--owner-chat--abc123.code.run',
    );
    expect(OwnerChatService.findCodeRunHost({'x': 'https://example.com'}), isNull);
  });
}
