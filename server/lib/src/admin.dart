import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'admin_store.dart';
import 'config.dart';
import 'server.dart';
import 'signup.dart';
import 'social.dart';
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
    required this.social,
    required this.smsStore,
    required this.smsFactory,
    required this.smsReady,
    required this.onSmsChanged,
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
  final SocialStore social;
  final SmsStore smsStore;
  final SmsTransport Function(SmsConfig) smsFactory;
  final bool Function() smsReady;
  final Future<void> Function() onSmsChanged;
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
  AdminNotifications? _notifs;
  AdminUser? _me;
  AdminSession? _session;
  String? _token;
  Map<String, String> _query = const {};
  String _lang = 'en';
  String _path = '/admin';
  String _theme = 'light';
  bool _collapsed = false;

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
    _notifs = AdminNotifications(File('${config.dataDir}/admin/notifications.json'));
    await _notifs!.load();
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
    _lang = lang;
    _path = path;
    _query = req.uri.queryParameters;
    _theme = _cookieValue(req, 'gymmane-admin-theme') == 'dark' ? 'dark' : 'light';
    _collapsed = _cookieValue(req, 'gymmane-admin-nav') == 'collapsed';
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
    if (path.startsWith('/admin/theme/') && req.method == 'GET') {
      final value = path.substring('/admin/theme/'.length) == 'dark' ? 'dark' : 'light';
      _pref(req, 'gymmane-admin-theme', value);
      return _back(req, res);
    }
    if (path.startsWith('/admin/nav/') && req.method == 'GET') {
      final value = path.substring('/admin/nav/'.length) == 'collapsed' ? 'collapsed' : 'open';
      _pref(req, 'gymmane-admin-nav', value);
      return _back(req, res);
    }
    if (path == '/admin/admins/me/password' && req.method == 'POST') return _selfPassword(req, res, lang);
    if (path == '/admin/admins/me/logout-all' && req.method == 'POST') return _selfLogoutAll(req, res, lang);
    if (path == '/admin/logout') {
      await sessions.remove(_token!);
      _setCookie(req, '', 0);
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/admin');
      return;
    }
    if (path == '/admin' && req.method == 'GET') return _html(res, _dashboard(lang, q));
    if (path == '/admin/notifications' && req.method == 'GET') return _html(res, _notificationsPage(lang));
    if (path == '/admin/social' && req.method == 'GET') return _html(res, _socialPage(lang));
    final socialDelete = RegExp(r'^/admin/social/([a-f0-9]+)/delete$').firstMatch(path);
    if (socialDelete != null && req.method == 'POST') return _socialDelete(req, res, lang, socialDelete.group(1)!);
    if (path == '/admin/notifications/dismiss' && req.method == 'POST') return _dismissNotice(req, res, lang);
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
    if (path == '/admin/sms' && req.method == 'GET') return _html(res, await _smsPage(lang, q));
    if (path == '/admin/sms/test' && req.method == 'POST') return _smsTest(req, res, lang);
    if (path == '/admin/sms/connect' && req.method == 'POST') return _smsConnect(req, res, lang);
    if (path == '/admin/sms/delivery' && req.method == 'GET') return _smsDelivery(req, res, lang, q);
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
    settings.social = form['social'] == '1';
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
    final cfg = smsStore.config;
    if (cfg == null || !smsReady()) return _redirect(res, '/admin/sms', err: 'smsMissing');
    final sender = smsFactory(cfg);
    final message = 'Gym+ admin test · ${DateTime.now().toIso8601String()}';
    final SmsResult result;
    if (sender is MelliPayamakSms && cfg.patternMode) {
      result = await sender.sendPattern(phone, '123456');
    } else if (sender is MelliPayamakSms) {
      result = await sender.sendTest(phone, message);
    } else {
      result = await sender.send(phone, message);
    }
    smsLog.add(phone, result.ok, result.error,
        purpose: cfg.patternMode ? 'admin test (pattern)' : 'admin test', recId: result.value);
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

  Future<void> _smsConnect(HttpRequest req, HttpResponse res, String lang) async {
    if (!_owner) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final username = (form['username'] ?? '').trim();
    final from = (form['from'] ?? '').trim();
    final endpoint = (form['endpoint'] ?? '').trim();
    final patternId = (form['patternId'] ?? '').trim();
    final password = form['password'] ?? '';
    if (username.isEmpty || from.isEmpty) return _redirect(res, '/admin/sms', err: 'input');
    if (password.trim().isEmpty && !smsStore.panelConfigured) {
      return _redirect(res, '/admin/sms', err: 'smsPassword');
    }
    await smsStore.save(
        username: username, from: from, endpoint: endpoint, password: password, patternId: patternId);
    await onSmsChanged();
    audit.add(admin: _me!.username, action: 'sms connect', target: username, ip: ipOf(req));
    _redirect(res, '/admin/sms', ok: 'saved');
  }

  Future<void> _smsDelivery(HttpRequest req, HttpResponse res, String lang, Map<String, String> q) async {
    final s = _strings(lang);
    final recId = (q['recId'] ?? '').trim();
    final cfg = smsStore.config;
    if (recId.isEmpty || cfg == null || !cfg.configured) return _redirect(res, '/admin/sms', err: 'missing');
    final result = await MelliPayamakSms(cfg).delivery(recId);
    final text = result.ok
        ? '${s['deliveryStatus']!}: ${_deliveryText(result.status, lang)}'
        : '${s['probeFail']!}: ${_smsErrorText(result.error ?? '', lang)}';
    return _html(
        res,
        _page(lang, '''
<h2>${_esc(s['delivery']!)}</h2>
<div class="card">
  <p class="muted" style="margin-top:0">${_esc(s['recId']!)}: <b>${_esc(recId)}</b></p>
  <p class="${result.ok ? '' : 'bad'}">${_esc(text)}</p>
  <a class="btn ghost" href="/admin/sms">${_esc(s['back']!)}</a>
</div>
'''));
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

  Future<void> _selfPassword(HttpRequest req, HttpResponse res, String lang) async {
    final me = _me!;
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    if (!AdminStore.verify(form['current'] ?? '', me.salt, me.hash)) {
      return _redirect(res, '/admin/admins', err: 'wrongCurrent');
    }
    final next = form['password'] ?? '';
    if (next.length < 8) return _redirect(res, '/admin/admins', err: 'input');
    await admins.setPassword(me, next);
    await sessions.removeOthers(me.id, _token);
    audit.add(admin: me.username, action: 'password change', ip: ipOf(req));
    _redirect(res, '/admin/admins', ok: 'saved');
  }

  Future<void> _selfLogoutAll(HttpRequest req, HttpResponse res, String lang) async {
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    await sessions.removeOthers(_me!.id, _token);
    audit.add(admin: _me!.username, action: 'logout other sessions', ip: ipOf(req));
    _redirect(res, '/admin/admins', ok: 'done');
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

  String _noticeKey() =>
      sha256.convert(utf8.encode(settings.announcement.trim())).toString().substring(0, 16);

  bool _announcementUnread() {
    final text = settings.announcement.trim();
    if (text.isEmpty) return false;
    final me = _me;
    if (me == null) return false;
    return !(_notifs?.isRead(me.id, _noticeKey()) ?? false);
  }

  int _badgeCount() {
    var count = users.all.where((u) => u.pending).length;
    if (_announcementUnread()) count++;
    if (settings.maintenance) count++;
    return count;
  }

  String _announcementAlert(String lang) {
    if (!_announcementUnread()) return '';
    return '<div class="alert ok inline"><b>${_esc(_t(lang, 'announcement'))}:</b> '
        '<span>${_esc(settings.announcement)}</span>'
        '<a href="/admin/notifications" style="margin-inline-start:auto">${_esc(_t(lang, 'notifications'))}</a></div>';
  }

  String _notificationsPage(String lang) {
    final s = _strings(lang);
    final items = StringBuffer();
    if (_announcementUnread()) {
      items.write('''<div class="card">
  <div class="card-head"><h3>${_esc(s['announcement']!)}</h3><span class="badge warn">${_esc(s['new']!)}</span></div>
  <p style="margin:0 0 10px">${_esc(settings.announcement)}</p>
  <form method="post" action="/admin/notifications/dismiss">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="hidden" name="key" value="${_noticeKey()}">
    <button class="ghost">${_esc(s['markRead']!)}</button>
  </form>
</div>''');
    }
    final pending = users.all.where((u) => u.pending).length;
    if (pending > 0) {
      items.write('''<div class="card inline"><span class="kpi-ico amber" style="width:36px;height:36px">${_icon('clock')}</span>
  <div><b>${_n(pending)} ${_esc(s['pendingItem']!)}</b><div class="muted" style="font-size:12px">${_esc(s['pendingHint']!)}</div></div>
  <a class="btn ghost" style="margin-inline-start:auto" href="/admin/pending">${_esc(s['viewAll']!)}</a></div>''');
    }
    final failed = smsLog.sentToday(ok: false);
    if (failed > 0) {
      items.write('''<div class="card inline"><span class="kpi-ico" style="width:36px;height:36px;background:#FDECEC;color:#EF4444">${_icon('message')}</span>
  <div><b>${_n(failed)} ${_esc(s['smsFailedItem']!)}</b><div class="muted" style="font-size:12px">${_esc(s['smsFailedToday']!)}</div></div>
  <a class="btn ghost" style="margin-inline-start:auto" href="/admin/sms">${_esc(s['viewAll']!)}</a></div>''');
    }
    final last = _latestBackup();
    final stale = last == null || DateTime.now().difference(last.lastModifiedSync()).inHours >= 24;
    if (stale) {
      items.write('''<div class="card inline"><span class="kpi-ico" style="width:36px;height:36px;background:#FFF6E6;color:#F59E0B">${_icon('database')}</span>
  <div><b>${_esc(s['backupItem']!)}</b><div class="muted" style="font-size:12px">${last == null ? _esc(s['never']!) : _esc(s['hoursAgo']!.replaceAll('{n}', _n(DateTime.now().difference(last.lastModifiedSync()).inHours)))}</div></div>
  <a class="btn ghost" style="margin-inline-start:auto" href="/admin/backups">${_esc(s['viewAll']!)}</a></div>''');
    }
    if (settings.maintenance) {
      items.write('''<div class="card inline"><span class="kpi-ico" style="width:36px;height:36px;background:#FDECEC;color:#EF4444">${_icon('settings')}</span>
  <div><b>${_esc(s['maintenanceItem']!)}</b></div>
  <a class="btn ghost" style="margin-inline-start:auto" href="/admin/settings">${_esc(s['settings']!)}</a></div>''');
    }
    return _page(lang, '''
<h2>${_esc(s['notifications']!)}</h2>
${items.isEmpty ? '<div class="card empty">${_esc(s['noNotifications']!)}</div>' : items}
''');
  }

  Future<void> _dismissNotice(HttpRequest req, HttpResponse res, String lang) async {
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final key = (form['key'] ?? '').trim();
    if (key.isEmpty) return _redirect(res, '/admin/notifications', err: 'missing');
    await _notifs?.mark(_me!.id, key);
    audit.add(admin: _me!.username, action: 'notice read', target: key, ip: ipOf(req));
    _redirect(res, '/admin/notifications', ok: 'saved');
  }

  File? _latestBackup() {
    final files = _backupDir.listSync().whereType<File>().where((f) => f.path.endsWith('.zip')).toList();
    if (files.isEmpty) return null;
    files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return files.first;
  }

  String _dashboard(String lang, Map<String, String> q) {
    final s = _strings(lang);
    final list = users.all;
    final pending = list.where((u) => u.pending).length;
    final disabled = list.where((u) => u.disabled).length;
    final active7 = <String>{};
    for (var i = 0; i < 7; i++) {
      active7.addAll(activity.usersByDay[ActivityLog.dayOf(DateTime.now().subtract(Duration(days: i)))] ?? const {});
    }
    final signups = <int>[];
    final actives = <int>[];
    for (var i = 29; i >= 0; i--) {
      final d = DateTime.now().subtract(Duration(days: i));
      signups.add(list.where((u) => ActivityLog.dayOf(u.createdAt) == ActivityLog.dayOf(d)).length);
      actives.add(activity.activeOn(d));
    }
    final uptime = DateTime.now().difference(startedAt);
    final failed = smsLog.sentToday(ok: false);
    final sent = smsLog.sentToday();
    final maxSign = signups.fold<int>(1, (a, b) => a > b ? a : b);
    final maxActive = actives.fold<int>(1, (a, b) => a > b ? a : b);
    final bars = signups.map((v) {
      final h = maxSign == 0 ? 0.0 : v / maxSign * 100;
      return '<span style="height:${h.clamp(0, 100).toStringAsFixed(1)}%"></span>';
    }).join();
    final points = <String>[];
    for (var i = 0; i < actives.length; i++) {
      final x = i / (actives.length - 1) * 100;
      final y = 100 - (maxActive == 0 ? 0 : actives[i] / maxActive * 100);
      points.add('${x.toStringAsFixed(1)},${y.toStringAsFixed(1)}');
    }
    final recent = audit.tail(6);
    final rows = recent.map((m) {
      final ts = (m['ts']?.toString() ?? '').replaceAll('T', ' ');
      return '<div class="row"><span class="who">${_esc(m['admin']?.toString() ?? '')}</span>'
          '<span class="muted">${_esc(m['action']?.toString() ?? '')}</span>'
          '<span class="muted">${_esc(m['target']?.toString() ?? '')}</span>'
          '<span class="when">${_esc(ts.length > 16 ? ts.substring(0, 16) : ts)}</span></div>';
    }).join();
    return _page(lang, '''
${_announcementAlert(lang)}
<section class="banner">
  <div style="flex:1">
    <h2>${_esc(s['welcome']!)}</h2>
    <p>${_esc(s['welcomeText']!)}</p>
    <div class="chips">
      <span class="chip">${_esc(s['usersTotal']!)}: ${_n(list.length)}</span>
      <span class="chip">${_esc(s['active7']!)}: ${_n(active7.length)}</span>
      <span class="chip">${_esc(s['pending']!)}: ${_n(pending)}</span>
      <span class="chip">${_esc(s['disabledCount']!)}: ${_n(disabled)}</span>
      <span class="chip">${_esc(s['smsToday']!)}: ${_n(sent)}</span>
      <span class="chip">${_esc(s['version']!)}: $version</span>
    </div>
  </div>
  <img class="art" src="/icons/Icon-192.png" alt="">
</section>
<div class="kpis">
  <div class="kpi"><div class="kpi-ico">${_icon('users')}</div><div><small>${_esc(s['usersTotal']!)}</small><b>${_n(list.length)}</b></div></div>
  <div class="kpi"><div class="kpi-ico green">${_icon('grid')}</div><div><small>${_esc(s['active7']!)}</small><b>${_n(active7.length)}</b></div></div>
  <div class="kpi"><div class="kpi-ico amber">${_icon('clock')}</div><div><small>${_esc(s['pending']!)}</small><b>${_n(pending)}</b></div></div>
  <div class="kpi"><div class="kpi-ico">${_icon('message')}</div><div><small>${_esc(s['smsToday']!)}</small><b>${_n(sent)}</b></div></div>
</div>
<div class="charts">
  <div class="card">
    <div class="card-head"><h3>${_esc(s['signups30']!)}</h3><span class="muted">${_esc(s['max']!)} ${_n(maxSign)}</span></div>
    <div class="chart-bars">$bars</div>
  </div>
  <div class="card">
    <div class="card-head"><h3>${_esc(s['active30']!)}</h3><span class="muted">${_esc(s['max']!)} ${_n(maxActive)}</span></div>
    <svg class="spark" viewBox="0 0 100 100" preserveAspectRatio="none">
      <polyline points="${points.join(' ')}" fill="none" stroke="#22C55E" stroke-width="2" vector-effect="non-scaling-stroke" stroke-linejoin="round"/>
    </svg>
  </div>
</div>
<div class="charts three">
  <div class="card"><small class="muted">${_esc(s['disk']!)}</small><b style="display:block;font-size:20px">${_size(_dirSize(config.dataDir))}</b></div>
  <div class="card"><small class="muted">${_esc(s['uptime']!)}</small><b style="display:block;font-size:20px">${_n(uptime.inDays)}d ${_n(uptime.inHours.remainder(24))}h</b></div>
  <div class="card"><small class="muted">${_esc(s['smsFailedToday']!)}</small><b style="display:block;font-size:20px;color:${failed > 0 ? '#EF4444' : 'inherit'}">${_n(failed)}</b></div>
</div>
<div class="card">
  <div class="card-head"><h3>${_esc(s['recent']!)}</h3><a href="/admin/audit">${_esc(s['viewAll']!)}</a></div>
  <div class="audit-list">${rows.isEmpty ? '<div class="empty">${_esc(s['noAudit']!)}</div>' : rows}</div>
</div>
<div class="card quick">
  <a class="btn ghost" href="/admin/users">${_esc(s['users']!)}</a>
  <a class="btn ghost" href="/admin/pending">${_esc(s['pending']!)}</a>
  <a class="btn ghost" href="/admin/sms">${_esc(s['sms']!)}</a>
  <a class="btn ghost" href="/admin/backups">${_esc(s['backups']!)}</a>
</div>
''');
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
      final badgeClass = u.disabled ? 'off' : (u.pending ? 'warn' : 'ok');
      rows.write('''<tr>
<td><input type="checkbox" name="slugs" value="${u.slug}" form="bulkform"></td>
<td><a href="/admin/users/${u.slug}">${_esc(u.name)}</a></td>
<td class="muted">${_esc(_mask(u.phone))}</td>
<td class="muted">${_esc(u.slug)}</td>
<td class="muted">${_esc(u.createdAt.toIso8601String().split('T').first)}<br>${_esc(u.lastLogin.toIso8601String().split('T').first)}</td>
<td>${space == null ? '—' : _size(_dirSize(space.dataDir))}</td>
<td><span class="badge $badgeClass">${_esc(statusText)}</span></td>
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
  <div class="card stat"><span class="muted">${_esc(s['status']!)}</span><b style="font-size:16px"><span class="badge ${u.disabled ? 'off' : (u.pending ? 'warn' : 'ok')}">${_esc(statusText)}</span></b></div>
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

  String _smsErrorText(String error, String lang) {
    if (lang != 'fa') return error;
    return switch (error.trim()) {
      '-110' => 'پنل شما APIKey می‌خواهد؛ در فیلد رمز، APIKey را بگذار.',
      '-109' => 'IP سرور در پنل ملی پیامک مجاز نیست.',
      '-108' => 'IP سرور مسدود شده است؛ با پشتیبانی تماس بگیر.',
      '-10' => 'لینک در متن پیامک مجاز نیست.',
      '-7' => 'خط فرستنده مشکل دارد.',
      '-6' => 'خطای داخلی سرویس.',
      '-5' => 'متن یا متغیرهای پترن درست نیست.',
      '0' => 'نام کاربری یا APIKey اشتباه است.',
      '2' => 'اعتبار کافی نیست.',
      '3' => 'محدودیت ارسال روزانه.',
      '4' => 'حجم درخواست زیاد است.',
      '5' => 'سرشمارهٔ فرستنده معتبر نیست.',
      '6' => 'سامانه در حال به‌روزرسانی است.',
      _ => error,
    };
  }

  String _deliveryText(String? status, String lang) {
    if (status == null) return '—';
    final fa = {
      '0': 'ارسال شده به مخابرات',
      '1': 'رسیده به گوشی',
      '2': 'نرسیده به گوشی',
      '3': 'خطای مخابراتی',
      '5': 'نامشخص',
      '8': 'رسیده به مخابرات',
      '16': 'نرسیده به مخابرات',
      '35': 'لیست سیاه',
      '100': 'نامشخص',
      '200': 'ارسال شده',
      '300': 'فیلتر شده',
      '400': 'در لیست ارسال',
      '500': 'وضعیت پذیرفته نشد',
    };
    final en = {
      '0': 'Sent to telecom',
      '1': 'Delivered to the phone',
      '2': 'Not delivered',
      '3': 'Telecom error',
      '5': 'Unknown',
      '8': 'Reached the telecom',
      '16': 'Not reached the telecom',
      '35': 'Blacklist',
      '100': 'Unknown',
      '200': 'Sent',
      '300': 'Filtered',
      '400': 'Queued',
      '500': 'Status not accepted',
    };
    return (lang == 'fa' ? fa : en)[status] ?? status;
  }

  String _socialPage(String lang) {
    final s = _strings(lang);
    final posts = social.posts.reversed.take(50).toList();
    final rows = StringBuffer();
    for (final p in posts) {
      final reactions = p.reactions.entries.map((e) => '${e.key} ${e.value.length}').join(' · ');
      rows.write('<tr><td>${_esc(p.name)}<br><span class="muted" style="font-size:11px">@${_esc(p.author)}</span></td>'
          '<td>${_esc(p.text.length > 140 ? p.text.substring(0, 140) : p.text)}</td>'
          '<td><span class="badge">${_esc(p.visibility)}</span></td>'
          '<td class="muted">${_esc(reactions)}</td>'
          '<td class="muted">${_esc(p.createdAt.toIso8601String().split('T').first)}</td>'
          '<td><form method="post" action="/admin/social/${p.id}/delete" onsubmit="return confirm(\'${_esc(s['delete']!)}?\')">'
          '<input type="hidden" name="csrf" value="${_csrf()}"><button class="danger">${_esc(s['delete']!)}</button></form></td></tr>');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="6" class="muted">${_esc(s['noPosts']!)}</td></tr>');
    return _page(lang, '''
<h2>${_esc(s['social']!)}</h2>
${_flash(lang)}
<div class="card inline">
  <span class="muted">${_esc(s['socialHint']!)}</span>
  <a class="btn ghost" style="margin-inline-start:auto" href="/admin/settings">${_esc(s['settings']!)}</a>
</div>
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['name']!)}</th><th>${_esc(s['post']!)}</th><th>${_esc(s['status']!)}</th><th>reactions</th><th>${_esc(s['time']!)}</th><th></th></tr></thead><tbody>$rows</tbody></table></div>
''');
  }

  Future<void> _socialDelete(HttpRequest req, HttpResponse res, String lang, String id) async {
    if (!_writer) return _forbidden(res, lang);
    final form = await _form(req);
    if (!_csrfOk(form)) return _forbidden(res, lang, csrf: true);
    final post = social.byId(id);
    if (post == null) return _redirect(res, '/admin/social', err: 'missing');
    await social.remove(id);
    audit.add(admin: _me!.username, action: 'social delete', target: id, ip: ipOf(req));
    _redirect(res, '/admin/social', ok: 'deleted');
  }

  Future<String> _smsPage(String lang, Map<String, String> q) async {
    final s = _strings(lang);
    final cfg = smsStore.config;
    final configured = cfg?.configured ?? false;
    SmsProbe? probe;
    if (configured) probe = await MelliPayamakSms(cfg!).probe();
    final rows = StringBuffer();
    for (final m in smsLog.tail(30)) {
      final recId = m['recId']?.toString() ?? '';
      rows.write('<tr><td class="muted">${_esc(m['ts']?.toString() ?? '')}</td><td>${_esc(m['phone']?.toString() ?? '')}</td>'
          '<td>${m['ok'] == true ? '✓' : '<span class="bad">✗</span>'}</td><td class="muted">${_esc(m['purpose']?.toString() ?? '')}</td>'
          '<td class="muted">${_esc(recId)}</td><td class="muted">${_esc(m['error']?.toString() ?? '')}</td>'
          '<td>${recId.isEmpty ? '—' : '<a href="/admin/sms/delivery?recId=${Uri.encodeComponent(recId)}">${_esc(s['delivery']!)}</a>'}</td></tr>');
    }
    if (rows.isEmpty) rows.write('<tr><td colspan="7" class="muted">${_esc(s['noSms']!)}</td></tr>');
    final source = switch (smsStore.source) {
      'panel' => s['sourcePanel']!,
      'env' => s['sourceEnv']!,
      _ => s['sourceNone']!,
    };
    final probeLine = !configured
        ? ''
        : probe == null
            ? ''
            : probe.ok
                ? '<p class="muted" style="margin:6px 0 0">${_esc(s['probeOk']!)} · ${_esc(s['smsCredit']!)}: <b>${_esc(probe.credit?.toString() ?? '—')}</b></p>'
                : '<p class="bad" style="margin:6px 0 0">${_esc(s['probeFail']!)}: ${_esc(_smsErrorText(probe.error ?? '', lang))}</p>';
    return _page(lang, '''
<h2>${_esc(s['sms']!)}</h2>
${_flash(lang)}
<div class="grid">
  <div class="card stat"><span class="muted">${_esc(s['smsStatus']!)}</span><b style="font-size:16px">${configured ? '✓' : '—'}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsCredit']!)}</span><b style="font-size:18px">${probe?.ok == true ? _esc(probe!.credit?.toString() ?? '—') : '—'}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsToday']!)}</span><b>${_n(smsLog.sentToday())}</b></div>
  <div class="card stat"><span class="muted">${_esc(s['smsFailedToday']!)}</span><b>${_n(smsLog.sentToday(ok: false))}</b></div>
