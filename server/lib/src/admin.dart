import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'admin_store.dart';
import 'config.dart';
import 'server.dart';
import 'signup.dart';
import 'sms.dart';

class Admin {
  Admin({
    required this.config,
    required this.users,
    required this.admins,
    required this.sessions,
    required this.settings,
    required this.settingsFile,
    required this.audit,
    required this.activity,
    required this.smsLog,
    required this.spaces,
    required this.startedAt,
    required this.version,
    required this.smsSender,
    required this.smsCredit,
    required this.smsReady,
    required this.multiAdmin,
    required this.onSettingsChanged,
    required this.onRestart,
    required this.langOf,
    required this.ipOf,
  });

  final Config config;
  final UserStore users;
  final AdminStore admins;
  final AdminSessions sessions;
  final Settings settings;
  final File settingsFile;
  final AuditLog audit;
  final ActivityLog activity;
  final SmsLog smsLog;
  final List<Space> spaces;
  final DateTime startedAt;
  final String version;
  final SmsTransport? smsSender;
  final MelliPayamakSms? smsCredit;
  final bool smsReady;
  final bool multiAdmin;
  final Future<void> Function() onSettingsChanged;
  final Future<void> Function() onRestart;
  final String Function(HttpRequest) langOf;
  final String Function(HttpRequest) ipOf;

  static const _cookie = 'gymmane-admin';
  static const _maxFails = 10;
  static const _failWindow = Duration(minutes: 10);
  static const _pageSize = 20;

  final List<DateTime> _fails = [];
  AdminUser? _me;
  AdminSession? _session;
  String? _token;
  Map<String, String> _query = const {};

  Directory get _backupDir {
    final dir = Directory('${config.dataDir}/admin/backups');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  bool get _owner => _me?.role == 'owner';
  bool get _writer => _me?.role == 'owner' || _me?.role == 'operator';

  Future<void> init() async {
    await admins.load();
    await sessions.load();
    await activity.load();
    await _ensureBootstrap();
  }

  Future<void> _ensureBootstrap() async {
    if (admins.admins.isNotEmpty) return;
    final pass = config.adminPassword;
    if (pass == null || pass.length < 8) return;
    await admins.add(username: 'admin', name: 'Admin', password: pass, role: 'owner');
  }

  String _csrf() => _hmac('csrf:${_token ?? ''}');

  String _hmac(String value) => base64Url
      .encode(Hmac(sha256, utf8.encode('${config.adminPassword}|${config.dataDir}')).convert(utf8.encode(value)).bytes)
      .replaceAll('=', '');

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

  AdminSession? _sessionOf(HttpRequest req) {
    for (final line in req.headers[HttpHeaders.cookieHeader] ?? const <String>[]) {
      for (final part in line.split(';')) {
        final eq = part.indexOf('=');
        if (eq < 0) continue;
        if (part.substring(0, eq).trim() != _cookie) continue;
        final token = part.substring(eq + 1).trim();
        final session = sessions.lookup(token);
        if (session != null) {
          _token = token;
          return session;
        }
      }
    }
    return null;
  }

  bool _authed(HttpRequest req) {
    final session = _sessionOf(req);
    if (session == null) return false;
    final user = admins.byId(session.adminId);
    if (user == null || user.disabled) return false;
    _me = user;
    _session = session;
    return true;
  }

  void _setCookie(HttpRequest req, String value, int maxAge) {
    final secure = req.requestedUri.scheme == 'https' ||
        (req.headers.value('x-forwarded-proto') ?? '').toLowerCase().startsWith('https');
    req.response.headers.add('set-cookie',
        '$_cookie=$value; Path=/admin; Max-Age=$maxAge; HttpOnly; SameSite=Strict${secure ? '; Secure' : ''}');
  }

  Future<void> handle(HttpRequest req, String path) async {
    final res = req.response;
    res.headers
      ..set('cache-control', 'no-store')
      ..set('x-frame-options', 'DENY')
      ..set('x-content-type-options', 'nosniff')
      ..set('x-robots-tag', 'noindex');
    final lang = langOf(req);
    _query = req.uri.queryParameters;
    if (path == '/admin/login') {
      if (req.method == 'GET') return _html(res, _loginPage(lang, null));
      return _login(req, res, lang);
    }
    if (!_authed(req)) {
      if (path == '/admin') return _html(res, _loginPage(lang, null));
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/admin');
      return;
    }
    await sessions.touch(_session!);
    final q = req.uri.queryParameters;
    if (path == '/admin/logout') {
      await sessions.remove(_token!);
      _setCookie(req, '', 0);
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/admin');
      return;
    }
    if (path == '/admin' && req.method == 'GET') return _html(res, _dashboard(lang, q));
    if (path == '/admin/users' && req.method == 'GET') return _html(res, _usersPage(lang, q));
    if (path == '/admin/users/bulk' && req.method == 'POST') return _bulk(req, res, lang);
    final detail = RegExp(r'^/admin/users/([a-z0-9-]+)$').firstMatch(path);
    if (detail != null && req.method == 'GET') return _html(res, _userDetail(lang, detail.group(1)!));
    final action = RegExp(r'^/admin/users/([a-z0-9-]+)/([a-z]+)$').firstMatch(path);
    if (action != null && req.method == 'POST') return _userAction(req, res, lang, action.group(1)!, action.group(2)!);
    if (path == '/admin/pending' && req.method == 'GET') return _html(res, _pendingPage(lang));
    final pending = RegExp(r'^/admin/pending/([a-z0-9-]+)/(approve|reject)$').firstMatch(path);
    if (pending != null && req.method == 'POST') {
      return _pendingAction(req, res, lang, pending.group(1)!, pending.group(2)!);
    }
    if (path == '/admin/sms' && req.method == 'GET') return _html(res, await _smsPage(lang));
    if (path == '/admin/sms/test' && req.method == 'POST') return _smsTest(req, res, lang);
    if (path == '/admin/sms/template' && req.method == 'POST') return _smsTemplate(req, res, lang);
    if (path == '/admin/settings' && req.method == 'GET') {
      if (!_owner) return _forbidden(res, lang);
      return _html(res, _settingsPage(lang));
    }
    if (path == '/admin/settings' && req.method == 'POST') return _settingsSave(req, res, lang);
    if (path == '/admin/backups' && req.method == 'GET') return _html(res, _backupsPage(lang));
    if (path == '/admin/backups/create' && req.method == 'POST') return _backupCreate(req, res, lang);
    if (path == '/admin/backups/restore' && req.method == 'POST') return _backupRestore(req, res, lang);
    final download = RegExp(r'^/admin/backups/([A-Za-z0-9._-]+)$').firstMatch(path);
    if (download != null && req.method == 'GET') return _backupDownload(req, res, download.group(1)!);
    if (path == '/admin/admins' && req.method == 'GET') {
      if (!_owner) return _forbidden(res, lang);
      return _html(res, _adminsPage(lang));
    }
    if (path == '/admin/admins/add' && req.method == 'POST') return _adminAdd(req, res, lang);
    final adminAction = RegExp(r'^/admin/admins/([A-Za-z0-9]+)/([a-z]+)$').firstMatch(path);
    if (adminAction != null && req.method == 'POST') {
      return _adminAction(req, res, lang, adminAction.group(1)!, adminAction.group(2)!);
    }
    if (path == '/admin/audit' && req.method == 'GET') return _html(res, _auditPage(lang, q));
    final export = RegExp(r'^/admin/export/(users|sms|audit)\.csv$').firstMatch(path);
    if (export != null && req.method == 'GET') return _export(req, res, export.group(1)!);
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
    final username = (form['username'] ?? 'admin').trim().toLowerCase();
    final password = form['password'] ?? '';
    final user = admins.byUsername(username);
    if (user == null || user.disabled || !AdminStore.verify(password, user.salt, user.hash)) {
      _fails.add(DateTime.now());
      await Future<void>.delayed(const Duration(milliseconds: 700));
      res.statusCode = HttpStatus.unauthorized;
      return _html(res, _loginPage(lang, _t(lang, 'wrong')));
    }
    _fails.clear();
    await admins.touch(user);
    final token = await sessions.create(user.id);
    _token = token;
    _setCookie(req, token, 7 * 24 * 3600);
    audit.add(admin: user.username, action: 'login', ip: ipOf(req));
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, '/admin');
  }

