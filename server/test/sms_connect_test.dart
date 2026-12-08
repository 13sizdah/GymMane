import 'dart:convert';
import 'dart:io';

import 'package:gymmane_server/gymmane_server.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late GymManeServer server;
  late HttpClient client;
  late HttpServer api;
  late String endpoint;
  late bool creditOk;
  String? lastText;
  String? lastRecipient;
  String? patternBodyId;
  String? patternText;
  String? patternTo;
  String? creditOverride;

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
      ),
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

  String csrfOf(String html) =>
      RegExp(r'name="csrf" value="([^"]+)"').firstMatch(html)!.group(1)!;

  Future<String> login() async {
    final (_, page, _) = await call('GET', '/admin');
    final (status, _, headers) = await call('POST', '/admin/login', body: Uri(queryParameters: {
      'username': 'admin',
      'password': adminPassword,
      'csrf': csrfOf(page),
    }).query);
    expect(status, 303);
    return headers.value('set-cookie')!.split(';').first;
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('gymmane-sms');
    client = HttpClient();
    creditOk = true;
    lastText = null;
    lastRecipient = null;
    patternBodyId = null;
    patternText = null;
    patternTo = null;
    creditOverride = null;

    api = await HttpServer.bind('127.0.0.1', 0);
    endpoint = 'http://127.0.0.1:${api.port}/api/SendSMS/SendSMS';
    api.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      final form = Uri.splitQueryString(body);
      final path = req.uri.path;
      req.response.headers.contentType = ContentType.json;
      if (path.endsWith('GetCredit')) {
        if (creditOverride != null) {
          req.response.write(creditOverride);
        } else if (creditOk) {
          req.response.write('{"Value":"2500","RetStatus":1,"StrRetStatus":"Ok"}');
        } else {
          req.response.write('{"Value":"-1","RetStatus":0,"StrRetStatus":"Invalid password"}');
        }
      } else if (path.endsWith('BaseServiceNumber')) {
        patternBodyId = form['bodyId'];
        patternText = form['text'];
        patternTo = form['to'];
        req.response.write('{"Value":"9999","RetStatus":1,"StrRetStatus":"Ok"}');
      } else if (path.endsWith('SendSMS')) {
        lastText = form['text'];
        lastRecipient = form['to'];
        req.response.write('{"Value":"12345","RetStatus":1,"StrRetStatus":"Ok"}');
      } else if (path.endsWith('GetDeliveries')) {
        req.response.write('{"Value":"1","RetStatus":1,"StrRetStatus":"Ok"}');
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    await api.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  test('connects from the panel, shows credit, sends and checks delivery', () async {
    server = await boot();
    final admin = await login();

    final (_, page, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(page, contains('اتصال ملی پیامک'));
    expect(page, contains('قطع'));

    final (saved, _, _) = await call('POST', '/admin/sms/connect',
        body: Uri(queryParameters: {
          'csrf': csrfOf(page),
          'username': 'panel-user',
          'password': 'panel-secret',
          'from': '10001234',
          'endpoint': endpoint,
        }).query,
        headers: {'cookie': admin});
    expect(saved, 303);

    final (_, connected, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(connected, contains('2500'));
    expect(connected, contains('متصل'));
    expect(connected, isNot(contains('panel-secret')));

    final (signup, _, _) = await call('GET', '/signup', headers: {'accept-language': 'fa'});
    expect(signup, 200, reason: 'the SMS module is now usable for sign-up');

    final (sent, _, _) = await call('POST', '/admin/sms/test',
        body: Uri(queryParameters: {'csrf': csrfOf(connected), 'phone': '09123456789'}).query,
        headers: {'cookie': admin});
    expect(sent, 303);
    expect(lastRecipient, '09123456789');
    expect(lastText, contains('admin test'));
    final log = File('${tmp.path}/data/admin/sms.jsonl').readAsStringSync();
    expect(log, contains('12345'));

    final (delivery, deliveryPage, _) = await call('GET', '/admin/sms/delivery?recId=12345',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(delivery, 200);
    expect(deliveryPage, contains('رسیده به گوشی'));
  });

  test('sign-up uses the approved pattern when one is set', () async {
    server = await boot();
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    final (saved, _, _) = await call('POST', '/admin/sms/connect',
        body: Uri(queryParameters: {
          'csrf': csrfOf(page),
          'username': 'panel-user',
          'password': 'panel-secret',
          'from': '10001234',
          'endpoint': endpoint,
          'patternId': '4242',
        }).query,
        headers: {'cookie': admin});
    expect(saved, 303);

    final (requested, codePage, _) = await call('POST', '/signup/request',
        body: Uri(queryParameters: {'phone': '09350000123', 'name': 'پترن'}).query,
        headers: {'accept-language': 'fa'});
    expect(requested, 200);
    expect(codePage, contains('کد پیامکی'));
    expect(patternBodyId, '4242');
    expect(patternTo, '09350000123');
    expect(patternText, matches(RegExp(r'^\d{6}$')));

    final (_, afterPattern, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    final (tested, _, _) = await call('POST', '/admin/sms/test',
        body: Uri(queryParameters: {'csrf': csrfOf(afterPattern), 'phone': '09350000123'}).query,
        headers: {'cookie': admin});
    expect(tested, 303);
    expect(patternText, '123456', reason: 'the admin test goes through the pattern too');
    expect(patternBodyId, '4242');
  });

  test('API codes like -109 are translated for the admin', () async {
    server = await boot();
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    creditOverride = '{"Value":"-109","RetStatus":0}';
    final (saved, _, _) = await call('POST', '/admin/sms/connect',
        body: Uri(queryParameters: {
          'csrf': csrfOf(page),
          'username': 'panel-user',
          'password': 'panel-secret',
          'from': '10001234',
          'endpoint': endpoint,
        }).query,
        headers: {'cookie': admin});
    expect(saved, 303);
    final (_, failed, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(failed, contains('IP سرور در پنل ملی پیامک مجاز نیست.'));
  });

  test('a wrong password is reported instead of pretending to connect', () async {
    server = await boot();
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    creditOk = false;

    final (saved, _, _) = await call('POST', '/admin/sms/connect',
        body: Uri(queryParameters: {
          'csrf': csrfOf(page),
          'username': 'panel-user',
          'password': 'wrong',
          'from': '10001234',
          'endpoint': endpoint,
        }).query,
        headers: {'cookie': admin});
    expect(saved, 303);
    final (_, failed, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(failed, contains('Invalid password'));
    expect(failed, contains('اتصال برقرار نشد'));
  });

  test('the first save needs a password', () async {
    server = await boot();
    final admin = await login();
    final (_, page, _) = await call('GET', '/admin/sms',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    final (saved, _, _) = await call('POST', '/admin/sms/connect',
        body: Uri(queryParameters: {
          'csrf': csrfOf(page),
          'username': 'panel-user',
          'from': '10001234',
          'endpoint': endpoint,
        }).query,
        headers: {'cookie': admin});
    expect(saved, 303);
    final (_, after, _) = await call('GET', '/admin/sms?err=smsPassword',
        headers: {'cookie': admin, 'accept-language': 'fa'});
    expect(after, contains('رمز'));
    expect(File('${tmp.path}/data/admin/sms.json').existsSync(), isFalse);
  });
}
