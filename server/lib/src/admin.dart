import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'config.dart';
import 'server.dart';
import 'signup.dart';

class Admin {
  Admin({
    required this.config,
    required this.users,
    required this.spaces,
    required this.startedAt,
    required this.version,
    required this.smsReady,
    required this.signupOpen,
    required this.onSignup,
    required this.langOf,
    required this.ipOf,
  });

  final Config config;
  final UserStore users;
  final List<Space> spaces;
  final DateTime startedAt;
  final String version;
  final bool smsReady;
  final bool Function() signupOpen;
  final Future<void> Function(bool) onSignup;
  final String Function(HttpRequest) langOf;
  final String Function(HttpRequest) ipOf;

  static const _cookie = 'gymmane-admin';
  static const _maxFails = 10;
  static const _failWindow = Duration(minutes: 10);

  Uint8List? _key;
  String? _token;
  final List<DateTime> _fails = [];

  File get _keyFile => File('${config.dataDir}/admin.key');
  File get _logFile => File('${config.dataDir}/admin.log');

  Future<void> init() async {
    final pass = config.adminPassword;
    if (pass == null) return;
    List<int> key;
    try {
      key = base64.decode((await _keyFile.readAsString()).trim());
    } catch (_) {
      final random = List<int>.generate(32, (_) => Random.secure().nextInt(256));
      key = random;
      await _keyFile.writeAsString(base64.encode(key), flush: true);
    }
    _key = Uint8List.fromList(key);
    _token = _hmac(_key!, pass);
  }

  String _hmac(Uint8List key, String value) =>
      base64Url.encode(Hmac(sha256, key).convert(utf8.encode(value)).bytes).replaceAll('=', '');

  String get _csrf => _hmac(_key!, 'csrf:$_token');

  Space? _spaceFor(String? slug) {
    for (final s in spaces) {
      if (s.person?.name == slug) return s;
    }
    return null;
  }

  bool get _locked {
    final since = DateTime.now().subtract(_failWindow);
    _fails.removeWhere((at) => at.isBefore(since));
    return _fails.length >= _maxFails;
  }

  bool _same(String a, String b) {
    final x = utf8.encode(a);
    final y = utf8.encode(b);
    if (x.length != y.length) return false;
    var diff = 0;
    for (var i = 0; i < x.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }

  bool _authed(HttpRequest req) {
    final token = _token;
    if (token == null) return false;
    for (final line in req.headers[HttpHeaders.cookieHeader] ?? const <String>[]) {
      for (final part in line.split(';')) {
        final eq = part.indexOf('=');
        if (eq < 0) continue;
        if (part.substring(0, eq).trim() != _cookie) continue;
        if (_same(part.substring(eq + 1).trim(), token)) return true;
      }
    }
    return false;
  }

  void _setCookie(HttpRequest req, String value, int maxAge) {
    final secure = req.requestedUri.scheme == 'https' ||
        (req.headers.value('x-forwarded-proto') ?? '').toLowerCase().startsWith('https');
    req.response.headers.add(
        'set-cookie',
        '$_cookie=$value; Path=/admin; Max-Age=$maxAge; HttpOnly; SameSite=Strict'
            '${secure ? '; Secure' : ''}');
  }

  Future<void> handle(HttpRequest req, String path) async {
    final res = req.response;
    res.headers
      ..set('cache-control', 'no-store')
      ..set('x-frame-options', 'DENY')
      ..set('x-content-type-options', 'nosniff')
      ..set('x-robots-tag', 'noindex');
    final lang = langOf(req);
    if (path == '/admin' && req.method == 'GET' && !_authed(req)) {
      return _html(res, _loginPage(lang, null));
    }
    if (path == '/admin/login' && req.method == 'POST') return _login(req, res, lang);
    if (!_authed(req)) {
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/admin');
      return;
    }
    if (path == '/admin/logout') {
      _setCookie(req, '', 0);
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/admin');
      return;
    }
    if (path == '/admin' && req.method == 'GET') {
      return _html(res, _dashboard(lang, req));
    }
    if (path == '/admin/users' && req.method == 'GET') {
      return _html(res, _usersPage(lang, req));
    }
    final match = RegExp(r'^/admin/users/([a-z0-9-]+)/([a-z]+)$').firstMatch(path);
    if (match != null && req.method == 'POST') {
      return _userAction(req, res, lang, match.group(1)!, match.group(2)!);
    }
    final backup = RegExp(r'^/admin/users/([a-z0-9-]+)/backup$').firstMatch(path);
    if (backup != null && req.method == 'GET') return _backup(req, res, backup.group(1)!);
    if (path == '/admin/signup' && req.method == 'POST') return _signup(req, res, lang);
    res.statusCode = HttpStatus.notFound;
    _html(res, _page(lang, '<h1>404</h1>'));
  }

  Future<void> _login(HttpRequest req, HttpResponse res, String lang) async {
    if (_locked) {
      res.statusCode = HttpStatus.tooManyRequests;
      return _html(res, _loginPage(lang, _t(lang, 'wait')));
    }
    final form = await _form(req);
    if (!_csrfOk(form)) {
      res.statusCode = HttpStatus.forbidden;
      return _html(res, _loginPage(lang, _t(lang, 'csrf')));
    }
    final given = form['password'] ?? '';
    final password = config.adminPassword ?? '';
    if (!_same(given, password)) {
      _fails.add(DateTime.now());
      await Future<void>.delayed(const Duration(milliseconds: 700));
      res.statusCode = HttpStatus.unauthorized;
      return _html(res, _loginPage(lang, _t(lang, 'wrong')));
    }
    _setCookie(req, _token!, 7 * 24 * 3600);
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, '/admin');
  }