  bool get _locked {
    final since = DateTime.now().subtract(_failWindow);
    _fails.removeWhere((at) => at.isBefore(since));
    return _fails.length >= _maxFails;
  }

  Future<void> _settingsSave(HttpRequest req, HttpResponse res, String lang) async {
    if (!_owner) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    settings.signup = form['signup'] == '1';
    settings.approval = form['approval'] == '1';
    settings.maintenance = form['maintenance'] == '1';
    settings.invite = (form['invite'] ?? '').trim();
    settings.prefixes = (form['prefixes'] ?? '').trim();
    settings.announcement = (form['announcement'] ?? '').trim();
    settings.smsTemplate = (form['smsTemplate'] ?? settings.smsTemplate).trim();
    settings.maxUsers = int.tryParse(form['maxUsers'] ?? '') ?? settings.maxUsers;
    settings.backupKeep = int.tryParse(form['backupKeep'] ?? '') ?? settings.backupKeep;
    if (settings.maxUsers < 1) settings.maxUsers = 1;
    if (settings.backupKeep < 1) settings.backupKeep = 1;
    settings.save(settingsFile);
    await onSettingsChanged();
    audit.add(admin: _me!.username, action: 'settings', ip: ipOf(req));
    _redirect(res, '/admin/settings', ok: 'saved');
  }

  Future<void> _smsTest(HttpRequest req, HttpResponse res, String lang) async {
    if (!_writer) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final phone = normalizePhone(form['phone'] ?? '');
    if (phone == null) return _redirect(res, '/admin/sms', err: 'phone');
    final sender = smsSender;
    if (sender == null || !smsReady) return _redirect(res, '/admin/sms', err: 'smsMissing');
    final result = await LoggingSms(sender, smsLog, purpose: 'admin test')
        .send(phone, 'Gym+ admin test · ${DateTime.now().toIso8601String()}');
    audit.add(admin: _me!.username, action: 'sms test', target: phone, ip: ipOf(req));
    return _redirect(res, '/admin/sms', ok: result.ok ? 'sent' : 'failed', err: result.ok ? null : 'failed');
  }

  Future<void> _smsTemplate(HttpRequest req, HttpResponse res, String lang) async {
    if (!_owner) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final text = (form['smsTemplate'] ?? '').trim();
    if (!text.contains('{code}')) return _redirect(res, '/admin/sms', err: 'template');
    settings.smsTemplate = text;
    settings.save(settingsFile);
    await onSettingsChanged();
    _redirect(res, '/admin/sms', ok: 'saved');
  }

  Future<void> _userAction(HttpRequest req, HttpResponse res, String lang, String slug, String action) async {
    if (!_writer) return _forbidden(res, lang);
    final user = users.bySlug[slug];
    final space = _spaceFor(slug);
    if (user == null || space == null) {
      res.statusCode = HttpStatus.notFound;
      return _html(res, _page(lang, '<p>404</p>'));
    }
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    switch (action) {
      case 'disable':
        await users.setDisabled(user, true);
        space.disabled = true;
        audit.add(admin: _me!.username, action: 'disable', target: slug, ip: ipOf(req));
      case 'enable':
        await users.setDisabled(user, false);
        space.disabled = false;
        audit.add(admin: _me!.username, action: 'enable', target: slug, ip: ipOf(req));
      case 'logout':
        final secret = await users.rotateSecret(user);
        await space.rotate(secret);
        audit.add(admin: _me!.username, action: 'force logout', target: slug, ip: ipOf(req));
      case 'rename':
        await users.rename(user, form['name'] ?? '');
        if (space.person != null) {
          space.person = Person(space.person!.name, user.name, space.person!.password, phone: user.phone);
        }
        audit.add(admin: _me!.username, action: 'rename', target: slug, ip: ipOf(req));
      case 'delete':
        if (form['confirm'] != '1') return _redirect(res, '/admin/users/$slug', err: 'confirm');
        await _deleteUser(user, space);
        audit.add(admin: _me!.username, action: 'delete', target: slug, ip: ipOf(req));
        return _redirect(res, '/admin/users', ok: 'deleted');
      case 'approve':
        await users.setPending(user, false);
        space.pending = false;
        audit.add(admin: _me!.username, action: 'approve', target: slug, ip: ipOf(req));
      case 'reject':
        if (form['confirm'] != '1') return _redirect(res, '/admin/pending', err: 'confirm');
        await _deleteUser(user, space);
        audit.add(admin: _me!.username, action: 'reject', target: slug, ip: ipOf(req));
        return _redirect(res, '/admin/pending', ok: 'rejected');
      default:
        return _redirect(res, '/admin/users', err: 'unknown');
    }
    return _redirect(res, '/admin/users/$slug', ok: 'done');
  }

  Future<void> _pendingAction(HttpRequest req, HttpResponse res, String lang, String slug, String action) async {
    if (!_writer) return _forbidden(res, lang);
    return _userAction(req, res, lang, slug, action == 'approve' ? 'approve' : 'reject');
  }

  Future<void> _bulk(HttpRequest req, HttpResponse res, String lang) async {
    if (!_writer) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final action = form['action'] ?? '';
    final slugs = (form['slugs'] ?? '').split(',').where((s) => s.trim().isNotEmpty).toList();
    if (slugs.isEmpty) return _redirect(res, '/admin/users', err: 'empty');
    for (final slug in slugs) {
      final user = users.bySlug[slug];
      final space = _spaceFor(slug);
      if (user == null || space == null) continue;
      if (action == 'disable') {
        await users.setDisabled(user, true);
        space.disabled = true;
      } else if (action == 'enable') {
        await users.setDisabled(user, false);
        space.disabled = false;
      } else if (action == 'approve') {
        await users.setPending(user, false);
        space.pending = false;
      }
    }
    audit.add(admin: _me!.username, action: 'bulk $action', target: '${slugs.length}', ip: ipOf(req));
    _redirect(res, '/admin/users', ok: 'done');
  }

  Future<void> _deleteUser(User user, Space space) async {
    space.sync?.stop();
    spaces.remove(space);
    try {
      final dir = Directory(space.dataDir);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      stderr.writeln('[admin] delete: $e');
    }
    await users.remove(user);
  }

  Future<void> _adminAdd(HttpRequest req, HttpResponse res, String lang) async {
    if (!_owner || !multiAdmin) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final username = (form['username'] ?? '').trim().toLowerCase();
    final password = form['password'] ?? '';
    if (!RegExp(r'^[a-z0-9._-]{3,24}$').hasMatch(username) || password.length < 8) {
      return _redirect(res, '/admin/admins', err: 'input');
    }
    if (admins.byUsername(username) != null) return _redirect(res, '/admin/admins', err: 'exists');
    final a = await admins.add(
      username: username,
      name: (form['name'] ?? '').trim().isEmpty ? username : form['name']!.trim(),
      password: password,
      role: AdminStore.roles.contains(form['role']) ? form['role']! : 'operator',
    );
    audit.add(admin: _me!.username, action: 'admin add', target: a.username, ip: ipOf(req));
    _redirect(res, '/admin/admins', ok: 'added');
  }

