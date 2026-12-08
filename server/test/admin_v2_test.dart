import 'dart:convert';
import 'dart:io';

import 'package:gymmane_server/gymmane_server.dart';
import 'package:test/test.dart';

class FakeSms implements SmsTransport {
  final List<(String, String)> sent = [];

  @override
  Future<SmsResult> send(String to, String text, {String? code}) async {
    sent.add((to, text));
    return const SmsResult.ok();
  }

  String get lastCode => RegExp(r'\d{6}').firstMatch(sent.last.$2)!.group(0)!;
}

void main() {
  late Directory tmp;
  late GymManeServer server;
  late HttpClient client;
  late FakeSms sms;

  const adminPassword = 'admin-pass-123';

  Future<GymManeServer> boot({
    String? password,
    bool multi = false,
    Map<String, Object?>? settings,
  }) async {
    final web = Directory('${tmp.path}/web')..createSync(recursive: true);
    File('${web.path}/index.html')
        .writeAsStringSync('<html><head><base href="/"><title>Gym+</title></head>gymplus</html>');
    if (settings != null) {
      File('${tmp.path}/data/settings.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(settings));
    }
    final s = GymManeServer(
      Config(
        port: 0,
        host: '127.0.0.1',
        dataDir: '${tmp.path}/data',
        webDir: web.path,
        syncDir: null,
        password: password,
        keepDays: 3,
        signup: true,
        adminPassword: adminPassword,
        adminMulti: multi,
        sms: const SmsConfig(username: 'u', password: 'p', from: '1000', dry: true),
      ),
      smsFactory: (_) => sms,
      onRestart: () async {},
    );
    await s.start();
    return s;
  }

  Future<(int, String, HttpHeaders)> call(
    String method,
    String path, {
    String? body,
    Map<String, String> headers = const {},
  }) async {
    final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${server.port}$path'))
      ..followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) req.write(body);
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    return (res.statusCode, text, res.headers);
  }

  String csrfOf(String html) {
    final m = RegExp(r'name="csrf" value="([^"]+)"').firstMatch(html);
    expect(m, isNotNull, reason: 'page without csrf: ${html.substring(0, html.length > 200 ? 200 : html.length)}');
    return m!.group(1)!;
  }

  Future<String> login({String username = 'admin', String password = adminPassword}) async {
    final (_, page, _) = await call('GET', '/admin');
    final (status, _, headers) = await call('POST', '/admin/login', body: Uri(queryParameters: {
      'username': username,
      'password': password,
      'csrf': csrfOf(page),
    }).query);
    expect(status, 303, reason: 'login as $username');
    return headers.value('set-cookie')!.split(';').first;
  }

  Future<Map<String, String>> adminForm(String path, String cookie) async {
    final (status, page, _) = await call('GET', path, headers: {'cookie': cookie});
    expect(status, 200);
    return {'csrf': csrfOf(page)};
  }

  Future<void> saveSettings(String cookie, Map<String, String> values) async {
    final csrf = (await adminForm('/admin/settings', cookie))['csrf']!;
    final body = Uri(queryParameters: {
      'csrf': csrf,
      'signup': values['signup'] ?? '1',
      'approval': values['approval'] ?? '0',
      'maintenance': values['maintenance'] ?? '0',
      'invite': values['invite'] ?? '',
      'prefixes': values['prefixes'] ?? '',
      'announcement': values['announcement'] ?? '',
      'smsTemplate': values['smsTemplate'] ?? 'Gym+ code: {code}',
      'maxUsers': values['maxUsers'] ?? '50',
      'backupKeep': values['backupKeep'] ?? '7',
    }).query;
    final (status, _, _) = await call('POST', '/admin/settings', body: body, headers: {'cookie': cookie});
    expect(status, 303);
  }

  Future<(String, String?)> signUp(
    String phone,
    String name, {
    String? invite,
    Map<String, String> headers = const {'accept-language': 'fa'},
  }) async {
    await call('POST', '/signup/request',
        body: Uri(queryParameters: {'phone': phone, 'name': name, 'invite': ?invite}).query,
        headers: headers);
    final code = sms.lastCode;
    final (status, _, resHeaders) = await call('POST', '/signup/verify',
        body: Uri(queryParameters: {'phone': phone, 'code': code, 'name': name}).query, headers: headers);
    if (status == 303) return (resHeaders.value('location')!.split('/')[1], resHeaders.value('set-cookie')?.split(';').first);
    return ('', null);
  }

  Future<String> slugOfPhone(String phone) async {
    final data = jsonDecode(File('${tmp.path}/data/users.json').readAsStringSync()) as List;
    for (final raw in data) {
      if (raw is Map && raw['phone'] == phone) return raw['slug'] as String;
    }
    return '';
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('gymmane-admin2');
    sms = FakeSms();
    client = HttpClient();
    server = await boot();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  test('approval keeps a new account out until the admin lets it in', () async {
    final admin = await login();
    await saveSettings(admin, {'approval': '1'});

    final (_, verifyHtml, _) = await call('POST', '/signup/request',
        body: Uri(queryParameters: {'phone': '09120000001', 'name': 'مهدی'}).query,
        headers: {'accept-language': 'fa'});
    expect(verifyHtml, contains('کد پیامکی'));
    final code = sms.lastCode;
    final (verify, page, _) = await call('POST', '/signup/verify',
        body: Uri(queryParameters: {'phone': '09120000001', 'code': code, 'name': 'مهدی'}).query,
        headers: {'accept-language': 'fa'});
    expect(verify, 200);
    expect(page, contains('در انتظار تأیید'));

    final slug = await slugOfPhone('09120000001');
    expect(slug, isNotEmpty);
    final (blocked, blockedPage, _) = await call('GET', '/$slug/', headers: {'accept-language': 'fa'});
    expect(blocked, 403);
    expect(blockedPage, contains('در انتظار تأیید'));

    final pending = await adminForm('/admin/pending', admin);
    expect(pending['csrf'], isNotEmpty);
    final (approved, _, _) = await call('POST', '/admin/pending/$slug/approve',
        body: Uri(queryParameters: {'csrf': pending['csrf']}).query, headers: {'cookie': admin});
    expect(approved, 303);
    final (after, afterPage, _) = await call('GET', '/$slug/', headers: {'accept-language': 'fa'});
    expect(after, 200);
    expect(afterPage, contains('ورود با کد پیامکی'), reason: 'the pending screen is gone');
  });

  test('invite code and allowed prefixes are enforced', () async {
    final admin = await login();
    await saveSettings(admin, {'invite': 'INV-1', 'prefixes': '0935'});

    final (badInvite, invitePage, _) = await call('POST', '/signup/request',
        body: 'phone=09350000001&invite=NO&name=Test', headers: {'accept-language': 'fa'});
    expect(badInvite, 200);
    expect(invitePage, contains('کد دعوت درست نیست'));

    final (badPrefix, prefixPage, _) = await call('POST', '/signup/request',
        body: 'phone=09120000002&invite=INV-1&name=Test', headers: {'accept-language': 'fa'});
    expect(prefixPage, contains('اجازهٔ ثبت‌نام ندارد'));

    final (ok, codePage, _) = await call('POST', '/signup/request',
        body: 'phone=09350000002&invite=INV-1&name=Test', headers: {'accept-language': 'fa'});
    expect(ok, 200);
    expect(codePage, contains('کد پیامکی'));
  });

  test('maintenance closes the app but leaves health and the panel open', () async {
    await server.stop();
    server = await boot(password: 'user-pass-12');
    final admin = await login();
    await saveSettings(admin, {'maintenance': '1', 'announcement': 'SALE-50'});

    final (app, appHtml, _) = await call('GET', '/', headers: {'accept-language': 'fa'});
    expect(app, 503);
    expect(appHtml, contains('چند لحظه صبر کن'));
    final (health, _, _) = await call('GET', '/api/health');
    expect(health, 200);
    final (panel, _, _) = await call('GET', '/admin', headers: {'cookie': admin});
    expect(panel, 200);

    await saveSettings(admin, {'maintenance': '0', 'announcement': 'SALE-50'});
    final (back, backHtml, _) = await call('GET', '/', headers: {'accept-language': 'fa'});
    expect(back, 200);
    expect(backHtml, contains('SALE-50'), reason: 'announcement shows on the login page');
  });

  test('the SMS page sends a test, logs it and refuses a template without a code', () async {
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/sms', headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(page, contains('ارسال تست'));
    final csrf = csrfOf(page);

    final (sent, _, _) = await call('POST', '/admin/sms/test',
        body: Uri(queryParameters: {'csrf': csrf, 'phone': '09123456789'}).query, headers: {'cookie': admin});
    expect(sent, 303);
    final log = File('${tmp.path}/data/admin/sms.jsonl');
    expect(log.existsSync(), isTrue);
    expect(log.readAsStringSync(), contains('0912***6789'));
    final (_, after, _) = await call('GET', '/admin/sms', headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(after, contains('0912***6789'));

    final bad = await call('POST', '/admin/sms/template',
        body: Uri(queryParameters: {'csrf': csrfOf(after), 'smsTemplate': 'no code here'}).query,
        headers: {'cookie': admin});
    expect(bad.$1, 303);
    final (_, errPage, _) = await call('GET', '/admin/sms?err=template',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(errPage, contains('قالب باید'));
  });

  test('a second admin can be added and gets the operator limits', () async {
    await server.stop();
    server = await boot(multi: true);
    final owner = await login();
    final csrf = (await adminForm('/admin/admins', owner))['csrf']!;
    final (added, _, _) = await call('POST', '/admin/admins/add',
        body: Uri(queryParameters: {
          'csrf': csrf,
          'username': 'operator',
          'name': 'Op',
          'password': 'operator-pass',
          'role': 'operator',
        }).query,
        headers: {'cookie': owner});
    expect(added, 303);

    final op = await login(username: 'operator', password: 'operator-pass');
    final (users, _, _) = await call('GET', '/admin/users', headers: {'cookie': op});
    expect(users, 200);
    final (settings, _, _) = await call('GET', '/admin/settings', headers: {'cookie': op});
    expect(settings, 403);
    final (admins, _, _) = await call('GET', '/admin/admins', headers: {'cookie': op});
    expect(admins, 403);
  });

  test('search filters the list and the session survives a restart', () async {
    final admin = await login();
    await signUp('09120000011', 'سارا');
    await signUp('09120000012', 'رضا');

    final (_, found, _) = await call('GET', '/admin/users?q=%D8%B3%D8%A7%D8%B1%D8%A7', headers: {'cookie': admin});
    expect(found, contains('سارا'));
    expect(found, isNot(contains('رضا')));

    final (csvStatus, csv, _) = await call('GET', '/admin/export/users.csv', headers: {'cookie': admin});
    expect(csvStatus, 200);
    expect(csv, contains('09120000011'));

    await server.stop();
    server = await boot();
    final (after, page, _) = await call('GET', '/admin',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(after, 200, reason: 'persisted session still works');
    expect(page, contains('داشبورد'));
  });

  test('an announcement shows as a notification and can be read', () async {
    final admin = await login();
    await saveSettings(admin, {'announcement': 'تعطیلات نوروز'});

    final (_, dash, _) = await call('GET', '/admin',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(dash, contains('تعطیلات نوروز'));
    expect(dash, contains('اعلان‌ها'));

    final (status, page, _) = await call('GET', '/admin/notifications',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(status, 200);
    expect(page, contains('تعطیلات نوروز'));
    final key = RegExp(r'name="key" value="([^"]+)"').firstMatch(page)!.group(1)!;

    final (read, _, _) = await call('POST', '/admin/notifications/dismiss',
        body: Uri(queryParameters: {'csrf': csrfOf(page), 'key': key}).query,
        headers: {'cookie': admin});
    expect(read, 303);

    final (_, after, _) = await call('GET', '/admin/notifications',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(after, isNot(contains('تعطیلات نوروز')));
    final (_, dash2, _) = await call('GET', '/admin',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(dash2, isNot(contains('تعطیلات نوروز')));
  });

  test('backup restore validates the confirmation and the file', () async {
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/backups', headers: {'cookie': admin});
    final csrf = csrfOf(page);
    final (wrong, _, _) = await call('POST', '/admin/backups/restore',
        body: Uri(queryParameters: {'csrf': csrf, 'backup': '../../etc/passwd', 'confirm': 'RESTORE'}).query,
        headers: {'cookie': admin});
    expect(wrong, 303);
    final (_, errPage, _) = await call('GET', '/admin/backups?err=input',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(errPage, contains('ورودی معتبر نیست'));
  });

}