  Future<void> _signup(HttpRequest req, HttpResponse res, String lang) async {
    final form = await _form(req);
    if (!_csrfOk(form)) {
      res.statusCode = HttpStatus.forbidden;
      return _html(res, _page(lang, '<p>${_t(lang, 'csrf')}</p>'));
    }
    final on = form['on'] == '1';
    if (on && !smsReady) {
      res.statusCode = HttpStatus.badRequest;
      return _html(res, _page(lang, '<p>${_t(lang, 'smsMissing')}</p>'));
    }
    await onSignup(on);
    _audit(on ? 'signup on' : 'signup off');
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, '/admin');
  }

  Future<void> _userAction(HttpRequest req, HttpResponse res, String lang, String slug, String action) async {
    final user = users.bySlug[slug];
    final space = _spaceFor(slug);
    if (user == null && (space == null || space.person == null)) {
      res.statusCode = HttpStatus.notFound;
      return _html(res, _page(lang, '<p>404</p>'));
    }
    final form = await _form(req);
    if (!_csrfOk(form)) {
      res.statusCode = HttpStatus.forbidden;
      return _html(res, _page(lang, '<p>${_t(lang, 'csrf')}</p>'));
    }
    if (user == null) {
      res.statusCode = HttpStatus.badRequest;
      return _html(res, _page(lang, '<p>${_t(lang, 'unknown')}</p>'));
    }
    if (action == 'disable') {
      await users.setDisabled(user, true);
      if (space != null) space.disabled = true;
      _audit('disable $slug');
    } else if (action == 'enable') {
      await users.setDisabled(user, false);
      if (space != null) space.disabled = false;
      _audit('enable $slug');
    } else if (action == 'logout') {
      final secret = await users.rotateSecret(user);
      if (space != null) await space.rotate(secret);
      _audit('logout $slug');
    } else if (action == 'rename') {
      final name = form['name'] ?? '';
      await users.rename(user, name);
      if (space != null && space.person != null) {
        space.person = Person(space.person!.name, user.name, space.person!.password, phone: user.phone);
      }
      _audit('rename $slug');
    } else if (action == 'delete') {
      if (form['confirm'] != '1') {
        res.statusCode = HttpStatus.badRequest;
        return _html(res, _page(lang, '<p>${_t(lang, 'confirm')}</p>'));
      }
      if (space != null) {
        space.sync?.stop();
        spaces.remove(space);
        final dir = Directory(space.dataDir);
        if (await dir.exists()) {
          try {
            await dir.delete(recursive: true);
          } catch (e) {
            stderr.writeln('[admin] delete ${space.dataDir}: $e');
          }
        }
      }
      await users.remove(user);
      _audit('delete $slug');
    } else {
      res.statusCode = HttpStatus.badRequest;
      return _html(res, _page(lang, '<p>${_t(lang, 'unknown')}</p>'));
    }
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, '/admin/users');
  }

  Future<void> _backup(HttpRequest req, HttpResponse res, String slug) async {
    final space = _spaceFor(slug);
    if (space == null) {
      res.statusCode = HttpStatus.notFound;
      return;
    }
    final tmp = File('${Directory.systemTemp.path}/gymplus-$slug-${DateTime.now().millisecondsSinceEpoch}.zip');
    try {
      final encoder = ZipFileEncoder()..create(tmp.path);
      final dir = Directory(space.dataDir);
      if (await dir.exists()) {
        await for (final e in dir.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          final rel = e.path.substring(dir.path.length + 1);
          if (rel == 'sync' || rel.startsWith('sync/')) continue;
          try {
            await encoder.addFile(e, rel);
          } catch (e) {
            stderr.writeln('[admin] zip $rel: $e');
          }
        }
      }
      await encoder.close();
      res.headers
        ..contentType = ContentType('application', 'zip')
        ..set('content-disposition',
            'attachment; filename="gymplus-${space.person?.name ?? 'space'}-${DateTime.now().toIso8601String().split('T').first}.zip"');
      res.contentLength = await tmp.length();
      await res.addStream(tmp.openRead());
      _audit('backup $slug');
    } catch (e) {
      stderr.writeln('[admin] backup: $e');
      res.statusCode = HttpStatus.internalServerError;
      _html(res, _page(langOf(req), '<p>${_t(langOf(req), 'failed')}</p>'));
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  bool _csrfOk(Map<String, String> form) {
    final given = form['csrf'] ?? '';
    return _token != null && _token!.isNotEmpty && _same(given, _csrf);
  }

  Future<Map<String, String>> _form(HttpRequest req) async {
    final max = 8192;
    final builder = BytesBuilder();
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > max) return const {};
    }
    final text = utf8.decode(builder.takeBytes(), allowMalformed: true);
    try {
      return Uri.splitQueryString(text);
    } catch (_) {
      final out = <String, String>{};
      for (final pair in text.split('&')) {
        final cut = pair.indexOf('=');
        if (cut < 0) continue;
        String decode(String v) {
          try {
            return Uri.decodeQueryComponent(v);
          } catch (_) {
            return v;
          }
        }

        out[decode(pair.substring(0, cut))] = decode(pair.substring(cut + 1));
      }
      return out;
    }
  }

  void _audit(String action) {
    try {
      _logFile.writeAsStringSync(
          '${DateTime.now().toUtc().toIso8601String()} admin $action\n',
          mode: FileMode.append,
          flush: true);
    } catch (_) {}
  }

  int _dirSize(String path) {
    var total = 0;
    try {
      for (final e in Directory(path).listSync(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            total += e.lengthSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  void _html(HttpResponse res, String html) {
    res.headers.contentType = ContentType.html;
    res.write(html);
  }

  Map<String, String> _strings(String lang) => lang == 'fa'
      ? const {
          'title': 'مدیریت Gym+',
          'signin': 'ورود مدیر',
          'password': 'رمز مدیر',
          'wrong': 'رمز درست نیست.',
          'wait': 'تلاش زیاد؛ چند دقیقه بعد دوباره امتحان کن.',
          'csrf': 'درخواست معتبر نیست. صفحه را دوباره باز کن.',
          'dashboard': 'داشبورد',
          'users': 'کاربران',
          'logout': 'خروج',
          'version': 'نسخه',
          'uptime': 'مدت اجرا',
          'disk': 'حجم داده‌ها',
          'count': 'کاربران',
          'disabledCount': 'غیرفعال',
          'signup': 'ثبت‌نام',
          'signupOpen': 'باز است',
          'signupClosed': 'بسته است',
          'smsMissing': 'پیامک تنظیم نشده؛ اول اعتبارنامهٔ ملی پیامک را در .env بگذار.',
          'open': 'باز کردن',
          'close': 'بستن',
          'name': 'نام',
          'phone': 'موبایل',
          'created': 'ثبت',
          'last': 'آخرین ورود',
          'size': 'حجم',
          'status': 'وضعیت',
          'active': 'فعال',
          'disabled': 'غیرفعال',
          'actions': 'عملیات',
          'disable': 'غیرفعال کن',
          'enable': 'فعال کن',
          'rename': 'تغییر نام',
          'logoutUser': 'خروج اجباری',
          'backup': 'بکاپ',
          'delete': 'حذف',
          'confirm': 'برای حذف، تیک تأیید را بزن.',
          'confirmLabel': 'داده‌های این کاربر برای همیشه حذف شود',
          'save': 'ذخیره',
          'envPeople': 'کاربران GYMMANE_PEOPLE (فقط با .env قابل تغییرند)',
          'firstSpace': 'فضای اصلی (بدون کاربر)',
          'audit': 'آخرین عملیات',
          'unknown': 'عملیات ناشناخته.',
          'failed': 'انجام نشد؛ لاگ سرور را ببین.',
          'back': 'بازگشت',
          'noUsers': 'هنوز کاربری ثبت‌نام نکرده.',
          'advice': 'این پنل فقط با HTTPS استفاده شود.',
        }
      : const {
          'title': 'Gym+ admin',
          'signin': 'Admin sign in',
          'password': 'Admin password',
          'wrong': 'That password is not right.',
          'wait': 'Too many tries; wait a few minutes.',
          'csrf': 'Invalid request. Reload the page.',
          'dashboard': 'Dashboard',
          'users': 'Users',
          'logout': 'Sign out',
          'version': 'Version',
          'uptime': 'Uptime',
          'disk': 'Data size',
          'count': 'Users',
          'disabledCount': 'Disabled',
          'signup': 'Sign up',
          'signupOpen': 'Open',
          'signupClosed': 'Closed',
          'smsMissing': 'SMS is not configured; set the Melli Payamak credentials in .env first.',
          'open': 'Open',
          'close': 'Close',
          'name': 'Name',
          'phone': 'Phone',
          'created': 'Created',
          'last': 'Last login',
          'size': 'Size',
          'status': 'Status',
          'active': 'Active',
          'disabled': 'Disabled',
          'actions': 'Actions',
          'disable': 'Disable',
          'enable': 'Enable',
          'rename': 'Rename',
          'logoutUser': 'Force sign out',
          'backup': 'Backup',
          'delete': 'Delete',
          'confirm': 'Tick the confirmation to delete.',
          'confirmLabel': 'Delete this user and all their data for good',
          'save': 'Save',
          'envPeople': 'GYMMANE_PEOPLE users (only .env can change them)',
          'firstSpace': 'First space (no user)',
          'audit': 'Recent actions',
          'unknown': 'Unknown action.',
          'failed': 'That did not work; check the server log.',
          'back': 'Back',
          'noUsers': 'Nobody has signed up yet.',
          'advice': 'Use this panel over HTTPS only.',
        };

  String _t(String lang, String key) => _strings(lang)[key] ?? key;

  String _page(String lang, String body, {bool nav = true}) {
    final s = _strings(lang);
    final rtl = lang == 'fa';
    return '''<!DOCTYPE html>
<html lang="$lang"${rtl ? ' dir="rtl"' : ''}>
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${_esc(s['title']!)}</title>
<style>
*{box-sizing:border-box}
body{margin:0;background:#0A0A0A;color:#F2EEE9;font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Nunito,sans-serif}
header{display:flex;align-items:center;gap:16px;padding:18px 22px;border-bottom:1px solid #24211E}
header h1{font-size:18px;margin:0;font-weight:800}
header nav{display:flex;gap:14px;margin-inline-start:auto;align-items:center}
a{color:#D9A184;text-decoration:none}
a:hover{text-decoration:underline}
main{max-width:960px;margin:0 auto;padding:26px 18px 60px}
h2{font-size:16px;margin:26px 0 10px}
.card{background:#141312;border:1px solid #24211E;border-radius:16px;padding:16px;margin:10px 0}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:10px}
.stat b{display:block;font-size:22px;margin-top:4px}
.muted{color:#8C857F}
table{width:100%;border-collapse:collapse;font-size:13.5px}
th,td{text-align:start;padding:10px 8px;border-bottom:1px solid #24211E;vertical-align:top}
th{color:#8C857F;font-weight:600;font-size:12px}
tr:last-child td{border-bottom:0}
form{display:inline-flex;gap:6px;align-items:center;margin:0}
input[type=password],input[type=text]{height:40px;padding:0 12px;border-radius:10px;border:1px solid #33302C;background:#0F0E0D;color:#F2EEE9;font:inherit}
button{height:34px;padding:0 12px;border:0;border-radius:9px;background:#F2EEE9;color:#0A0A0A;font:inherit;font-weight:700;cursor:pointer}
button.ghost{background:#241F1C;color:#F2EEE9}
button.danger{background:#3A1F1B;color:#FFB3A7}
button:active{transform:scale(.98)}
.bad{color:#FFB3A7}
.note{color:#D9A184;font-size:13px}
.inline{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
</style>
</head>
<body>
<header>
  <h1>${_esc(s['title']!)}</h1>
  ${nav ? '<nav><a href="/admin">${_esc(s['dashboard']!)}</a><a href="/admin/users">${_esc(s['users']!)}</a><a href="/admin/logout">${_esc(s['logout']!)}</a></nav>' : ''}
</header>
<main>$body</main>
</body>
</html>''';
  }

  String _loginPage(String lang, String? error) {
    final s = _strings(lang);
    return _page(
      lang,
      '''<div class="card" style="max-width:380px;margin:60px auto">
<h2 style="margin-top:0">${_esc(s['signin']!)}</h2>
${error != null ? '<p class="bad">${_esc(error)}</p>' : ''}
<form method="post" action="/admin/login" style="display:flex;flex-direction:column;gap:10px;align-items:stretch">
<input type="hidden" name="csrf" value="$_csrf">
<input type="password" name="password" placeholder="${_esc(s['password']!)}" autocomplete="current-password" required autofocus>
<button type="submit">${_esc(s['signin']!)}</button>
</form>
<p class="muted" style="font-size:12px">${_esc(s['advice']!)}</p>
</div>''',
      nav: false,
    );
  }

  String _dashboard(String lang, HttpRequest req) {
    final s = _strings(lang);
    final phoneUsers = users.all;
    final disabled = phoneUsers.where((u) => u.disabled).length;
    final uptime = DateTime.now().difference(startedAt);
    final h = uptime.inHours;
    final m = uptime.inMinutes.remainder(60);
    final total = _dirSize(config.dataDir);
    final on = signupOpen();
    final log = _tailLog();
    return _page(
      lang,
      '''<div class="grid">
  <div class="card stat"><span class="muted">${_esc(s['version']!)}</span><b>$version</b></div>
  <div class="card stat"><span class="muted">${_esc(s['uptime']!)}</span><b>${h}h ${m}m</b></div>
  <div class="card stat"><span class="muted">${_esc(s['count']!)}</span><b>${phoneUsers.length}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['disabledCount']!)}</span><b>$disabled</b></div>
  <div class="card stat"><span class="muted">${_esc(s['disk']!)}</span><b>${_size(total)}</b></div>
</div>
<h2>${_esc(s['signup']!)}</h2>
<div class="card inline">
  <b>${_esc(on ? s['signupOpen']! : s['signupClosed']!)}</b>
  ${smsReady ? '' : '<span class="note">${_esc(s['smsMissing']!)}</span>'}
  <form method="post" action="/admin/signup">
    <input type="hidden" name="csrf" value="$_csrf">
    <input type="hidden" name="on" value="${on ? '0' : '1'}">
    <button class="${on ? 'ghost' : ''}" ${!smsReady && !on ? 'disabled' : ''}>
      ${_esc(on ? s['close']! : s['open']!)}
    </button>
  </form>
</div>
<h2>${_esc(s['audit']!)}</h2>
<div class="card"><pre style="margin:0;white-space:pre-wrap;font-size:12.5px;color:#8C857F">${_esc(log)}</pre></div>''',
    );
  }

  String _usersPage(String lang, HttpRequest req) {
    final s = _strings(lang);
    final rows = StringBuffer();
    final envPeople = config.people;
    for (final p in envPeople) {
      final space = _spaceFor(p.name);
      rows.write('<tr><td>${_esc(p.display)}</td><td class="muted">—</td><td class="muted">${_esc(p.name)}</td>'
          '<td class="muted">${_esc(s['envPeople']!)}</td>'
          '<td>${space == null ? '—' : _size(_dirSize(space.dataDir))}</td>'
          '<td><a href="/admin/users/${_esc(p.name)}/backup">${_esc(s['backup']!)}</a></td></tr>');
    }
    for (final u in users.all) {
      final space = _spaceFor(u.slug);
      final dis = u.disabled;
      rows.write('''<tr>
<td>${_esc(u.name)}</td>
<td class="muted">${_esc(_mask(u.phone))}</td>
<td class="muted">${_esc(u.slug)}</td>
<td class="muted">${_esc(u.createdAt.toIso8601String().split('T').first)}<br>${_esc(u.lastLogin.toIso8601String().split('T').first)}</td>
<td>${space == null ? '—' : _size(_dirSize(space.dataDir))}</td>
<td>${dis ? '<span class="bad">${_esc(s['disabled']!)}</span>' : _esc(s['active']!)}</td>
<td>
  <div class="inline">
    <form method="post" action="/admin/users/${u.slug}/${dis ? 'enable' : 'disable'}">
      <input type="hidden" name="csrf" value="$_csrf">
      <button class="ghost">${_esc(dis ? s['enable']! : s['disable']!)}</button>
    </form>
    <form method="post" action="/admin/users/${u.slug}/logout">
      <input type="hidden" name="csrf" value="$_csrf">
      <button class="ghost">${_esc(s['logoutUser']!)}</button>
    </form>
    <a href="/admin/users/${u.slug}/backup">${_esc(s['backup']!)}</a>
    <form method="post" action="/admin/users/${u.slug}/rename">
      <input type="hidden" name="csrf" value="$_csrf">
      <input type="text" name="name" value="${_esc(u.name)}" maxlength="40" style="width:120px">
      <button class="ghost">${_esc(s['save']!)}</button>
    </form>
    <form method="post" action="/admin/users/${u.slug}/delete" onsubmit="return this.querySelector('[name=confirm]').checked && confirm('${_esc(s['delete']!)}?')">
      <input type="hidden" name="csrf" value="$_csrf">
      <label class="muted" style="font-size:11px"><input type="checkbox" name="confirm" value="1"> ${_esc(s['confirmLabel']!)}</label>
      <button class="danger">${_esc(s['delete']!)}</button>
    </form>
  </div>
</td>
</tr>''');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="7" class="muted">${_esc(s['noUsers']!)}</td></tr>');
    return _page(
      lang,
      '''<h2>${_esc(s['users']!)}</h2>
<div class="card" style="overflow:auto">
<table>
<thead><tr><th>${_esc(s['name']!)}</th><th>${_esc(s['phone']!)}</th><th>slug</th><th>${_esc(s['created']!)}</th><th>${_esc(s['size']!)}</th><th>${_esc(s['status']!)}</th><th>${_esc(s['actions']!)}</th></tr></thead>
<tbody>$rows</tbody>
</table>
</div>''',
    );
  }

  String _tailLog() {
    try {
      if (!_logFile.existsSync()) return '';
      final lines = _logFile.readAsLinesSync();
      return lines.skip(lines.length > 20 ? lines.length - 20 : 0).join('\n');
    } catch (_) {
      return '';
    }
  }

  static String _mask(String phone) =>
      phone.length < 8 ? '***' : '${phone.substring(0, 4)}***${phone.substring(phone.length - 4)}';
}

String _esc(String s) => const HtmlEscape().convert(s);