  Future<void> _adminAction(HttpRequest req, HttpResponse res, String lang, String id, String action) async {
    if (!_owner || !multiAdmin) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final target = admins.byId(id);
    if (target == null) return _redirect(res, '/admin/admins', err: 'missing');
    if (target.id == _me!.id) return _redirect(res, '/admin/admins', err: 'self');
    switch (action) {
      case 'disable':
        await admins.setDisabled(target, true);
        await sessions.removeAdmin(target.id);
      case 'enable':
        await admins.setDisabled(target, false);
      case 'remove':
        await admins.remove(target);
        await sessions.removeAdmin(target.id);
      case 'password':
        final password = form['password'] ?? '';
        if (password.length < 8) return _redirect(res, '/admin/admins', err: 'input');
        await admins.setPassword(target, password);
        await sessions.removeAdmin(target.id);
      default:
        return _redirect(res, '/admin/admins', err: 'unknown');
    }
    audit.add(admin: _me!.username, action: 'admin $action', target: target.username, ip: ipOf(req));
    _redirect(res, '/admin/admins', ok: 'done');
  }

  Future<void> _backupCreate(HttpRequest req, HttpResponse res, String lang) async {
    if (!_writer) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    try {
      final file = await createBackup();
      audit.add(admin: _me!.username, action: 'backup', target: file.uri.pathSegments.last, ip: ipOf(req));
      _redirect(res, '/admin/backups', ok: 'backed');
    } catch (e) {
      stderr.writeln('[admin] backup: $e');
      _redirect(res, '/admin/backups', err: 'failed');
    }
  }

