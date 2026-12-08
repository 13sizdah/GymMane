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
        adminPassword: 'admin-pass-123',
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
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(body);
    }
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    return (res.statusCode, text, res.headers);
  }

  Future<(String, String)> signUp(String phone, String name, String username) async {
    await call('POST', '/signup/request',
        body: Uri(queryParameters: {'phone': phone, 'name': name, 'username': username}).query,
        headers: {'content-type': 'application/x-www-form-urlencoded'});
    final code = sms.lastCode;
    final (status, _, headers) = await call('POST', '/signup/verify',
        body: Uri(queryParameters: {
          'phone': phone,
          'code': code,
          'name': name,
          'username': username,
        }).query,
        headers: {'content-type': 'application/x-www-form-urlencoded'});
    expect(status, 303);
    return (username, headers.value('set-cookie')!.split(';').first);
  }

  String postJson(Map<String, Object?> body) => jsonEncode(body);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('gymmane-social');
    sms = FakeSms();
    client = HttpClient();
    server = await boot();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  test('server posts reach every user, followers posts only followers', () async {
    final (slugA, cookieA) = await signUp('09120000001', 'سارا', 'sara');
    final (slugB, cookieB) = await signUp('09120000002', 'رضا', 'reza');

    final (posted, body, _) = await call('POST', '/$slugA/api/social/posts',
        body: postJson({'text': 'تمرین امروز', 'visibility': 'server'}), headers: {'cookie': cookieA});
    expect(posted, 200, reason: body);
    final (_, feedB, _) = await call('GET', '/$slugB/api/social/feed', headers: {'cookie': cookieB});
    expect(feedB, contains('تمرین امروز'));

    await call('POST', '/$slugA/api/social/posts',
        body: postJson({'text': 'فقط دنبال‌کننده‌ها', 'visibility': 'followers'}), headers: {'cookie': cookieA});
    final (_, notFollowing, _) = await call('GET', '/$slugB/api/social/feed', headers: {'cookie': cookieB});
    expect(notFollowing, isNot(contains('فقط دنبال‌کننده‌ها')));

    final (followed, _, _) = await call('POST', '/$slugB/api/social/follow/sara', headers: {'cookie': cookieB});
    expect(followed, 200);
    final (_, following, _) = await call('GET', '/$slugB/api/social/feed', headers: {'cookie': cookieB});
    expect(following, contains('فقط دنبال‌کننده‌ها'));
  });

  test('a private post stays with its author', () async {
    final (slugA, cookieA) = await signUp('09120000003', 'سارا', 'sara2');
    final (slugB, cookieB) = await signUp('09120000004', 'رضا', 'reza2');
    await call('POST', '/$slugA/api/social/posts',
        body: postJson({'text': 'خصوصی من', 'visibility': 'private'}), headers: {'cookie': cookieA});
    final (_, feedB, _) = await call('GET', '/$slugB/api/social/feed', headers: {'cookie': cookieB});
    expect(feedB, isNot(contains('خصوصی من')));
    final (_, feedA, _) = await call('GET', '/$slugA/api/social/feed', headers: {'cookie': cookieA});
    expect(feedA, contains('خصوصی من'));
  });

  test('reactions toggle and only the author can delete', () async {
    final (slugA, cookieA) = await signUp('09120000005', 'سارا', 'sara3');
    final (slugB, cookieB) = await signUp('09120000006', 'رضا', 'reza3');
    final (_, bodyA, _) = await call('POST', '/$slugA/api/social/posts',
        body: postJson({'text': 'رکورد جدید', 'visibility': 'server'}), headers: {'cookie': cookieA});
    final id = (jsonDecode(bodyA)['post'] as Map)['id'] as String;

    final (reacted, reactBody, _) = await call('POST', '/$slugB/api/social/posts/$id/react',
        body: postJson({'emoji': 'fire'}), headers: {'cookie': cookieB});
    expect(reacted, 200);
    expect(reactBody, contains('"fire":1'));

    final (forbidden, _, _) = await call('DELETE', '/$slugB/api/social/posts/$id', headers: {'cookie': cookieB});
    expect(forbidden, 403);
    final (deleted, _, _) = await call('DELETE', '/$slugA/api/social/posts/$id', headers: {'cookie': cookieA});
    expect(deleted, 200);
    final (_, feed, _) = await call('GET', '/$slugA/api/social/feed', headers: {'cookie': cookieA});
    expect(feed, isNot(contains('رکورد جدید')));
  });
}
