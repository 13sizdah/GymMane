import 'dart:convert';
import 'dart:io';

import 'package:gymmane_server/gymmane_server.dart';
import 'package:test/test.dart';

class FakeSms implements SmsTransport {
  final List<(String, String)> sent = [];
  bool fail = false;

  @override
  Future<SmsResult> send(String to, String text, {String? code}) async {
    sent.add((to, text));
    return fail ? const SmsResult.fail('test') : const SmsResult.ok();
  }

  String get lastCode => RegExp(r'\d{6}').firstMatch(sent.last.$2)!.group(0)!;
}

void main() {
  group('normalizePhone', () {
    test('accepts the shapes people actually type', () {
      for (final raw in [
        '09123456789',
        '0912 345 6789',
        '+989123456789',
        '00989123456789',
        '989123456789',
        '9123456789',
        '۰۹۱۲۳۴۵۶۷۸۹',
        '٠٩١٢٣٤٥٦٧٨٩',
      ]) {
        expect(normalizePhone(raw), '09123456789', reason: raw);
      }
    });

    test('rejects what is not a mobile number', () {
      for (final raw in ['', '123', '0912345678', '091234567890', '02188776655', '+15551234567']) {
        expect(normalizePhone(raw), isNull, reason: raw);
      }
    });

    test('masks the middle digits', () {
      expect(maskPhone('09123456789'), '0912***6789');
    });
  });

  group('UserStore', () {
    test('creates, saves and reloads users', () async {
      final tmp = Directory.systemTemp.createTempSync('gymmane-users');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final file = File('${tmp.path}/users.json');
      final store = UserStore(file);
      await store.load();
      final user = await store.create('09123456789', 'دانیال');
      expect(user.slug, startsWith('u'));
      expect(store.byPhone['09123456789'], same(user));

      final again = UserStore(file);
      await again.load();
      expect(again.byPhone['09123456789']?.name, 'دانیال');
      expect(again.bySlug[user.slug]?.phone, '09123456789');
    });

    test('falls back to a masked phone when no name is given', () async {
      final tmp = Directory.systemTemp.createTempSync('gymmane-users');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = UserStore(File('${tmp.path}/users.json'));
      await store.load();
      final user = await store.create('09123456789', '  ');
      expect(user.name, contains('0912***6789'));
    });
  });

  group('SignupService', () {
    late Directory tmp;
    late UserStore users;
    late FakeSms sms;
    late SignupService service;
    late DateTime now;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('gymmane-signup');
      users = UserStore(File('${tmp.path}/users.json'));
      await users.load();
      sms = FakeSms();
      now = DateTime(2026, 12, 7, 10);
      service = SignupService(users: users, sms: sms, clock: () => now);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    Future<RequestResult> request(String phone) =>
        service.request(phone, '127.0.0.1', template: 'GymMane code: {code}');

    test('sends a code, verifies it once and consumes it', () async {
      final result = await request('09123456789');
      expect(result.ok, isTrue);
      expect(sms.sent.single.$1, '09123456789');
      final code = sms.lastCode;

      expect(service.verify('09123456789', '000000').ok, isFalse);
      final ok = service.verify('09123456789', code);
      expect(ok.ok, isTrue);
      expect(ok.phone, '09123456789');
      expect(service.verify('09123456789', code).ok, isFalse);
    });

    test('refuses a second code within a minute, allows it after', () async {
      await request('09123456789');
      expect((await request('09123456789')).error, SignupError.wait);
      now = now.add(const Duration(seconds: 61));
      expect((await request('09123456789')).ok, isTrue);
    });

    test('expires a code after two minutes', () async {
      await request('09123456789');
      final code = sms.lastCode;
      now = now.add(const Duration(minutes: 3));
      expect(service.verify('09123456789', code).error, SignupError.expired);
    });

    test('locks a code after too many wrong tries', () async {
      await request('09123456789');
      final code = sms.lastCode;
      for (var i = 0; i < SignupService.maxAttempts; i++) {
        expect(service.verify('09123456789', '000000').error, SignupError.code);
      }
      expect(service.verify('09123456789', '000000').error, SignupError.attempts);
      expect(service.verify('09123456789', code).error, SignupError.code);
    });

    test('reports a failed text instead of pretending it was sent', () async {
      sms.fail = true;
      expect((await request('09123456789')).error, SignupError.send);
    });

    test('limits how many codes one phone can ask for in an hour', () async {
      for (var i = 0; i < SignupService.maxSendsPerPhone; i++) {
        expect((await request('09123456789')).ok, isTrue);
        now = now.add(const Duration(seconds: 61));
      }
      expect((await request('09123456789')).error, SignupError.busy);
    });
  });

  group('MelliPayamakSms', () {
    test('posts the documented form and reads RetStatus', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      String? body;
      String? type;
      server.listen((req) async {
        body = await utf8.decoder.bind(req).join();
        type = req.headers.contentType?.mimeType;
        req.response
          ..headers.contentType = ContentType.json
          ..write('{"Value":"12345","RetStatus":1,"StrRetStatus":"Ok"}');
        await req.response.close();
      });
      final sms = MelliPayamakSms(SmsConfig(
        username: 'user',
        password: 'pass',
        from: '1000',
        endpoint: 'http://127.0.0.1:${server.port}/send',
      ));
      final result = await sms.send('09123456789', 'hello');
      expect(result.ok, isTrue);
      expect(type, 'application/x-www-form-urlencoded');
      final form = Uri.splitQueryString(body!);
      expect(form['username'], 'user');
      expect(form['password'], 'pass');
      expect(form['from'], '1000');
      expect(form['to'], '09123456789');
      expect(form['text'], 'hello');
    });

    test('a rejected send is a failure', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response
          ..headers.contentType = ContentType.json
          ..write('{"Value":"-1","RetStatus":0,"StrRetStatus":"Invalid"}');
        await req.response.close();
      });
      final sms = MelliPayamakSms(SmsConfig(
        username: 'u',
        password: 'p',
        from: '1',
        endpoint: 'http://127.0.0.1:${server.port}/send',
      ));
      expect((await sms.send('09123456789', 'hi')).ok, isFalse);
    });
  });

  group('signup over HTTP', () {
    late Directory tmp;
    late FakeSms sms;
    late GymManeServer server;
    late HttpClient client;

    Future<GymManeServer> boot() async {
      final web = Directory('${tmp.path}/web')..createSync(recursive: true);
      File('${web.path}/index.html')
          .writeAsStringSync('<html><head><base href="/"><title>Gym+</title></head>gymmane</html>');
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

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('gymmane-http');
      sms = FakeSms();
      client = HttpClient();
      server = await boot();
    });

    tearDown(() async {
      client.close(force: true);
      await server.stop();
      tmp.deleteSync(recursive: true);
    });

    test('shows the signup form in Persian for Persian browsers', () async {
      final (status, html, _) = await call('GET', '/signup', headers: {'accept-language': 'fa-IR,fa;q=0.9'});
      expect(status, 200);
      expect(html, contains('ساخت فضای شخصی'));
      expect(html, contains('dir="rtl"'));
    });

    test('signs up, sets the cookie and opens that space', () async {
      final (_, _, _) = await call('POST', '/signup/request',
          body: Uri(queryParameters: {'phone': '09123456789', 'name': 'دانیال'}).query);
      final code = sms.lastCode;

      final (status, _, headers) = await call('POST', '/signup/verify',
          body: Uri(queryParameters: {'phone': '09123456789', 'code': code, 'name': 'دانیال'}).query);
      expect(status, 303);
      final location = headers.value('location')!;
      expect(RegExp(r'^/u[a-z0-9]{7}/$').hasMatch(location), isTrue, reason: location);
      final cookie = headers.value('set-cookie')!;
      expect(cookie, contains('gymmane-u'));

      final slug = location.split('/')[1];
      final (openStatus, html, _) = await call('GET', '/$slug/', headers: {'cookie': cookie.split(';').first});
      expect(openStatus, 200);
      expect(html, contains('gymmane'));

      final (loginStatus, loginHtml, _) = await call('GET', '/$slug/', headers: {'accept-language': 'fa'});
      expect(loginStatus, 200);
      expect(loginHtml, contains('ورود با کد پیامکی'));

      final users = File('${tmp.path}/data/users.json');
      expect(users.existsSync(), isTrue);
      expect(users.readAsStringSync(), contains('09123456789'));
    });

    test('a chosen username becomes the space id', () async {
      final (_, _, _) = await call('POST', '/signup/request',
          body: Uri(queryParameters: {'phone': '09120000077', 'name': 'دانیال', 'username': 'danial_77'}).query);
      final code = sms.lastCode;
      final (status, _, headers) = await call('POST', '/signup/verify',
          body: Uri(queryParameters: {
            'phone': '09120000077',
            'code': code,
            'name': 'دانیال',
            'username': 'danial_77',
          }).query);
      expect(status, 303);
      expect(headers.value('location'), '/danial_77/');
      final users = File('${tmp.path}/data/users.json').readAsStringSync();
      expect(users, contains('danial_77'));
      expect(users, contains('دانیال'));
    });

    test('a name is required before a code is sent', () async {
      final (status, html, _) = await call('POST', '/signup/request',
          body: Uri(queryParameters: {'phone': '09120000088'}).query, headers: {'accept-language': 'fa'});
      expect(status, 200);
      expect(html, contains('نامت را بنویس'));
      expect(sms.sent, isEmpty);
    });

    test('the space still opens after a restart, with the same cookie', () async {
      await call('POST', '/signup/request', body: 'phone=09123456789&name=Restart');
      final signup = await call('POST', '/signup/verify',
          body: 'phone=09123456789&code=${sms.lastCode}&name=Restart');
      final location = signup.$3.value('location')!;
      final cookie = signup.$3.value('set-cookie')!.split(';').first;
      final slug = location.split('/')[1];

      await server.stop();
      server = await boot();

      final (status, html, _) = await call('GET', '/$slug/', headers: {'cookie': cookie});
      expect(status, 200);
      expect(html, contains('gymmane'));
      final data = Directory('${tmp.path}/data/people');
      expect(data.listSync().whereType<Directory>().length, 1);
    });
  });
}