</div>
<div class="card">
  <div class="card-head"><h3>${_esc(s['smsConnection']!)}</h3><span class="badge ${configured ? 'ok' : 'off'}">${_esc(configured ? s['connected']! : s['disconnected']!)}</span></div>
  <p class="muted" style="margin:0 0 10px">${_esc(s['source']!)}: ${_esc(source)} · ${_esc(smsStore.displayUsername)} · ${_esc(s['smsLine']!)} ${_esc(smsStore.displayFrom)}${smsStore.displayPattern.isNotEmpty ? ' · ${_esc(s['smsPattern']!)} ${_esc(smsStore.displayPattern)}' : ''}</p>
  $probeLine
  <form method="post" action="/admin/sms/connect" class="inline" style="margin-top:12px">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="text" name="username" value="${_esc(smsStore.displayUsername)}" placeholder="${_esc(s['smsUsername']!)}" required>
    <input type="text" name="from" value="${_esc(smsStore.displayFrom)}" placeholder="${_esc(s['smsLine']!)}" required>
    <input type="password" name="password" placeholder="${_esc(s['smsPassword']!)}" autocomplete="new-password">
    <input type="text" name="patternId" value="${_esc(smsStore.displayPattern)}" placeholder="${_esc(s['smsPattern']!)}" style="width:140px">
    <input type="text" name="endpoint" value="${_esc(smsStore.displayEndpoint)}" style="min-width:300px" placeholder="${_esc(s['smsEndpoint']!)}">
    <button>${_esc(s['saveConnect']!)}</button>
  </form>
  <p class="muted" style="font-size:11.5px;margin:8px 0 0">${_esc(s['smsHint']!)}</p>
  <p class="muted" style="font-size:11.5px;margin:4px 0 0">${_esc(s['apiKeyHint']!)}</p>