  Future<File> createBackup() async {
    final dir = _backupDir;
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '').split('.').first.replaceAll('-', '');
    final file = File('${dir.path}/gymplus-$stamp.zip');
    final encoder = ZipFileEncoder()..create(file.path);
    final root = Directory(config.dataDir);
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(root.path.length + 1);
      if (rel.startsWith('sync/') || rel == 'sync') continue;
      if (rel.startsWith('admin/') || rel.startsWith('admin${Platform.pathSeparator}')) continue;
      try {
        await encoder.addFile(e, rel);
      } catch (err) {
        stderr.writeln('[admin] zip $rel: $err');
      }
    }
    await encoder.close();
    await _pruneBackups();
    return file;
  }

  Future<void> _pruneBackups() async {
    final files = _backupDir.listSync().whereType<File>().where((f) => f.path.endsWith('.zip')).toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    for (var i = settings.backupKeep; i < files.length; i++) {
      if (files[i].path.endsWith('.zip')) {
        if (!files[i].path.contains('before-restore')) {
          try {
            files[i].deleteSync();
          } catch (_) {}
        }
      }
    }
  }

  Future<void> _backupRestore(HttpRequest req, HttpResponse res, String lang) async {
    if (!_owner) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final name = form['backup'] ?? '';
    if (form['confirm'] != 'RESTORE') return _redirect(res, '/admin/backups', err: 'confirm');
    if (!RegExp(r'^[A-Za-z0-9._-]+\.zip$').hasMatch(name)) return _redirect(res, '/admin/backups', err: 'input');
    final file = File('${_backupDir.path}/$name');
    if (!await file.exists()) return _redirect(res, '/admin/backups', err: 'missing');
    final tmp = Directory('${config.dataDir}.restore');
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
      await tmp.create(recursive: true);
      await extractFileToDisk(file.path, tmp.path);
      if (!File('${tmp.path}/users.json').existsSync() && !File('${tmp.path}/state.json').existsSync()) {
        await tmp.delete(recursive: true);
        return _redirect(res, '/admin/backups', err: 'invalid');
      }
      final safety = await createBackup();
      final old = '${config.dataDir}.before-restore';
      if (Directory(old).existsSync()) await Directory(old).delete(recursive: true);
      await Directory(config.dataDir).rename(old);
      await tmp.rename(config.dataDir);
      audit.add(admin: _me!.username, action: 'restore', target: name, ip: ipOf(req));
      stderr.writeln('[admin] restored $name; safety backup ${safety.path}');
      await onRestart();
    } catch (e) {
      stderr.writeln('[admin] restore: $e');
      _redirect(res, '/admin/backups', err: 'failed');
    }
  }

  Future<void> _backupDownload(HttpRequest req, HttpResponse res, String name) async {
    if (!RegExp(r'^[A-Za-z0-9._-]+\.zip$').hasMatch(name)) {
      res.statusCode = HttpStatus.badRequest;
      return;
    }
    final file = File('${_backupDir.path}/$name');
    if (!await file.exists()) {
      res.statusCode = HttpStatus.notFound;
      return;
    }
    res.headers
      ..contentType = ContentType('application', 'zip')
      ..set('content-disposition', 'attachment; filename="$name"');
    res.contentLength = await file.length();
    await res.addStream(file.openRead());
  }

  Future<void> _export(HttpRequest req, HttpResponse res, String kind) async {
    final buffer = StringBuffer();
    if (kind == 'users') {
      buffer.writeln('name,phone,slug,created,last_login,status,size_bytes');
      for (final u in users.all) {
        final space = _spaceFor(u.slug);
        buffer.writeln([
          _csv(u.name),
          u.phone,
          u.slug,
          u.createdAt.toIso8601String(),
          u.lastLogin.toIso8601String(),
          u.disabled ? 'disabled' : (u.pending ? 'pending' : 'active'),
          space == null ? 0 : _dirSize(space.dataDir),
        ].join(','));
      }
    } else if (kind == 'sms') {
      buffer.writeln('time,phone,ok,error,purpose');
      for (final m in smsLog.tail(10000).reversed) {
        buffer.writeln([
          m['ts'] ?? '',
          m['phone'] ?? '',
          m['ok'] == true ? '1' : '0',
          _csv(m['error']?.toString() ?? ''),
          _csv(m['purpose']?.toString() ?? ''),
        ].join(','));
      }
    } else {
      buffer.writeln('time,admin,action,target,ip');
      for (final m in audit.tail(10000).reversed) {
        buffer.writeln([
          m['ts'] ?? '',
          m['admin'] ?? '',
          _csv(m['action']?.toString() ?? ''),
          _csv(m['target']?.toString() ?? ''),
          m['ip'] ?? '',
        ].join(','));
      }
    }
    res.headers
      ..contentType = ContentType('text', 'csv', charset: 'utf-8')
      ..set('content-disposition', 'attachment; filename="$kind-${DateTime.now().toIso8601String().split('T').first}.csv"');
    res.write(buffer.toString());
  }

  String _csv(String s) =>
      s.contains(RegExp('[",\n]')) ? '"${s.replaceAll('"', '""')}"' : s;

  // ---------------------------------------------------------------- pages

  String _dashboard(String lang, Map<String, String> q) {
    final s = _strings(lang);
    final list = users.all;
    final pending = list.where((u) => u.pending).length;
    final disabled = list.where((u) => u.disabled).length;
    final active7 = <String>{};
    for (var i = 0; i < 7; i++) {
      active7.addAll(activity.usersByDay[ActivityLog.dayOf(DateTime.now().subtract(Duration(days: i)))] ?? const {});
    }
    final days = <DateTime>[];
    final signups = <int>[];
    final actives = <int>[];
    for (var i = 29; i >= 0; i--) {
      final d = DateTime.now().subtract(Duration(days: i));
      days.add(d);
      signups.add(list.where((u) => ActivityLog.dayOf(u.createdAt) == ActivityLog.dayOf(d)).length);
      actives.add(activity.activeOn(d));
    }
    final uptime = DateTime.now().difference(startedAt);
    final failed = smsLog.sentToday(ok: false);
    final sent = smsLog.sentToday();
    final maxSign = signups.fold<int>(1, (a, b) => a > b ? a : b);
    final maxActive = actives.fold<int>(1, (a, b) => a > b ? a : b);
    return _page(lang, '''
<div class="grid">
  <div class="card stat"><span class="muted">${_esc(s['version']!)}</span><b>$version</b></div>
  <div class="card stat"><span class="muted">${_esc(s['uptime']!)}</span><b>${uptime.inDays}d ${uptime.inHours.remainder(24)}h</b></div>
  <div class="card stat"><span class="muted">${_esc(s['users']!)}</span><b>${list.length}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['active7']!)}</span><b>${active7.length}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['pending']!)}</span><b>$pending</b></div>
  <div class="card stat"><span class="muted">${_esc(s['disabledCount']!)}</span><b>$disabled</b></div>
  <div class="card stat"><span class="muted">${_esc(s['disk']!)}</span><b>${_size(_dirSize(config.dataDir))}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsToday']!)}</span><b>$sent</b></div>
</div>
<h2>${_esc(s['signups30']!)} <span class="muted" style="font-size:12px">max $maxSign</span></h2>
<div class="card">${_bars(signups, maxSign)}</div>
<h2>${_esc(s['active30']!)} <span class="muted" style="font-size:12px">max $maxActive</span></h2>
<div class="card">${_bars(actives, maxActive, color: '#8FA88C')}</div>
${failed > 0 ? '<p class="bad">${_esc(s['smsFailed']!)}: $failed</p>' : ''}
<h2>${_esc(s['quick']!)}</h2>
<div class="card inline">
  <a class="btn ghost" href="/admin/users">${_esc(s['users']!)}</a>
  <a class="btn ghost" href="/admin/pending">${_esc(s['pending']!)}</a>
  <a class="btn ghost" href="/admin/sms">${_esc(s['sms']!)}</a>
  <a class="btn ghost" href="/admin/backups">${_esc(s['backups']!)}</a>
  <a class="btn ghost" href="/admin/audit">${_esc(s['audit']!)}</a>
</div>
<h2>${_esc(s['audit']!)}</h2>
${_auditTable(lang, audit.tail(8))}
''');
  }

  String _bars(List<int> values, int max, {String color = '#D9A184'}) {
    const w = 720.0, h = 110.0;
    final gap = 2.0;
    final bw = (w - gap * (values.length - 1)) / values.length;
    final bars = StringBuffer();
    for (var i = 0; i < values.length; i++) {
      final bh = max <= 0 ? 0.0 : (values[i] / max) * (h - 8);
      final x = i * (bw + gap);
      final y = h - bh;
      bars.write('<rect x="${x.toStringAsFixed(1)}" y="${y.toStringAsFixed(1)}" width="${bw.toStringAsFixed(1)}" '
          'height="${bh.toStringAsFixed(1)}" rx="2" fill="$color" opacity="${values[i] == 0 ? 0.15 : 0.9}"/>');
    }
    return '<svg viewBox="0 0 $w $h" style="width:100%;height:110px;display:block">$bars</svg>';
  }

  String _usersPage(String lang, Map<String, String> q) {
    final s = _strings(lang);
    final query = (q['q'] ?? '').trim().toLowerCase();
    final status = q['status'] ?? 'all';
    final page = int.tryParse(q['page'] ?? '') ?? 1;
    var list = users.all.where((u) {
      if (query.isNotEmpty && !('${u.name} ${u.phone} ${u.slug}'.toLowerCase().contains(query))) return false;
      if (status == 'active') return !u.disabled && !u.pending;
      if (status == 'disabled') return u.disabled;
      if (status == 'pending') return u.pending;
      return true;
    }).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final total = list.length;
    final pages = (total / _pageSize).ceil().clamp(1, 10000);
    final current = page.clamp(1, pages);
    list = list.skip((current - 1) * _pageSize).take(_pageSize).toList();
    final rows = StringBuffer();
    for (final u in list) {
      final space = _spaceFor(u.slug);
      final statusText = u.disabled ? s['disabled']! : (u.pending ? s['pending']! : s['active']!);
      final color = u.disabled || u.pending ? 'class="bad"' : '';
      rows.write('''<tr>
<td><input type="checkbox" name="slugs" value="${u.slug}" form="bulkform"></td>
<td><a href="/admin/users/${u.slug}">${_esc(u.name)}</a></td>
<td class="muted">${_esc(_mask(u.phone))}</td>
<td class="muted">${_esc(u.slug)}</td>
<td class="muted">${_esc(u.createdAt.toIso8601String().split('T').first)}<br>${_esc(u.lastLogin.toIso8601String().split('T').first)}</td>
<td>${space == null ? '—' : _size(_dirSize(space.dataDir))}</td>
<td $color>$statusText</td>
</tr>''');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="7" class="muted">${_esc(s['noUsers']!)}</td></tr>');
    final statusLinks = ['all', 'active', 'pending', 'disabled']
        .map((st) => '<a class="${status == st ? 'on' : ''}" href="/admin/users?status=$st&q=${Uri.encodeQueryComponent(query)}">${_esc(s[st == 'all' ? 'all' : st]!)}</a>')
        .join(' · ');
    return _page(lang, '''
<h2>${_esc(s['users']!)} <span class="muted" style="font-size:12px">$total</span></h2>
<div class="card inline">
  <form method="get" action="/admin/users" class="inline">
    <input type="text" name="q" value="${_esc(query)}" placeholder="${_esc(s['search']!)}">
    <input type="hidden" name="status" value="${_esc(status)}">
    <button class="ghost">${_esc(s['searchBtn']!)}</button>
  </form>
  <span class="muted">$statusLinks</span>
  <a class="btn ghost" href="/admin/export/users.csv">CSV</a>
</div>
${_flash(lang)}
<form id="bulkform" method="post" action="/admin/users/bulk">
  <input type="hidden" name="csrf" value="${_csrf()}">
  <div class="card inline">
    <select name="action">
      <option value="disable">${_esc(s['disable']!)}</option>
      <option value="enable">${_esc(s['enable']!)}</option>
      <option value="approve">${_esc(s['approve']!)}</option>
    </select>
    <button class="ghost">${_esc(s['apply']!)}</button>
    <span class="muted" style="font-size:12px">${_esc(s['bulkHint']!)}</span>
  </div>
  <div class="card" style="overflow:auto">
  <table><thead><tr><th></th><th>${_esc(s['name']!)}</th><th>${_esc(s['phone']!)}</th><th>slug</th><th>${_esc(s['created']!)}</th><th>${_esc(s['size']!)}</th><th>${_esc(s['status']!)}</th></tr></thead>
  <tbody>$rows</tbody></table></div>
</form>
${_pager('/admin/users?status=$status&q=${Uri.encodeQueryComponent(query)}', current, pages)}
''');
  }

  String _pendingPage(String lang) {
    final s = _strings(lang);
    final list = users.all.where((u) => u.pending).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final rows = StringBuffer();
    for (final u in list) {
      rows.write('''<tr><td><a href="/admin/users/${u.slug}">${_esc(u.name)}</a></td><td class="muted">${_esc(_mask(u.phone))}</td>
<td>${_esc(u.createdAt.toIso8601String().split('T').first)}</td>
<td><form method="post" action="/admin/pending/${u.slug}/approve"><input type="hidden" name="csrf" value="${_csrf()}"><button>${_esc(s['approve']!)}</button></form>
<form method="post" action="/admin/pending/${u.slug}/reject" onsubmit="return confirm('${_esc(s['reject']!)}?')"><input type="hidden" name="csrf" value="${_csrf()}"><input type="hidden" name="confirm" value="1"><button class="danger">${_esc(s['reject']!)}</button></form></td></tr>''');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="4" class="muted">${_esc(s['noPending']!)}</td></tr>');
    return _page(lang, '''
<h2>${_esc(s['pending']!)} <span class="muted" style="font-size:12px">${list.length}</span></h2>
${_flash(lang)}
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['name']!)}</th><th>${_esc(s['phone']!)}</th><th>${_esc(s['created']!)}</th><th>${_esc(s['actions']!)}</th></tr></thead><tbody>$rows</tbody></table></div>
''');
  }

  String _userDetail(String lang, String slug) {
    final s = _strings(lang);
    final u = users.bySlug[slug];
    final space = _spaceFor(slug);
    if (u == null || space == null) return _page(lang, '<h1>404</h1>');
    final state = File('${space.dataDir}/state.json');
    var sessions = 0;
    var photos = 0;
    var routines = 0;
    if (state.existsSync()) {
      try {
        final m = jsonDecode(state.readAsStringSync());
        if (m is Map) {
          sessions = (m['sessions'] as List?)?.length ?? 0;
          photos = (m['shots'] as List?)?.length ?? 0;
          routines = (m['routines'] as List?)?.length ?? 0;
        }
      } catch (_) {}
    }
    final statusText = u.disabled ? s['disabled']! : (u.pending ? s['pending']! : s['active']!);
    return _page(lang, '''
<h2><a href="/admin/users">${_esc(s['users']!)}</a> / ${_esc(u.name)}</h2>
${_flash(lang)}
<div class="grid">
  <div class="card stat"><span class="muted">${_esc(s['phone']!)}</span><b style="font-size:16px">${_esc(u.phone)}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['created']!)}</span><b style="font-size:15px">${_esc(u.createdAt.toIso8601String().split('T').first)}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['last']!)}</span><b style="font-size:15px">${_esc(u.lastLogin.toIso8601String().split('T').first)}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['status']!)}</span><b style="font-size:16px">${_esc(statusText)}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['size']!)}</span><b>${_size(_dirSize(space.dataDir))}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['sessions']!)}</span><b>$sessions</b></div>
  <div class="card stat"><span class="muted">${_esc(s['routines']!)}</span><b>$routines</b></div>
  <div class="card stat"><span class="muted">${_esc(s['photos']!)}</span><b>$photos</b></div>
</div>
<div class="card inline">
  <form method="post" action="/admin/users/$slug/${u.disabled ? 'enable' : 'disable'}"><input type="hidden" name="csrf" value="${_csrf()}"><button class="ghost">${_esc(u.disabled ? s['enable']! : s['disable']!)}</button></form>
  ${u.pending ? '<form method="post" action="/admin/users/$slug/approve"><input type="hidden" name="csrf" value="${_csrf()}"><button>${_esc(s['approve']!)}</button></form>' : ''}
  <form method="post" action="/admin/users/$slug/logout"><input type="hidden" name="csrf" value="${_csrf()}"><button class="ghost">${_esc(s['logoutUser']!)}</button></form>
  <a class="btn ghost" href="/admin/backups?user=$slug">${_esc(s['backup']!)}</a>
  <form method="post" action="/admin/users/$slug/rename"><input type="hidden" name="csrf" value="${_csrf()}"><input type="text" name="name" value="${_esc(u.name)}" maxlength="40"><button class="ghost">${_esc(s['save']!)}</button></form>
</div>
<div class="card">
  <h3 style="margin-top:0">${_esc(s['danger']!)}</h3>
  <form method="post" action="/admin/users/$slug/delete" onsubmit="return this.querySelector('[name=confirm]').checked && confirm('${_esc(s['delete']!)}?')">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <label class="muted"><input type="checkbox" name="confirm" value="1"> ${_esc(s['confirmLabel']!)}</label>
    <button class="danger">${_esc(s['delete']!)}</button>
  </form>
</div>
''');
  }

  Future<String> _smsPage(String lang) async {
    final s = _strings(lang);
    num? credit;
    if (smsCredit != null && smsReady) {
      credit = await smsCredit!.credit();
    }
    final logs = smsLog.tail(30);
    final rows = StringBuffer();
    for (final m in logs) {
      rows.write('<tr><td class="muted">${_esc(m['ts']?.toString() ?? '')}</td><td>${_esc(m['phone']?.toString() ?? '')}</td>'
          '<td>${m['ok'] == true ? '✓' : '<span class="bad">✗</span>'}</td><td class="muted">${_esc(m['purpose']?.toString() ?? '')}</td>'
          '<td class="muted">${_esc(m['error']?.toString() ?? '')}</td></tr>');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="5" class="muted">${_esc(s['noSms']!)}</td></tr>');
    return _page(lang, '''
<h2>${_esc(s['sms']!)}</h2>
${_flash(lang)}
<div class="grid">
  <div class="card stat"><span class="muted">${_esc(s['smsStatus']!)}</span><b style="font-size:16px">${smsReady ? '✓' : '—'}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsCredit']!)}</span><b style="font-size:18px">${credit == null ? '—' : _esc(credit.toString())}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsToday']!)}</span><b>${smsLog.sentToday()}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsFailedToday']!)}</span><b>${smsLog.sentToday(ok: false)}</b></div>
</div>
<div class="card">
  <h3 style="margin-top:0">${_esc(s['smsTest']!)}</h3>
  <form method="post" action="/admin/sms/test" class="inline">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="text" name="phone" placeholder="09123456789">
    <button ${smsReady ? '' : 'disabled'}>${_esc(s['send']!)}</button>
    ${smsReady ? '' : '<span class="note">${_esc(s['smsMissing']!)}</span>'}
  </form>
</div>
<div class="card">
  <h3 style="margin-top:0">${_esc(s['smsTemplate']!)}</h3>
  <form method="post" action="/admin/sms/template" class="inline">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="text" name="smsTemplate" value="${_esc(settings.smsTemplate)}" style="min-width:320px">
    <button>${_esc(s['save']!)}</button>
    <span class="muted" style="font-size:12px">${_esc(s['codeHint']!)}</span>
  </form>
</div>
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['time']!)}</th><th>${_esc(s['phone']!)}</th><th>ok</th><th>${_esc(s['purpose']!)}</th><th>error</th></tr></thead><tbody>$rows</tbody></table></div>
''');
  }

  String _settingsPage(String lang) {
    final s = _strings(lang);
    return _page(lang, '''
<h2>${_esc(s['settings']!)}</h2>
${_flash(lang)}
<form method="post" action="/admin/settings">
<input type="hidden" name="csrf" value="${_csrf()}">
<div class="card">
  <h3 style="margin-top:0">${_esc(s['signup']!)}</h3>
  <label><input type="checkbox" name="signup" value="1" ${settings.signup ? 'checked' : ''}> ${_esc(s['openSignup']!)}</label><br>
  <label><input type="checkbox" name="approval" value="1" ${settings.approval ? 'checked' : ''}> ${_esc(s['approval']!)}</label><br>
  <label class="muted">${_esc(s['invite']!)} <input type="text" name="invite" value="${_esc(settings.invite)}" placeholder="${_esc(s['inviteHint']!)}"></label><br>
  <label class="muted">${_esc(s['prefixes']!)} <input type="text" name="prefixes" value="${_esc(settings.prefixes)}" placeholder="0912,0935"></label><br>
  <label class="muted">${_esc(s['maxUsers']!)} <input type="number" name="maxUsers" value="${settings.maxUsers}" min="1" style="width:100px"></label>
</div>
<div class="card">
  <h3 style="margin-top:0">${_esc(s['runtime']!)}</h3>
  <label><input type="checkbox" name="maintenance" value="1" ${settings.maintenance ? 'checked' : ''}> ${_esc(s['maintenance']!)}</label><br>
  <label class="muted">${_esc(s['announcement']!)}<br><input type="text" name="announcement" value="${_esc(settings.announcement)}" style="width:100%"></label>
</div>
<div class="card">
  <h3 style="margin-top:0">${_esc(s['backups']!)}</h3>
  <label class="muted">${_esc(s['keep']!)} <input type="number" name="backupKeep" value="${settings.backupKeep}" min="1" style="width:80px"></label>
</div>
<div class="card">
  <h3 style="margin-top:0">SMS</h3>
  <label class="muted">${_esc(s['smsTemplate']!)}<br><input type="text" name="smsTemplate" value="${_esc(settings.smsTemplate)}" style="width:100%"></label>
</div>
<button>${_esc(s['save']!)}</button>
</form>
''');
  }

  String _backupsPage(String lang) {
    final s = _strings(lang);
    final files = _backupDir.listSync().whereType<File>().where((f) => f.path.endsWith('.zip')).toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    final rows = StringBuffer();
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      rows.write('<tr><td>${_esc(name)}</td><td class="muted">${_size(f.lengthSync())}</td>'
          '<td class="muted">${_esc(f.statSync().modified.toIso8601String().split('.').first)}</td>'
          '<td><a href="/admin/backups/${Uri.encodeComponent(name)}">${_esc(s['download']!)}</a> '
          '<form method="post" action="/admin/backups/restore" style="display:inline" onsubmit="return confirm(\'${_esc(s['restoreConfirm']!)}?\')">'
          '<input type="hidden" name="csrf" value="${_csrf()}"><input type="hidden" name="backup" value="${_esc(name)}">'
          '<input type="hidden" name="confirm" value="RESTORE"><button class="danger">${_esc(s['restore']!)}</button></form></td></tr>');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="4" class="muted">${_esc(s['noBackups']!)}</td></tr>');
    return _page(lang, '''
<h2>${_esc(s['backups']!)}</h2>
${_flash(lang)}
<div class="card inline">
  <form method="post" action="/admin/backups/create"><input type="hidden" name="csrf" value="${_csrf()}"><button>${_esc(s['backupNow']!)}</button></form>
  <span class="muted" style="font-size:12px">${_esc(s['backupHint']!)}</span>
</div>
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['file']!)}</th><th>${_esc(s['size']!)}</th><th>${_esc(s['time']!)}</th><th>${_esc(s['actions']!)}</th></tr></thead><tbody>$rows</tbody></table></div>
''');
  }

  String _adminsPage(String lang) {
    final s = _strings(lang);
    final rows = StringBuffer();
    for (final a in admins.admins) {
      rows.write('<tr><td>${_esc(a.username)}</td><td>${_esc(a.name)}</td><td>${_esc(a.role)}</td>'
          '<td class="muted">${_esc(a.lastLogin?.toIso8601String().split('T').first ?? '—')}</td>'
          '<td>${a.disabled ? '<span class="bad">${_esc(s['disabled']!)}</span>' : _esc(s['active']!)}</td><td>');
      if (multiAdmin && a.id != _me!.id) {
        rows.write('<form method="post" action="/admin/admins/${a.id}/${a.disabled ? 'enable' : 'disable'}"><input type="hidden" name="csrf" value="${_csrf()}"><button class="ghost">${_esc(a.disabled ? s['enable']! : s['disable']!)}</button></form> ');
        rows.write('<form method="post" action="/admin/admins/${a.id}/remove" onsubmit="return confirm(\'${_esc(s['removeAdmin']!)}?\')"><input type="hidden" name="csrf" value="${_csrf()}"><button class="danger">${_esc(s['remove']!)}</button></form>');
      }
      rows.write('</td></tr>');
    }
    return _page(lang, '''
<h2>${_esc(s['admins']!)}</h2>
${_flash(lang)}
${multiAdmin ? '' : '<p class="note">${_esc(s['multiOff']!)}</p>'}
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['username']!)}</th><th>${_esc(s['name']!)}</th><th>${_esc(s['role']!)}</th><th>${_esc(s['last']!)}</th><th>${_esc(s['status']!)}</th><th>${_esc(s['actions']!)}</th></tr></thead><tbody>$rows</tbody></table></div>
${multiAdmin ? '''
<div class="card">
  <h3 style="margin-top:0">${_esc(s['addAdmin']!)}</h3>
  <form method="post" action="/admin/admins/add" class="inline">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="text" name="username" placeholder="${_esc(s['username']!)}" maxlength="24">
    <input type="text" name="name" placeholder="${_esc(s['name']!)}" maxlength="40">
    <input type="password" name="password" placeholder="${_esc(s['password']!)}" minlength="8">
    <select name="role"><option value="operator">operator</option><option value="viewer">viewer</option><option value="owner">owner</option></select>
    <button>${_esc(s['add']!)}</button>
  </form>
</div>''' : ''}
''');
  }

  String _auditPage(String lang, Map<String, String> q) {
    final s = _strings(lang);
    final page = int.tryParse(q['page'] ?? '') ?? 1;
    final action = q['action'] ?? '';
    final admin = q['admin'] ?? '';
    final total = audit.count(action: action, admin: admin);
    final pages = (total / 50).ceil().clamp(1, 10000);
    final current = page.clamp(1, pages);
    final list = audit.tail(current * 50, action: action, admin: admin).skip((current - 1) * 50).take(50).toList();
    return _page(lang, '''
<h2>${_esc(s['audit']!)} <span class="muted" style="font-size:12px">$total</span> <a class="muted" href="/admin/export/audit.csv" style="font-size:12px">CSV</a></h2>
<div class="card inline">
  <form method="get" action="/admin/audit" class="inline">
    <input type="text" name="action" value="${_esc(action)}" placeholder="action">
    <input type="text" name="admin" value="${_esc(admin)}" placeholder="admin">
    <button class="ghost">${_esc(s['filter']!)}</button>
  </form>
</div>
${_auditTable(lang, list)}
${_pager('/admin/audit?action=${Uri.encodeQueryComponent(action)}&admin=${Uri.encodeQueryComponent(admin)}', current, pages)}
''');
  }

  String _auditTable(String lang, List<Map<String, dynamic>> rows) {
    final s = _strings(lang);
    final body = StringBuffer();
    for (final m in rows) {
      body.write('<tr><td class="muted">${_esc(m['ts']?.toString() ?? '')}</td><td>${_esc(m['admin']?.toString() ?? '')}</td>'
          '<td>${_esc(m['action']?.toString() ?? '')}</td><td>${_esc(m['target']?.toString() ?? '')}</td>'
          '<td class="muted">${_esc(m['ip']?.toString() ?? '')}</td></tr>');
    }
    if (body.isEmpty) body.write('<tr><td colspan="5" class="muted">${_esc(s['noAudit']!)}</td></tr>');
    return '<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['time']!)}</th><th>admin</th><th>action</th><th>target</th><th>ip</th></tr></thead><tbody>$body</tbody></table></div>';
  }

  String _pager(String base, int current, int pages) {
    if (pages <= 1) return '';
    final prev = current > 1 ? '<a href="$base&page=${current - 1}">‹</a>' : '';
    final next = current < pages ? '<a href="$base&page=${current + 1}">›</a>' : '';
    return '<div class="card inline">$prev <span class="muted">$current / $pages</span> $next</div>';
  }

  String _flash(String lang) {
    final ok = _query['ok'];
    final err = _query['err'];
    if (ok != null) return '<p class="note">${_esc(_t(lang, ok))}</p>';
    if (err != null) return '<p class="bad">${_esc(_t(lang, err))}</p>';
    return '';
  }

  void _redirect(HttpResponse res, String to, {String? ok, String? err}) {
    final params = <String>[];
    if (ok != null) params.add('ok=$ok');
    if (err != null) params.add('err=$err');
    final uri = params.isEmpty ? to : '$to${to.contains('?') ? '&' : '?'}${params.join('&')}';
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, uri);
  }

  void _forbidden(HttpResponse res, String lang, {bool csrf = false}) {
    res.statusCode = HttpStatus.forbidden;
    _html(res, _page(lang, '<p class="bad">${_esc(csrf ? _t(lang, 'csrf') : _t(lang, 'denied'))}</p>'));
  }

  Future<void> housekeeping() async {
    await activity.flush();
    try {
      final today = ActivityLog.dayOf(DateTime.now());
      final hasToday = _backupDir
          .listSync()
          .whereType<File>()
          .any((f) => ActivityLog.dayOf(f.statSync().modified) == today && f.path.endsWith('.zip'));
      if (DateTime.now().hour >= 3 && !hasToday) {
        await createBackup();
      }
    } catch (e) {
      stderr.writeln('[admin] housekeeping: $e');
    }
  }

  void _html(HttpResponse res, String html) {
    res.headers.contentType = ContentType.html;
    res.write(html);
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

  static String _mask(String phone) =>
      phone.length < 8 ? '***' : '${phone.substring(0, 4)}***${phone.substring(phone.length - 4)}';

  Space? _spaceFor(String? slug) {
    for (final s in spaces) {
      if (s.person?.name == slug) return s;
    }
    return null;
  }

  Future<Map<String, String>> _form(HttpRequest req) async {
    final builder = BytesBuilder();
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > 64 * 1024) return const {};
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

  bool _csrfOk(Map<String, String> form) => _same(form['csrf'] ?? '', _csrf());

  // ---------------------------------------------------------------- copy

  Map<String, String> _strings(String lang) => lang == 'fa'
      ? const {
          'title': 'مدیریت Gym+',
          'signin': 'ورود مدیر',
          'username': 'نام کاربری',
          'password': 'رمز',
          'wrong': 'نام کاربری یا رمز درست نیست.',
          'wait': 'تلاش زیاد؛ چند دقیقه بعد دوباره امتحان کن.',
          'csrf': 'درخواست معتبر نیست. صفحه را دوباره باز کن.',
          'denied': 'اجازهٔ این کار را نداری.',
          'dashboard': 'داشبورد',
          'users': 'کاربران',
          'pending': 'در انتظار تأیید',
          'sms': 'پیامک',
          'backups': 'بکاپ',
          'audit': 'لاگ',
          'settings': 'تنظیمات',
          'admins': 'ادمین‌ها',
          'logout': 'خروج',
          'version': 'نسخه',
          'uptime': 'مدت اجرا',
          'disk': 'حجم داده',
          'active7': 'فعال ۷ روز',
          'disabledCount': 'غیرفعال',
          'smsToday': 'پیامک امروز',
          'smsFailed': 'پیامک ناموفق',
          'smsFailedToday': 'ناموفق امروز',
          'signups30': 'ثبت‌نام ۳۰ روز',
          'active30': 'کاربر فعال ۳۰ روز',
          'quick': 'دسترسی سریع',
          'search': 'جست‌وجو (نام/شماره/slug)',
          'searchBtn': 'جست‌وجو',
          'all': 'همه',
          'active': 'فعال',
          'disabled': 'غیرفعال',
          'name': 'نام',
          'phone': 'موبایل',
          'created': 'تاریخ ثبت',
          'last': 'آخرین ورود',
          'size': 'حجم',
          'status': 'وضعیت',
          'actions': 'عملیات',
          'apply': 'اعمال',
          'bulkHint': 'روی تیک‌ها اعمال می‌شود',
          'approve': 'تأیید',
          'reject': 'رد',
          'noUsers': 'کاربری پیدا نشد.',
          'noPending': 'صف تأیید خالی است.',
          'sessions': 'جلسات',
          'routines': 'روتین‌ها',
          'photos': 'عکس‌ها',
          'danger': 'محدودهٔ خطر',
          'confirmLabel': 'همهٔ داده‌های این کاربر حذف شود',
          'delete': 'حذف',
          'save': 'ذخیره',
          'backup': 'بکاپ',
          'logoutUser': 'خروج اجباری',
          'disable': 'غیرفعال',
          'enable': 'فعال',
          'smsStatus': 'وضعیت پیامک',
          'smsCredit': 'اعتبار',
          'smsTest': 'ارسال تست',
          'send': 'ارسال',
          'smsTemplate': 'قالب پیام',
          'codeHint': 'کد با {code} جایگزین می‌شود',
          'time': 'زمان',
          'purpose': 'کاربرد',
          'noSms': 'هنوز پیامکی ارسال نشده.',
          'smsMissing': 'پیامک تنظیم نشده است.',
          'signup': 'ثبت‌نام',
          'openSignup': 'ثبت‌نام باز باشد',
          'approval': 'ثبت‌نام‌ها دستی تأیید شوند',
          'invite': 'کد دعوت (اختیاری)',
          'inviteHint': 'خالی = بدون کد',
          'prefixes': 'پیش‌شماره‌های مجاز',
          'maxUsers': 'سقف کاربران',
          'runtime': 'رفتار سرور',
          'maintenance': 'حالت تعمیر (بستن موقت اپ)',
          'announcement': 'پیام سراسری (روی صفحهٔ ورود)',
          'keep': 'تعداد بکاپ نگهداری',
          'download': 'دانلود',
          'restore': 'بازیابی',
          'restoreConfirm': 'بازیابی و ری‌استارت سرور',
          'noBackups': 'بکاپی نیست.',
          'backupNow': 'بکاپ الان',
          'backupHint': 'بکاپ خودکار روزانه ~ساعت ۳ بامداد',
          'file': 'فایل',
          'role': 'نقش',
          'addAdmin': 'افزودن ادمین',
          'add': 'افزودن',
          'remove': 'حذف',
          'removeAdmin': 'حذف ادمین',
          'multiOff': 'پنل چندادمینه خاموش است (GYMMANE_ADMIN_MULTI).',
          'filter': 'فیلتر',
          'noAudit': 'چیزی ثبت نشده.',
          'saved': 'ذخیره شد.',
          'done': 'انجام شد.',
          'sent': 'ارسال شد.',
          'failed': 'انجام نشد.',
          'deleted': 'حذف شد.',
          'rejected': 'رد شد.',
          'added': 'اضافه شد.',
          'backed': 'بکاپ ساخته شد.',
          'confirm': 'تأیید لازم است.',
          'invalid': 'فایل معتبر نیست.',
          'missing': 'پیدا نشد.',
          'input': 'ورودی معتبر نیست.',
          'exists': 'تکراری است.',
          'self': 'روی خودت ممکن نیست.',
          'empty': 'چیزی انتخاب نشده.',
          'unknown': 'عملیات ناشناخته.',
          'template': 'قالب باید {code} داشته باشد.',
          'advice': 'این پنل فقط با HTTPS استفاده شود.',
        }
      : const {
          'title': 'Gym+ admin',
          'signin': 'Admin sign in',
          'username': 'Username',
          'password': 'Password',
          'wrong': 'Wrong username or password.',
          'wait': 'Too many tries; wait a few minutes.',
          'csrf': 'Invalid request. Reload.',
          'denied': 'You cannot do that.',
          'dashboard': 'Dashboard',
          'users': 'Users',
          'pending': 'Pending',
          'sms': 'SMS',
          'backups': 'Backups',
          'audit': 'Audit',
          'settings': 'Settings',
          'admins': 'Admins',
          'logout': 'Sign out',
          'version': 'Version',
          'uptime': 'Uptime',
          'disk': 'Data size',
          'active7': 'Active 7 days',
          'disabledCount': 'Disabled',
          'smsToday': 'SMS today',
          'smsFailed': 'SMS failed',
          'smsFailedToday': 'Failed today',
          'signups30': 'Sign-ups, 30 days',
          'active30': 'Active users, 30 days',
          'quick': 'Quick links',
          'search': 'Search name/phone/slug',
          'searchBtn': 'Search',
          'all': 'All',
          'active': 'Active',
          'disabled': 'Disabled',
          'name': 'Name',
          'phone': 'Phone',
          'created': 'Created',
          'last': 'Last login',
          'size': 'Size',
          'status': 'Status',
          'actions': 'Actions',
          'apply': 'Apply',
          'bulkHint': 'Applies to ticked rows',
          'approve': 'Approve',
          'reject': 'Reject',
          'noUsers': 'No user found.',
          'noPending': 'The queue is empty.',
          'sessions': 'Sessions',
          'routines': 'Routines',
          'photos': 'Photos',
          'danger': 'Danger zone',
          'confirmLabel': 'Delete all data of this user',
          'delete': 'Delete',
          'save': 'Save',
          'backup': 'Backup',
          'logoutUser': 'Force sign out',
          'disable': 'Disable',
          'enable': 'Enable',
          'smsStatus': 'SMS status',
          'smsCredit': 'Credit',
          'smsTest': 'Send a test',
          'send': 'Send',
          'smsTemplate': 'Message template',
          'codeHint': '{code} is replaced by the code',
          'time': 'Time',
          'purpose': 'Purpose',
          'noSms': 'No SMS yet.',
          'smsMissing': 'SMS is not configured.',
          'signup': 'Sign-up',
          'openSignup': 'Sign-up open',
          'approval': 'Sign-ups need approval',
          'invite': 'Invite code (optional)',
          'inviteHint': 'empty = none',
          'prefixes': 'Allowed prefixes',
          'maxUsers': 'Max users',
          'runtime': 'Server behaviour',
          'maintenance': 'Maintenance mode (app off)',
          'announcement': 'Global announcement (login page)',
          'keep': 'Backups to keep',
          'download': 'Download',
          'restore': 'Restore',
          'restoreConfirm': 'Restore and restart the server',
          'noBackups': 'No backup yet.',
          'backupNow': 'Back up now',
          'backupHint': 'A daily backup is made around 03:00',
          'file': 'File',
          'role': 'Role',
          'addAdmin': 'Add an admin',
          'add': 'Add',
          'remove': 'Remove',
          'removeAdmin': 'Remove admin',
          'multiOff': 'Multi-admin is off (GYMMANE_ADMIN_MULTI).',
          'filter': 'Filter',
          'noAudit': 'Nothing yet.',
          'saved': 'Saved.',
          'done': 'Done.',
          'sent': 'Sent.',
          'failed': 'Failed.',
          'deleted': 'Deleted.',
          'rejected': 'Rejected.',
          'added': 'Added.',
          'backed': 'Backup created.',
          'confirm': 'Confirmation required.',
          'invalid': 'Not a valid backup.',
          'missing': 'Not found.',
          'input': 'Invalid input.',
          'exists': 'Already exists.',
          'self': 'Not on yourself.',
          'empty': 'Nothing selected.',
          'unknown': 'Unknown action.',
          'template': 'The template needs {code}.',
          'advice': 'Use this panel over HTTPS only.',
        };

  String _t(String lang, String key) => _strings(lang)[key] ?? key;

  String _page(String lang, String body) {
    final s = _strings(lang);
    final rtl = lang == 'fa';
    final q = <String>[];
    if (_owner) {
      q.add('<a href="/admin/admins">${_esc(s['admins']!)}</a>');
    }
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
header{display:flex;flex-wrap:wrap;align-items:center;gap:14px;padding:16px 22px;border-bottom:1px solid #24211E}
header h1{font-size:18px;margin:0;font-weight:800}
header nav{display:flex;flex-wrap:wrap;gap:12px;margin-inline-start:auto;align-items:center;font-size:14px}
a{color:#D9A184;text-decoration:none}
a:hover{text-decoration:underline}
main{max-width:1080px;margin:0 auto;padding:24px 18px 70px}
h2{font-size:16px;margin:26px 0 10px;display:flex;gap:10px;align-items:baseline}
h3{font-size:14px;margin:0 0 8px}
.card{background:#141312;border:1px solid #24211E;border-radius:16px;padding:16px;margin:10px 0}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(140px,1fr));gap:10px}
.stat b{display:block;font-size:21px;margin-top:4px}
.muted{color:#8C857F}
table{width:100%;border-collapse:collapse;font-size:13.5px}
th,td{text-align:start;padding:9px 8px;border-bottom:1px solid #24211E;vertical-align:middle}
th{color:#8C857F;font-weight:600;font-size:12px}
tr:last-child td{border-bottom:0}
form{display:inline-flex;gap:6px;align-items:center;margin:0;flex-wrap:wrap}
input[type=password],input[type=text],input[type=number],select{height:38px;padding:0 11px;border-radius:10px;border:1px solid #33302C;background:#0F0E0D;color:#F2EEE9;font:inherit}
button,.btn{height:34px;padding:0 13px;border:0;border-radius:9px;background:#F2EEE9;color:#0A0A0A;font:inherit;font-weight:700;cursor:pointer;display:inline-flex;align-items:center}
button.ghost,.btn.ghost{background:#241F1C;color:#F2EEE9}
button.danger{background:#3A1F1B;color:#FFB3A7}
button:active{transform:scale(.98)}
.bad{color:#FFB3A7}
.note{color:#D9A184;font-size:13px}
.inline{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
label{display:inline-flex;gap:6px;align-items:center;margin:4px 10px 4px 0}
</style>
</head>
<body>
<header>
  <h1>${_esc(s['title']!)}</h1>
  <nav>
    <a href="/admin">${_esc(s['dashboard']!)}</a>
    <a href="/admin/users">${_esc(s['users']!)}</a>
    <a href="/admin/pending">${_esc(s['pending']!)}</a>
    <a href="/admin/sms">${_esc(s['sms']!)}</a>
    <a href="/admin/backups">${_esc(s['backups']!)}</a>
    <a href="/admin/audit">${_esc(s['audit']!)}</a>
    <a href="/admin/settings">${_esc(s['settings']!)}</a>
    ${q.join()}
    <a href="/admin/logout">${_esc(s['logout']!)}</a>
  </nav>
</header>
<main>$body</main>
</body>
</html>''';
  }

  String _loginPage(String lang, String? error) {
    final s = _strings(lang);
    return '''<!DOCTYPE html>
<html lang="$lang"${lang == 'fa' ? ' dir="rtl"' : ''}>
<head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<title>${_esc(s['title']!)}</title>
<style>
body{margin:0;background:#0A0A0A;color:#F2EEE9;font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;display:grid;place-items:center;min-height:100vh}
.card{background:#141312;border:1px solid #24211E;border-radius:16px;padding:22px;width:min(380px,92vw)}
h1{font-size:18px;margin:0 0 14px}
input{width:100%;height:42px;margin:6px 0;padding:0 12px;border-radius:10px;border:1px solid #33302C;background:#0F0E0D;color:#F2EEE9;font:inherit}
button{width:100%;height:42px;margin-top:8px;border:0;border-radius:10px;background:#F2EEE9;color:#0A0A0A;font:inherit;font-weight:800;cursor:pointer}
.bad{color:#FFB3A7;font-size:13px}
.muted{color:#8C857F;font-size:12px}
</style></head>
<body><div class="card">
<h1>${_esc(s['signin']!)}</h1>
${error == null ? '' : '<p class="bad">${_esc(error)}</p>'}
<form method="post" action="/admin/login">
<input type="hidden" name="csrf" value="${_csrf()}">
<input type="text" name="username" value="admin" placeholder="${_esc(s['username']!)}" autocomplete="username" required autofocus>
<input type="password" name="password" placeholder="${_esc(s['password']!)}" autocomplete="current-password" required>
<button type="submit">${_esc(s['signin']!)}</button>
</form>
<p class="muted">${_esc(s['advice']!)}</p>
</div></body></html>''';
  }
}

String _esc(String s) => const HtmlEscape().convert(s);
