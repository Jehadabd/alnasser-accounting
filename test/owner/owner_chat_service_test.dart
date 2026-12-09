// اختبار «رسائل المالك» على كود البرنامج نفسه: العنوان، المفتاح، وحزمة الخادم.
import 'dart:convert';
import 'dart:io';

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

  test('رابط المستودع العام باسم الحساب', () {
    expect(OwnerChatService.repoUrl('jihad'), 'https://github.com/jihad/alnaser-owner-chat');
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

  test('hostless.yaml يُرفع مع الكود، ونص ‎.env فيه المتغيرات الثلاثة فقط', () async {
    expect(OwnerChatService.files, contains('hostless.yaml'));
    final zip = ZipDecoder().decodeBytes(await OwnerChatService.buildZip());
    final y = utf8.decode(zip.findFile('hostless.yaml')!.content as List<int>);
    expect(y, contains('system: docker'));
    expect(y, contains('dockerfile_path: Dockerfile'));
    expect(y, isNot(contains('8080')));
    final env = OwnerChatService.engineEnv('k1', 'ghp_x', 'me');
    expect(env.trim().split('\n'), ['ACCESS_KEY=k1', 'GH_TOKEN=ghp_x', 'STATE_REPO=me/${OwnerChatService.stateRepo}']);
  });

  test('ملف ‎.env المؤقت يُكتب في مجلد المؤقتات ويُحذف', () async {
    final f = await OwnerChatService.writeEnvFile(OwnerChatService.engineEnv('k1', 'ghp_x', 'me'));
    expect(f.path.startsWith(Directory.systemTemp.path), isTrue);
    expect(await f.readAsString(), contains('GH_TOKEN=ghp_x'));
    await OwnerChatService.deleteEnvFile();
    expect(await f.exists(), isFalse);
  });

  test('دعوة الجهاز: نفس توقيع البوابة (HMAC-SHA256 بـ ACCESS_KEY)، ولا تحمل المفتاح', () {
    // القيمة المتوقعة محسوبة بـ crypto.createHmac في Node كما في gateway.js
    final inv = OwnerChatService.invite('k' * 32,
        ttl: const Duration(minutes: 30), now: DateTime.utc(2026, 1, 1), nonce: '00112233445566778899aabb');
    expect(inv, '1767227400.00112233445566778899aabb.iyHw4bc7eluvlusDjlodvOUCboj0wPnhUbT0Ao0s8jc');
    expect(inv.contains('k' * 8), isFalse);
    final link = OwnerChatService.inviteLink('https://x.app', inv);
    expect(link, 'https://x.app/#i=$inv');
    expect(link.contains('#k='), isFalse);
    expect(OwnerChatService.files, contains('gateway.js'));
  });

  test('رفع GitHub: معرّف الملف كما يحسبه git، والإعادة عند الأعطال المؤقتة فقط', () {
    // القيمة من: printf 'hello\n' | git hash-object --stdin
    expect(OwnerChatService.gitBlobSha(utf8.encode('hello\n')), 'ce013625030ba8dba906f756967f9e9ca394464a');
    expect(OwnerChatService.gitBlobSha(utf8.encode('hello\n')), isNot(OwnerChatService.gitBlobSha(utf8.encode('hello'))));
    expect(OwnerChatService.ghRetryable(502, ''), isTrue);
    // الحظر المؤقت لا يُعاد فيه فوراً (يطيل الحظر) — تظهر رسالة انتظار بدلاً من ذلك
    const blocked = '{"message":"You have exceeded a secondary rate limit and have been temporarily blocked from content creation."}';
    expect(OwnerChatService.ghRetryable(403, blocked), isFalse);
    expect(OwnerChatService.ghRetryable(429, ''), isFalse);
    expect(OwnerChatService.ghBlockedMessage(403, blocked), contains('انتظر'));
    expect(OwnerChatService.ghBlockedMessage(429, ''), isNotNull);
    expect(OwnerChatService.ghBlockedMessage(403, '{"message":"Resource not accessible by personal access token"}'), isNull);
    expect(OwnerChatService.ghRetryable(403, '{"message":"Resource not accessible by personal access token"}'), isFalse);
    expect(OwnerChatService.ghRetryable(401, ''), isFalse);
    expect(OwnerChatService.ghRetryable(422, ''), isFalse);
  });

  test('قائمة حسابات الخادم: تُقرأ كما يرسلها gateway.js (/api/admin/accounts)', () {
    final d = OwnerChatAccounts.fromJson({
      'ok': true,
      'max': 3,
      'unlinkedHours': 1,
      'main': {'me': '9647701234567'},
      'accounts': [
        {'id': 'a1', 'me': '9647709999999', 'at': 1767225600000, 'linked': true, 'devices': 2, 'up': true},
        {'id': 'b2', 'me': null, 'at': 1767225600000, 'linked': false, 'devices': 1, 'up': true},
      ],
    });
    expect(d.max, 3);
    expect(d.used, 3);
    expect(d.mainMe, '9647701234567');
    expect(d.list.map((a) => a.id), ['a1', 'b2']);
    expect(d.list.first.me, '9647709999999');
    expect(d.list.first.devices, 2);
    expect(d.list.last.me, isNull);
    expect(d.list.last.linked, isFalse);
    expect(d.list.last.at, DateTime.fromMillisecondsSinceEpoch(1767225600000));
  });
}