</div>
${cfg?.patternMode == true ? '<div class="note">${_esc(s['patternModeNote']!)}</div>' : ''}
<div class="card">
  <h3 style="margin-top:0">${_esc(s['smsTest']!)}</h3>
  <form method="post" action="/admin/sms/test" class="inline">
    <input type="hidden" name="csrf" value="${_csrf()}">
    <input type="text" name="phone" placeholder="09123456789">
    <button ${configured ? '' : 'disabled'}>${_esc(s['send']!)}</button>
    ${configured ? '' : '<span class="note">${_esc(s['smsMissing']!)}</span>'}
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
<div class="card" style="overflow:auto"><table><thead><tr><th>${_esc(s['time']!)}</th><th>${_esc(s['phone']!)}</th><th>ok</th><th>${_esc(s['purpose']!)}</th><th>${_esc(s['recId']!)}</th><th>error</th><th></th></tr></thead><tbody>$rows</tbody></table></div>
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
  <label><input type="checkbox" name="social" value="1" ${settings.social ? 'checked' : ''}> ${_esc(s['socialOn']!)}</label><br>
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
    if (ok != null) return '<div class="alert ok">${_esc(_t(lang, ok))}</div>';
    if (err != null) return '<div class="alert">${_esc(_t(lang, err))}</div>';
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
      final last = _latestBackup();
      if (last == null || DateTime.now().difference(last.lastModifiedSync()).inHours >= 24) {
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

  String? _cookieValue(HttpRequest req, String name) {
    for (final line in req.headers[HttpHeaders.cookieHeader] ?? const <String>[]) {
      for (final part in line.split(';')) {
        final eq = part.indexOf('=');
        if (eq < 0) continue;
        if (part.substring(0, eq).trim() == name) return part.substring(eq + 1).trim();
      }
    }
    return null;
  }

  void _pref(HttpRequest req, String name, String value) {
    req.response.headers.add('set-cookie',
        '$name=$value; Path=/admin; Max-Age=31536000; HttpOnly; SameSite=Lax'
            '${req.requestedUri.scheme == 'https' ? '; Secure' : ''}');
  }

  void _back(HttpRequest req, HttpResponse res) {
    final ref = req.headers.value('referer') ?? '';
    final uri = Uri.tryParse(ref);
    var target = '/admin';
    if (uri != null && uri.path.startsWith('/admin') && !uri.path.startsWith('/admin/theme') && !uri.path.startsWith('/admin/nav')) {
      target = uri.path;
    }
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, target);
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
          'panel': 'پنل مدیریت',
          'mainMenu': 'منوی اصلی',
          'tools': 'ابزارها',
          'viewSite': 'مشاهدهٔ سایت',
          'role_owner': 'مدیر کل',
          'role_operator': 'اپراتور',
          'role_viewer': 'بازدیدکننده',
          'welcome': 'مدیر عزیز، خوش آمدی!',
          'welcomeText': 'این نمای کلی سرور Gym+ است: کاربران، ثبت‌نام‌ها، پیامک و وضعیت سیستم.',
          'usersTotal': 'کل کاربران',
          'recent': 'آخرین فعالیت‌ها',
          'viewAll': 'مشاهدهٔ همه',
          'max': 'بیشترین',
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
          'social': 'شبکهٔ اجتماعی',
          'socialOn': 'فید فعالیت روشن باشد',
          'socialHint': 'پست‌های کاربران همین سرور؛ حذف پست از اینجا انجام می‌شود.',
          'noPosts': 'هنوز پستی منتشر نشده.',
          'post': 'پست',
          'smsConnection': 'اتصال ملی پیامک',
          'connected': 'متصل',
          'disconnected': 'قطع',
          'source': 'منبع تنظیمات',
          'sourcePanel': 'پنل',
          'sourceEnv': 'تنظیمات سرور (env)',
          'sourceNone': 'هیچ',
          'smsLine': 'خط',
          'smsUsername': 'نام کاربری',
          'smsPassword': 'رمز پنل (خالی = بدون تغییر)',
          'smsEndpoint': 'آدرس API',
          'saveConnect': 'ذخیره و تست اتصال',
          'probeOk': 'اتصال برقرار است',
          'probeFail': 'اتصال برقرار نشد',
          'delivery': 'وضعیت',
          'deliveryStatus': 'وضعیت تحویل',
          'recId': 'شناسهٔ پیامک',
          'back': 'بازگشت',
          'smsHint': 'اعتبارنامه از پنل ملی پیامک (بخش وب‌سرویس) گرفته می‌شود؛ رمز فقط روی سرور ذخیره می‌شود و نمایش داده نمی‌شود.',
          'smsPattern': 'کد پترن',
          'patternModeNote': 'حالت پترن فعال است: متن پیامک از الگوی تأییدشدهٔ پنل ملی‌پیامک می‌آید و فقط کد (۱۲۳۴۵۶ در تست) به‌عنوان متغیر ارسال می‌شود.',
          'apiKeyHint': 'اگر خطای ۱۰۹/۱۱۰ گرفتی: IP سرور را در پنل ملی پیامک مجاز کن و در فیلد رمز، APIKey پنل را بگذار.',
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
          'theme': 'تغییر تم',
          'collapse': 'جمع کردن منو',
          'expand': 'باز کردن منو',
          'account': 'حساب من',
          'currentPassword': 'رمز فعلی',
          'newPassword': 'رمز جدید (حداقل ۸ کاراکتر)',
          'changePassword': 'تغییر رمز',
          'logoutAll': 'خروج از نشست‌های دیگر',
          'wrongCurrent': 'رمز فعلی درست نیست.',
          'notifications': 'اعلان‌ها',
          'new': 'جدید',
          'markRead': 'خواندم',
          'pendingItem': 'ثبت‌نام در انتظار تأیید',
          'pendingHint': 'از صف تأیید بررسی کن',
          'smsFailedItem': 'پیامک ناموفق امروز',
          'backupItem': 'بکاپ تازه‌ای ساخته نشده',
          'never': 'هنوز بکاپی نیست',
          'hoursAgo': 'آخرین بکاپ {n} ساعت پیش',
          'maintenanceItem': 'حالت تعمیر روشن است؛ اپ برای کاربران بسته است',
          'noNotifications': 'اعلان جدیدی نداری.',
        }
      : const {
          'title': 'Gym+ admin',
          'panel': 'Admin panel',
          'mainMenu': 'Main menu',
          'tools': 'Tools',
          'viewSite': 'Open the app',
          'role_owner': 'Owner',
          'role_operator': 'Operator',
          'role_viewer': 'Viewer',
          'welcome': 'Welcome back, admin!',
          'welcomeText': 'An overview of the Gym+ server: users, sign-ups, SMS and system health.',
          'usersTotal': 'Users',
          'recent': 'Recent activity',
          'viewAll': 'View all',
          'max': 'max',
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
          'social': 'Community',
          'socialOn': 'Activity feed on',
          'socialHint': 'Posts from users of this server; delete them here.',
          'noPosts': 'No posts yet.',
          'post': 'Post',
          'smsConnection': 'Melli Payamak connection',
          'connected': 'Connected',
          'disconnected': 'Down',
          'source': 'Settings source',
          'sourcePanel': 'Panel',
          'sourceEnv': 'Server env',
          'sourceNone': 'None',
          'smsLine': 'Line',
          'smsUsername': 'Username',
          'smsPassword': 'Panel password (blank keeps it)',
          'smsEndpoint': 'API endpoint',
          'saveConnect': 'Save and test',
          'probeOk': 'Connected',
          'probeFail': 'Connection failed',
          'delivery': 'Status',
          'deliveryStatus': 'Delivery status',
          'recId': 'Message id',
          'back': 'Back',
          'smsHint': 'Credentials come from the Melli Payamak panel (web service section). The password is stored on the server only and never shown.',
          'smsPattern': 'Pattern id',
          'patternModeNote': 'Pattern mode is on: the text comes from the approved pattern in Melli Payamak and only the code (123456 in a test) is sent as the variable.',
          'apiKeyHint': 'On error 109/110: allow the server IP in the Melli Payamak panel and put the panel APIKey in the password field.',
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
          'theme': 'Toggle theme',
          'collapse': 'Collapse the menu',
          'expand': 'Expand the menu',
          'account': 'My account',
          'currentPassword': 'Current password',
          'newPassword': 'New password (8+ characters)',
          'changePassword': 'Change password',
          'logoutAll': 'Sign out other sessions',
          'wrongCurrent': 'The current password is not right.',
          'notifications': 'Notifications',
          'new': 'New',
          'markRead': 'Mark as read',
          'pendingItem': 'sign-ups waiting',
          'pendingHint': 'Review the approval queue',
          'smsFailedItem': 'failed texts today',
          'backupItem': 'No fresh backup',
          'never': 'No backup yet',
          'hoursAgo': 'Last backup {n} hours ago',
          'maintenanceItem': 'Maintenance mode is on; the app is closed',
          'noNotifications': 'No new notifications.',
        };

  String _t(String lang, String key) => _strings(lang)[key] ?? key;

  static const _css = '''
:root{--bg:#F5F6FA;--card:#FFFFFF;--ink:#1F2430;--muted:#8A90A0;--line:#EAECF2;--accent:#3B82F6;--accent-soft:#EAF1FF;--green:#22C55E;--red:#EF4444;--amber:#F59E0B}
*{box-sizing:border-box}
@font-face{font-family:"Vazirmatn";font-weight:400;font-display:swap;src:url("/assets/assets/fonts/Vazirmatn-Regular.ttf") format("truetype")}
@font-face{font-family:"Vazirmatn";font-weight:600;font-display:swap;src:url("/assets/assets/fonts/Vazirmatn-SemiBold.ttf") format("truetype")}
@font-face{font-family:"Vazirmatn";font-weight:800;font-display:swap;src:url("/assets/assets/fonts/Vazirmatn-Bold.ttf") format("truetype")}
html,body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.7 "Vazirmatn",-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
a{color:var(--accent);text-decoration:none}
a:hover{text-decoration:underline}
.app{display:flex;min-height:100vh}
.sidebar{position:fixed;inset-inline-start:0;top:0;bottom:0;width:264px;background:var(--card);border-inline-end:1px solid var(--line);padding:18px 14px;display:flex;flex-direction:column;gap:18px;z-index:10;overflow:auto}
.brand{display:flex;align-items:center;gap:10px;padding:4px 8px 14px;border-bottom:1px solid var(--line)}
.brand img{width:38px;height:38px;border-radius:11px}
.brand b{font-size:17px;font-weight:800;display:block;line-height:1.2}
.brand small{color:var(--muted);font-size:11px}
.me{display:flex;align-items:center;gap:10px;background:#F8F9FC;border:1px solid var(--line);border-radius:14px;padding:10px}
.me b{display:block;font-size:13px}
.me small{color:var(--muted);font-size:11px}
.avatar{width:38px;height:38px;border-radius:50%;background:var(--accent-soft);color:var(--accent);display:grid;place-items:center;font-weight:800;font-size:15px;flex:none}
.menu{display:flex;flex-direction:column;gap:4px;flex:1}
.menu-label{color:var(--muted);font-size:11px;margin:10px 10px 4px;letter-spacing:.3px}
.menu a{display:flex;align-items:center;gap:10px;padding:10px 12px;border-radius:11px;color:#4A5060;font-weight:600;font-size:13px}
.menu a:hover{background:#F5F7FB;text-decoration:none}
.menu a.on{background:var(--accent-soft);color:var(--accent)}
.menu a svg{width:18px;height:18px;flex:none;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.menu a .badge{margin-inline-start:auto}
.side-foot{border-top:1px solid var(--line);padding-top:10px}
.side-foot a{display:flex;align-items:center;gap:10px;padding:9px 12px;border-radius:11px;color:#6B7280;font-weight:600;font-size:13px}
.side-foot a:hover{background:#F5F7FB;text-decoration:none}
.side-foot svg{width:18px;height:18px;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.main{margin-inline-start:264px;flex:1;min-width:0}
.topbar{display:flex;align-items:center;justify-content:space-between;gap:16px;background:var(--card);border-bottom:1px solid var(--line);padding:14px 26px;position:sticky;top:0;z-index:5}
.crumb{color:var(--muted);font-size:11.5px;margin-bottom:2px}
.topbar h1{font-size:19px;margin:0;font-weight:800}
.top-actions{display:flex;align-items:center;gap:10px}
.icon-btn{width:38px;height:38px;border-radius:11px;border:1px solid var(--line);display:grid;place-items:center;color:#5B6170;background:#fff;position:relative}
.icon-btn:hover{background:#F5F7FB;text-decoration:none}
.icon-btn svg{width:18px;height:18px;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.icon-btn .dot{position:absolute;top:6px;inset-inline-end:6px;min-width:16px;height:16px;border-radius:8px;background:var(--red);color:#fff;font-size:10px;display:grid;place-items:center;padding:0 4px}
main{padding:24px 26px 70px;max-width:1180px}
h2{font-size:17px;margin:24px 0 12px;display:flex;gap:10px;align-items:baseline}
h3{font-size:14px;margin:0}
.card{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:18px;margin:12px 0;box-shadow:0 1px 2px rgba(20,25,40,.03)}
.card-head{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px}
.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:14px;margin:14px 0}
.kpi{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:16px;display:flex;align-items:center;gap:13px;box-shadow:0 1px 2px rgba(20,25,40,.03)}
.kpi .kpi-ico{width:44px;height:44px;border-radius:13px;display:grid;place-items:center;background:var(--accent-soft);color:var(--accent);flex:none}
.kpi .kpi-ico.green{background:#E9F9F0;color:var(--green)}
.kpi .kpi-ico.amber{background:#FFF6E6;color:var(--amber)}
.kpi svg{width:22px;height:22px;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.kpi small{color:var(--muted);font-size:12px;display:block}
.kpi b{font-size:22px;font-weight:800;line-height:1.3}
.stat b{display:block;font-size:21px;margin-top:4px}
.muted{color:var(--muted)}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{text-align:start;padding:10px 8px;border-bottom:1px solid var(--line);vertical-align:middle}
th{color:var(--muted);font-weight:600;font-size:11.5px;background:#FAFBFD}
tr:last-child td{border-bottom:0}
tbody tr:hover{background:#FBFCFE}
form{display:inline-flex;gap:8px;align-items:center;margin:0;flex-wrap:wrap}
input[type=password],input[type=text],input[type=number],select{height:40px;padding:0 12px;border-radius:10px;border:1px solid var(--line);background:#fff;color:var(--ink);font:inherit;font-size:13px}
input:focus,select:focus{outline:2px solid var(--accent-soft);border-color:var(--accent)}
button,.btn{height:38px;padding:0 14px;border:0;border-radius:10px;background:var(--accent);color:#fff;font:inherit;font-size:13px;font-weight:700;cursor:pointer;display:inline-flex;align-items:center;gap:6px}
button:hover,.btn:hover{filter:brightness(.96);text-decoration:none}
button.ghost,.btn.ghost{background:#F2F4F8;color:#4A5060}
button.danger{background:var(--red);color:#fff}
button:active{transform:scale(.98)}
.badge{display:inline-flex;align-items:center;height:22px;padding:0 9px;border-radius:999px;font-size:11px;font-weight:700;background:#F2F4F8;color:#5B6170}
.badge.ok{background:#E9F9F0;color:#128A4A}
.badge.warn{background:#FFF6E6;color:#9A6400}
.badge.off{background:#FDECEC;color:#B42318}
.bad{color:var(--red)}
.note{color:#7A5B00;background:#FFF8E5;border:1px solid #F9E4A8;border-radius:10px;padding:9px 12px;font-size:12.5px;margin:8px 0}
.alert{background:#FDECEC;color:#B42318;border:1px solid #F6C9C9;border-radius:10px;padding:10px 12px;font-size:13px;margin:10px 0}
.alert.ok{background:#E9F9F0;color:#128A4A;border-color:#BFEBD2}
.inline{display:flex;flex-wrap:wrap;gap:10px;align-items:center}
label{display:inline-flex;gap:6px;align-items:center;margin:4px 0 4px 12px;font-size:13px;color:#4A5060}
label input[type=checkbox]{width:16px;height:16px}
.banner{display:flex;align-items:center;gap:20px;background:linear-gradient(135deg,#EDF3FF,#FAF7FF);border:1px solid #E3EAFA;border-radius:18px;padding:22px;margin:4px 0 18px;position:relative;overflow:hidden}
.banner h2{margin:0 0 6px;font-size:18px;display:block}
.banner p{margin:0;color:#5B6478;font-size:13px;max-width:620px}
.banner .art{width:96px;height:96px;border-radius:22px;flex:none;box-shadow:0 8px 22px rgba(59,130,246,.18)}
.chips{display:flex;gap:8px;flex-wrap:wrap;margin-top:12px}
.chip{background:#fff;border:1px solid var(--line);border-radius:999px;padding:5px 11px;font-size:11.5px;color:#4A5060;font-weight:600}
.charts{display:grid;grid-template-columns:1.35fr 1fr;gap:14px;margin:12px 0}
.charts.three{grid-template-columns:repeat(3,1fr)}
@media(max-width:900px){.charts,.charts.three{grid-template-columns:1fr}}
@media(max-width:860px){
  .sidebar{position:static;width:auto;inset-inline-start:auto;flex-direction:row;flex-wrap:wrap;align-items:center;border-inline-end:0;border-bottom:1px solid var(--line);padding:12px}
  .brand{border:0;padding:0}.me{display:none}.menu{flex-direction:row;flex-wrap:wrap;flex:1}.menu-label{display:none}
  .side-foot{border:0;padding:0}.main{margin-inline-start:0}
  .topbar{padding:12px 16px}main{padding:16px}
}
.chart-bars{display:flex;align-items:flex-end;gap:2px;height:120px}
.chart-bars span{flex:1;background:var(--accent);border-radius:3px 3px 0 0;min-height:2px;opacity:.85}
.spark{width:100%;height:120px;display:block}
.audit-list{display:flex;flex-direction:column}
.audit-list .row{display:flex;gap:10px;align-items:center;padding:9px 0;border-bottom:1px solid var(--line);font-size:12.5px}
.audit-list .row:last-child{border-bottom:0}
.audit-list .who{font-weight:700}
.audit-list .when{margin-inline-start:auto;color:var(--muted);font-size:11px}
.quick{display:flex;flex-wrap:wrap;gap:8px}
.pager{display:flex;gap:8px;align-items:center;margin:14px 0}
.pager a,.pager span{background:#fff;border:1px solid var(--line);border-radius:9px;padding:5px 10px;font-size:12px}
.empty{color:var(--muted);text-align:center;padding:18px;font-size:13px}
.app.dark{--bg:#0E1117;--card:#161A22;--ink:#ECEEF4;--muted:#8C93A3;--line:#262B36;--accent-soft:#1A2740}
.app.dark input[type=password],.app.dark input[type=text],.app.dark input[type=number],.app.dark select{background:#0F1319;color:var(--ink)}
.app.dark .banner{background:linear-gradient(135deg,#172238,#1B1730);border-color:#26304A}
.app.dark .banner p{color:#B7BFCE}
.app.dark .chip{background:#1B202A;color:#C3C9D6}
.app.dark .me,.app.dark th,.app.dark tbody tr:hover{background:#1A1F29}
.app.dark .pager a,.app.dark .pager span{background:var(--card)}
.nav-collapsed .sidebar{width:76px;padding:18px 8px}
.nav-collapsed .brand div,.nav-collapsed .me div,.nav-collapsed .menu a>span:not(.badge),.nav-collapsed .menu-label,.nav-collapsed .side-foot span{display:none}
.nav-collapsed .brand{justify-content:center;border:0}
.nav-collapsed .me{justify-content:center;padding:6px;background:transparent;border:0}
.nav-collapsed .menu a{justify-content:center;padding:11px}
.nav-collapsed .menu a .badge{display:none}
.nav-collapsed .main{margin-inline-start:76px}
.desktop-only{display:grid}
@media(max-width:860px){.desktop-only{display:none}.nav-collapsed .sidebar{width:auto}.nav-collapsed .main{margin:0}}
''';

  String _icon(String name) {
    final paths = {
      'grid': '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
      'users': '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>',
      'clock': '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
      'message': '<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>',
      'database': '<ellipse cx="12" cy="5" rx="8" ry="3"/><path d="M4 5v14c0 1.7 3.6 3 8 3s8-1.3 8-3V5"/><path d="M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>',
      'list': '<path d="M8 6h13M8 12h13M8 18h13"/><circle cx="3.5" cy="6" r="1"/><circle cx="3.5" cy="12" r="1"/><circle cx="3.5" cy="18" r="1"/>',
      'settings': '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.9l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.9-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.9.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.9 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.9l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.9.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.9-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.9V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>',
      'shield': '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/>',
      'bell': '<path d="M18 8a6 6 0 0 0-12 0c0 7-3 9-3 9h18s-3-2-3-9"/><path d="M13.7 21a2 2 0 0 1-3.4 0"/>',
      'logout': '<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="M16 17l5-5-5-5"/><path d="M21 12H9"/>',
      'sun': '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>',
      'moon': '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>',
      'menu': '<path d="M3 6h18M3 12h18M3 18h18"/>',
    };
    final path = paths[name] ?? paths['grid']!;
    return '<svg viewBox="0 0 24 24" aria-hidden="true">$path</svg>';
  }

  String _navItem(String path, String label, String icon, {bool exact = false, int badge = 0}) {
    final on = exact ? _path == path : (_path == path || _path.startsWith(path));
    return '<a href="$path" class="${on ? 'on' : ''}">${_icon(icon)}<span>${_esc(label)}</span>'
        '${badge > 0 ? '<span class="badge warn">${_n(badge)}</span>' : ''}</a>';
  }

  String _titleFor(String lang) {
    final s = _strings(lang);
    if (_path.startsWith('/admin/users')) return s['users']!;
    if (_path.startsWith('/admin/pending')) return s['pending']!;
    if (_path.startsWith('/admin/social')) return s['social']!;
    if (_path.startsWith('/admin/sms')) return s['sms']!;
    if (_path.startsWith('/admin/backups')) return s['backups']!;
    if (_path.startsWith('/admin/audit')) return s['audit']!;
    if (_path.startsWith('/admin/settings')) return s['settings']!;
    if (_path.startsWith('/admin/admins')) return s['admins']!;
    if (_path.startsWith('/admin/notifications')) return s['notifications']!;
    return s['dashboard']!;
  }

  String _n(num value) {
    final text = value.toString();
    if (_lang != 'fa') return text;
    const fa = '۰۱۲۳۴۵۶۷۸۹';
    return text.split('').map((c) {
      final code = c.codeUnitAt(0);
      return code >= 48 && code <= 57 ? fa[code - 48] : c;
    }).join();
  }

  String _page(String lang, String body) {
    final s = _strings(lang);
    final rtl = lang == 'fa';
    final pendingCount = users.all.where((u) => u.pending).length;
    final menu = StringBuffer()
      ..write('<div class="menu-label">${_esc(s['mainMenu']!)}</div>')
      ..write(_navItem('/admin', s['dashboard']!, 'grid', exact: true))
      ..write(_navItem('/admin/users', s['users']!, 'users'))
      ..write(_navItem('/admin/pending', s['pending']!, 'clock', badge: pendingCount))
      ..write(_navItem('/admin/social', s['social']!, 'users'))
      ..write(_navItem('/admin/sms', s['sms']!, 'message'))
      ..write(_navItem('/admin/backups', s['backups']!, 'database'))
      ..write('<div class="menu-label">${_esc(s['tools']!)}</div>')
      ..write(_navItem('/admin/audit', s['audit']!, 'list'))
      ..write(_navItem('/admin/settings', s['settings']!, 'settings'));
    if (_owner) menu.write(_navItem('/admin/admins', s['admins']!, 'shield'));
    return '''<!DOCTYPE html>
<html lang="$lang"${rtl ? ' dir="rtl"' : ''}>
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${_esc(s['title']!)}</title>
<style>$_css</style>
</head>
<body>
<div class="app ${_theme == 'dark' ? 'dark' : ''} ${_collapsed ? 'nav-collapsed' : ''}">
<aside class="sidebar">
  <div class="brand"><img src="/icons/Icon-192.png" alt=""><div><b>Gym+</b><small>${_esc(s['panel']!)}</small></div></div>
  <div class="me"><div class="avatar">${_esc((_me?.name ?? 'A').substring(0, 1))}</div><div><b>${_esc(_me?.name ?? '')}</b><small>${_esc(s['role_${_me?.role ?? 'owner'}'] ?? '')}</small></div></div>
  <nav class="menu">$menu</nav>
  <div class="side-foot"><a href="/admin/logout">${_icon('logout')}<span>${_esc(s['logout']!)}</span></a></div>
</aside>
<div class="main">
  <header class="topbar">
    <div><div class="crumb">${_esc(s['panel']!)} › ${_esc(_titleFor(lang))}</div><h1>${_esc(_titleFor(lang))}</h1></div>
    <div class="top-actions">
      <a class="btn ghost" href="/">${_esc(s['viewSite']!)}</a>
      <a class="icon-btn" href="/admin/theme/${_theme == 'dark' ? 'light' : 'dark'}" title="${_esc(s['theme']!)}">${_icon(_theme == 'dark' ? 'sun' : 'moon')}</a>
      <a class="icon-btn desktop-only" href="/admin/nav/${_collapsed ? 'open' : 'collapsed'}" title="${_esc(_collapsed ? s['expand']! : s['collapse']!)}">${_icon('menu')}</a>
      <a class="icon-btn" href="/admin/notifications" title="${_esc(s['notifications']!)}">${_icon('bell')}${_badgeCount() > 0 ? '<span class="dot">${_n(_badgeCount())}</span>' : ''}</a>
    </div>
  </header>
  <main>$body</main>
</div>
</div>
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
