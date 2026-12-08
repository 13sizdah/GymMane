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

  Future<GymManeServer> boot() async {
    final web = Directory('${tmp.path}/web')..createSync(recursive: true);
    File('${web.path}/index.html')
        .writeAsStringSync('<html><head><base href="/"><title>Gym+</title></head>gymplus</html>');
    final s = GymManeServer(
      Config(
        port: 0,
        host: '127.0.0.1',
        dataDir: '${tmp.path}/data',
        webDir: web.path,
        syncDir: null,
        password: null,
        keepDays: 3,
        signup: true,
        adminPassword: adminPassword,
        sms: const SmsConfig(username: 'u', password: 'p', from: '1000', dry: true),
      ),
      smsFactory: (_) => sms,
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

  Future<(int, List<int>, HttpHeaders)> callBytes(String path, {required String cookie}) async {
    final req = await client.openUrl('GET', Uri.parse('http://127.0.0.1:${server.port}$path'));
    req.headers.set('cookie', cookie);
    final res = await req.close();
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
    }
    return (res.statusCode, bytes, res.headers);
  }

  String csrfOf(String html) =>
      RegExp(r'name="csrf" value="([^"]+)"').firstMatch(html)!.group(1)!;

  Future<String> adminCookie() async {
    final (_, login, _) = await call('GET', '/admin');
    final csrf = csrfOf(login);
    final (status, _, headers) = await call('POST', '/admin/login', body: Uri(queryParameters: {
      'password': adminPassword,
      'csrf': csrf,
    }).query);
    expect(status, 303);
    return headers.value('set-cookie')!.split(';').first;
  }

  Future<(String, String)> signup(String phone, String name) async {
    await call('POST', '/signup/request',
        body: Uri(queryParameters: {'phone': phone, 'name': name}).query);
    final code = sms.lastCode;
    final (status, _, headers) =
        await call('POST', '/signup/verify', body: Uri(queryParameters: {'phone': phone, 'code': code, 'name': name}).query);
    expect(status, 303);
    final location = headers.value('location')!;
    return (location.split('/')[1], headers.value('set-cookie')!.split(';').first);
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('gymmane-admin');
    sms = FakeSms();
    client = HttpClient();
    server = await boot();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  test('asks for the admin password before anything else', () async {
    final (status, html, _) = await call('GET', '/admin', headers: {'accept-language': 'fa'});
    expect(status, 200);
    expect(html, contains('ورود مدیر'));
    final (users, _, _) = await call('GET', '/admin/users');
    expect(users, 303, reason: 'sends you back to the login page');
  });

  test('wrong password is rejected, right one opens the dashboard', () async {
    final (_, login, _) = await call('GET', '/admin');
    final (bad, _, _) = await call('POST', '/admin/login',
        body: Uri(queryParameters: {'password': 'nope-nope', 'csrf': csrfOf(login)}).query);
    expect(bad, 401);
    final (good, _, headers) = await call('POST', '/admin/login',
        body: Uri(queryParameters: {'password': adminPassword, 'csrf': csrfOf(login)}).query);
    expect(good, 303);
    final cookie = headers.value('set-cookie')!.split(';').first;
    final (dash, html, _) = await call('GET', '/admin', headers: {'cookie': cookie});
    expect(dash, 200);
    expect(html, contains('1.1.0'));
  });

  test('a request without the csrf token is refused', () async {
    final (_, login, _) = await call('GET', '/admin');
    final (status, _, _) = await call('POST', '/admin/login',
        body: Uri(queryParameters: {'password': adminPassword}).query);
    expect(status, 403);
    expect(login, contains('csrf'));
  });

  test('lists a signed-up user, disables the account and lets it back in', () async {
    final (slug, _) = await signup('09123456789', 'دانیال');
    final cookie = await adminCookie();

    final (_, list, _) = await call('GET', '/admin/users', headers: {'cookie': cookie});
    expect(list, contains('دانیال'));
    expect(list, contains('0912***6789'));

    final (_, page, _) = await call('GET', '/admin/users', headers: {'cookie': cookie});
    final csrf = csrfOf(page);
    final (off, _, _) = await call('POST', '/admin/users/$slug/disable',
        body: Uri(queryParameters: {'csrf': csrf}).query, headers: {'cookie': cookie});
    expect(off, 303);

    final (blocked, body, _) = await call('GET', '/$slug/', headers: {'accept-language': 'fa'});
    expect(blocked, 403);
    expect(body, contains('حساب غیرفعال'));

    final (on, _, _) = await call('POST', '/admin/users/$slug/enable',
        body: Uri(queryParameters: {'csrf': csrf}).query, headers: {'cookie': cookie});
    expect(on, 303);
    final (back, _, _) = await call('GET', '/$slug/', headers: {'accept-language': 'fa'});
    expect(back, 200);
  });

  test('force sign out invalidates the cookie the user already had', () async {
    final (slug, userCookie) = await signup('09123456789', 'دانیال');
    final cookie = await adminCookie();
    final (_, page, _) = await call('GET', '/admin/users', headers: {'cookie': cookie});
    final csrf = csrfOf(page);

    final (ok, _, _) = await call('POST', '/admin/users/$slug/logout',
        body: Uri(queryParameters: {'csrf': csrf}).query, headers: {'cookie': cookie});
    expect(ok, 303);

    final (status, html, _) = await call('GET', '/$slug/',
        headers: {'cookie': userCookie, 'accept-language': 'fa'});
    expect(status, 200);
    expect(html, contains('ورود با کد پیامکی'));
  });

  test('creates and downloads a full zip backup', () async {
    await signup('09123456789', 'دانیال');
    final cookie = await adminCookie();
    final (_, page, _) = await call('GET', '/admin/backups', headers: {'cookie': cookie});
    final (created, _, _) = await call('POST', '/admin/backups/create',
        body: Uri(queryParameters: {'csrf': csrfOf(page)}).query, headers: {'cookie': cookie});
    expect(created, 303);
    final (_, list, _) = await call('GET', '/admin/backups', headers: {'cookie': cookie});
    final name = RegExp(r'/admin/backups/([A-Za-z0-9._-]+\.zip)').firstMatch(list)!.group(1)!;
    final (status, bytes, headers) = await callBytes('/admin/backups/$name', cookie: cookie);
    expect(status, 200);
    expect(headers.value('content-type'), contains('zip'));
    expect(bytes.length, greaterThan(2));
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);
  });

  test('deletes the user, the data folder and the entry in users.json', () async {
    final (slug, _) = await signup('09123456789', 'دانیال');
    final dir = Directory('${tmp.path}/data/people/$slug');
    expect(dir.existsSync(), isTrue);
    final cookie = await adminCookie();
    final (_, page, _) = await call('GET', '/admin/users', headers: {'cookie': cookie});
    final csrf = csrfOf(page);

    final (noConfirm, _, _) = await call('POST', '/admin/users/$slug/delete',
        body: Uri(queryParameters: {'csrf': csrf}).query, headers: {'cookie': cookie});
    expect(noConfirm, 303);
    expect(dir.existsSync(), isTrue, reason: 'nothing is deleted without the tick');

    final (done, _, _) = await call('POST', '/admin/users/$slug/delete',
        body: Uri(queryParameters: {'csrf': csrf, 'confirm': '1'}).query, headers: {'cookie': cookie});
    expect(done, 303);
    expect(dir.existsSync(), isFalse);
    expect(File('${tmp.path}/data/users.json').readAsStringSync(), isNot(contains('09123456789')));
  });

  test('the signup switch is persisted and obeyed', () async {
    final (openStatus, openHtml, _) =
        await call('GET', '/signup', headers: {'accept-language': 'fa'});
    expect(openStatus, 200);
    expect(openHtml, contains('ساخت فضای شخصی'));

    final cookie = await adminCookie();
    final (_, page, _) = await call('GET', '/admin/settings', headers: {'cookie': cookie});
    final csrf = csrfOf(page);
    final (off, _, _) = await call('POST', '/admin/settings',
        body: Uri(queryParameters: {'csrf': csrf, 'signup': '0', 'maxUsers': '50', 'backupKeep': '7'}).query,
        headers: {'cookie': cookie});
    expect(off, 303);
    final (closedStatus, closedHtml, _) =
        await call('GET', '/signup', headers: {'accept-language': 'fa'});
    expect(closedHtml, isNot(contains('ساخت فضای شخصی')), reason: 'the public form is gone');

    await server.stop();
    server = await boot();
    final (afterRestart, restartHtml, _) =
        await call('GET', '/signup', headers: {'accept-language': 'fa'});
    expect(afterRestart, closedStatus);
    expect(restartHtml, isNot(contains('ساخت فضای شخصی')), reason: 'the switch survives a restart');

    final cookie2 = await adminCookie();
    final (_, page2, _) = await call('GET', '/admin/settings', headers: {'cookie': cookie2});
    final csrf2 = csrfOf(page2);
    final (on, _, _) = await call('POST', '/admin/settings',
        body: Uri(queryParameters: {'csrf': csrf2, 'signup': '1', 'maxUsers': '50', 'backupKeep': '7'}).query,
        headers: {'cookie': cookie2});
    expect(on, 303);
    final (again, againHtml, _) =
        await call('GET', '/signup', headers: {'accept-language': 'fa'});
    expect(again, 200);
    expect(againHtml, contains('ساخت فضای شخصی'));
  });
}
