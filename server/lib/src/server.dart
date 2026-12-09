import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'admin.dart';
import 'admin_store.dart';
import 'config.dart';
import 'media_store.dart';
import 'signup.dart';
import 'social.dart';
import 'sms.dart';
import 'phone_sync.dart';
import 'pages.dart';
import 'state_store.dart';

const serverVersion = '1.1.0';

class Space {
  Space({required this.person, required this.dataDir, required this.syncDir, required this.password, required int keepDays})
      : store = StateStore(dataDir, keepDays: keepDays),
        media = MediaFiles('$dataDir/media');

  Person? person;
  final String dataDir;
  final String? syncDir;
  String? password;
  bool disabled = false;
  bool pending = false;
  final StateStore store;
  final MediaFiles media;
  PhoneSync? sync;
  String? _token;
  Uint8List? _key;

  String get base => person == null ? '/' : '/${person!.name}/';

  String get cookie => person == null ? 'gymmane' : 'gymmane-${person!.name}';

  String? get token => _token;

  static const maxFails = 20;
  static const failWindow = Duration(minutes: 10);
  final List<DateTime> _fails = [];

  bool get locked {
    final since = DateTime.now().subtract(failWindow);
    _fails.removeWhere((at) => at.isBefore(since));
    return _fails.length >= maxFails;
  }

  void failed() => _fails.add(DateTime.now());

  String _tokenFor(String secret) => base64Url
      .encode(Hmac(sha256, _key!).convert(utf8.encode(secret)).bytes)
      .replaceAll('=', '');

  Future<void> rotate(String secret) async {
    password = secret;
    if (_key == null) {
      final key = base64.decode((await File('$dataDir/login.key').readAsString()).trim());
      _key = Uint8List.fromList(key);
    }
    _token = _tokenFor(secret);
  }

  Future<void> start() async {
    await store.open();
    await media.open();
    final pass = password;
    if (pass != null) {
      final file = File('$dataDir/login.key');
      List<int> key;
      try {
        key = base64.decode((await file.readAsString()).trim());
      } catch (_) {
        final random = Random.secure();
        key = List<int>.generate(32, (_) => random.nextInt(256));
        await file.writeAsString(base64.encode(key), flush: true);
      }
      _key = Uint8List.fromList(key);
      _token = _tokenFor(pass);
    }
    final dir = syncDir;
    if (dir != null) {
      sync = PhoneSync(syncDir: dir, dataDir: dataDir, store: store, media: media);
      await sync!.start();
    }
  }
}

class GymManeServer {
  GymManeServer(this.config, {this.smsFactory, this.onRestart});

  final Config config;
  final SmsTransport Function(SmsConfig)? smsFactory;
  final Future<void> Function()? onRestart;
  final List<Space> spaces = [];
  UserStore? _users;
  SignupService? _signup;
  Admin? _admin;
  Settings? _settings;
  AdminStore? _adminStore;
  AdminSessions? _adminSessions;
  SocialStore? _social;
  AuditLog? _audit;
  ActivityLog? _activity;
  SmsLog? _smsLog;
  SmsStore? _smsStore;

  Timer? _housekeeping;
  HttpServer? _http;

  bool get signupEnabled => _signup != null && (_settings?.signup ?? false);

  static const _maxState = 64 * 1024 * 1024;
  static const _maxMedia = 80 * 1024 * 1024;

  int get port => _http?.port ?? config.port;

  bool get shared => config.people.isNotEmpty || (_users?.all.isNotEmpty ?? false) || signupEnabled;

  File get _settingsFile => File('${config.dataDir}/settings.json');

  Space? spaceOf(String name) {
    for (final s in spaces) {
      if (s.person?.name == name) return s;
    }
    return null;
  }

  Future<void> start() async {
    await Directory(config.dataDir).create(recursive: true);
    final users = UserStore(File('${config.dataDir}/users.json'));
    await users.load();
    _users = users;

    final settingsFile = _settingsFile;
    final settings = Settings.load(settingsFile,
        signup: config.signup, smsTemplate: config.smsTemplate, maxUsers: config.maxUsers);
    _settings = settings;

    final adminDir = Directory('${config.dataDir}/admin');
    await adminDir.create(recursive: true);
    _adminStore = AdminStore(File('${adminDir.path}/admins.json'));
    _adminSessions = AdminSessions(File('${adminDir.path}/sessions.json'));
    _audit = AuditLog(File('${adminDir.path}/audit.jsonl'));
    _activity = ActivityLog(File('${adminDir.path}/activity.json'));
    _smsLog = SmsLog(File('${adminDir.path}/sms.jsonl'));
    _social = SocialStore(Directory('${config.dataDir}/social'));
    await _social!.load();

    _smsStore = SmsStore(File('${adminDir.path}/sms.json'), env: config.sms);
    await _smsStore!.load();
    _applySms();

    spaces
      ..clear()
      ..addAll(await _layout());

    await _adminStore!.load();
    await _adminSessions!.load();
    if (config.adminPassword != null || _adminStore!.admins.isNotEmpty) {
      final admin = Admin(
        config: config,
        users: users,
        admins: _adminStore!,
        sessions: _adminSessions!,
        settings: settings,
        settingsFile: settingsFile,
        audit: _audit!,
        activity: _activity!,
        smsLog: _smsLog!,
        spaces: spaces,
        startedAt: DateTime.now(),
        version: serverVersion,
        social: _social!,
        smsStore: _smsStore!,
        smsFactory: smsFactory ?? MelliPayamakSms.new,
        smsReady: () => _smsStore!.config?.configured ?? false,
        onSmsChanged: () async => _applySms(),
        multiAdmin: config.adminMulti,
        onSettingsChanged: () async {
          if (_signup != null && _settings != null) _signup!.maxUsers = _settings!.maxUsers;
        },
        onRestart: onRestart ?? _restart,
        langOf: _lang,
        ipOf: _ip,
      );
      await admin.init();
      _admin = admin;
    }

    for (final s in spaces) {
      await s.start();
    }
    final http = await HttpServer.bind(config.host, config.port, shared: true);
    http.autoCompress = true;
    http.idleTimeout = const Duration(seconds: 30);
    _http = http;
    http.listen((req) => unawaited(_handle(req)));
    _housekeeping = Timer.periodic(const Duration(minutes: 30), (_) => unawaited(_admin?.housekeeping() ?? Future.value()));
  }

  SmsConfig? get _smsConfig => _smsStore?.config;

  void _applySms() {
    final cfg = _smsConfig;
    final sender = cfg == null || !cfg.configured
        ? null
        : (smsFactory != null ? smsFactory!(cfg) : MelliPayamakSms(cfg));
    if (sender == null) {
      _signup = null;
      return;
    }
    final transport = LoggingSms(sender, _smsLog!, purpose: 'signup');
    if (_signup == null) {
      _signup = SignupService(users: _users!, sms: transport, maxUsers: _settings?.maxUsers ?? config.maxUsers);
    } else {
      _signup!.sms = transport;
      _signup!.maxUsers = _settings?.maxUsers ?? _signup!.maxUsers;
    }
  }

  Future<void> _restart() async {
    await stop();
    exit(0);
  }

  Future<void> stop() async {
    _housekeeping?.cancel();
    await _admin?.activity.flush();
    for (final s in spaces) {
      s.sync?.stop();
    }
    await _http?.close(force: true);
  }

  Future<List<Space>> _layout() async {
    final out = <Space>[];
    if (config.people.isEmpty) {
      out.add(Space(
          person: null,
          dataDir: config.dataDir,
          syncDir: config.syncDir,
          password: config.password,
          keepDays: config.keepDays));
    } else {
      final taken = {'api', 'index.html', 'signup', 'admin'};
      final web = Directory(config.webDir);
      if (await web.exists()) {
        await for (final e in web.list()) {
          taken.add(e.uri.pathSegments.lastWhere((p) => p.isNotEmpty).toLowerCase());
        }
      }
      for (final p in config.people) {
        if (taken.contains(p.name)) {
          throw FormatException('"${p.label}" cannot be a name in GYMMANE_PEOPLE, pick another one.');
        }
      }
      await Directory(config.dataDir).create(recursive: true);
      final mark = File('${config.dataDir}/owner.txt');
      var owner = await mark.exists() ? (await mark.readAsString()).trim() : '';
      if (owner.isEmpty) {
        owner = config.people.first.name;
        await mark.writeAsString(owner, flush: true);
      }
      Space at(Person p, String dir, String? sync) => Space(
          person: p, dataDir: dir, syncDir: sync, password: p.password ?? config.password, keepDays: config.keepDays);
      for (final p in config.people) {
        out.add(p.name == owner
            ? at(p, config.dataDir, config.syncDir)
            : at(p, '${config.dataDir}/people/${p.name}',
                config.syncDir == null ? null : '${config.dataDir}/people/${p.name}/sync'));
      }
    }
    for (final u in _users?.all ?? const <User>[]) {
      final dir = '${config.dataDir}/people/${u.slug}';
      final space = Space(
          person: Person(u.slug, u.name, u.secret, phone: u.phone),
          dataDir: dir,
          syncDir: config.syncDir == null ? null : '$dir/sync',
          password: u.secret,
          keepDays: config.keepDays);
      space.disabled = u.disabled;
      space.pending = u.pending;
      out.add(space);
    }
    return out;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers
      ..set('x-content-type-options', 'nosniff')
      ..set('referrer-policy', 'no-referrer');
    try {
      final path = req.uri.path;
      if (_admin != null && (path == '/admin' || path.startsWith('/admin/'))) {
        await _admin!.handle(req, path);
        return;
      }
      if (_settings?.maintenance == true && path != '/api/health') {
        res.statusCode = HttpStatus.serviceUnavailable;
        res.headers
          ..contentType = ContentType.html
          ..set('cache-control', 'no-store');
        res.write(maintenancePage(lang: _lang(req)));
        return;
      }
      if (shared) {
        await _route(req, path);
        return;
      }
      await _serve(req, spaces.first, path);
    } catch (e, st) {
      stderr.writeln('[server] $e\n$st');
      try {
        res.statusCode = HttpStatus.internalServerError;
        res.write('error');
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _route(HttpRequest req, String path) async {
    final res = req.response;
    if (signupEnabled && (path == '/signup' || path.startsWith('/signup/'))) {
      return _signupRoute(req, path);
    }
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    final space = parts.isEmpty ? null : spaceOf(parts.first.toLowerCase());
    if (space == null) {
      if (path == '/api/health') return _json(res, {'ok': true});
      if (parts.isNotEmpty && parts.first == 'api') {
        await _serve(req, spaces.first, path);
        return;
      }
      if (parts.isNotEmpty && parts.first != 'api' && parts.last.contains('.') && parts.last != 'index.html') {
        return _static(req, path, null);
      }
      if (parts.isNotEmpty) {
        res.statusCode = HttpStatus.found;
        res.headers.set(HttpHeaders.locationHeader, '/');
        return;
      }
      if (config.people.isEmpty) return _serve(req, spaces.first, '/');
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      res.headers
        ..contentType = ContentType.html
        ..set('cache-control', 'no-cache');
      if (req.method == 'GET') {
        res.write(pickerPage([for (final s in spaces) if (s.person != null) s.person!],
            signup: signupEnabled, lang: _lang(req), announcement: _settings?.announcement ?? ''));
      }
      return;
    }
    final cut = path.indexOf('/', 1);
    final rest = cut < 0 ? '' : path.substring(cut);
    if (rest.isEmpty) {
      res.statusCode = HttpStatus.movedPermanently;
      res.headers.set(HttpHeaders.locationHeader, '${space.base}${req.uri.hasQuery ? '?${req.uri.query}' : ''}');
      return;
    }
    await _serve(req, space, rest);
  }

  Future<void> _serve(HttpRequest req, Space space, String rest) async {
    final res = req.response;
    if (rest == '/api/health') return _json(res, {'ok': true});
    if (rest == '/login' && req.method == 'POST') return _login(req, space);
    if (rest == '/logout') {
      _setCookie(req, space, '', 0);
      res.statusCode = HttpStatus.seeOther;
      final phone = space.person?.phone;
      res.headers
        ..set('cache-control', 'no-store')
        ..set(HttpHeaders.locationHeader,
            phone != null ? '/signup?phone=${Uri.encodeComponent(phone)}' : (shared ? '/' : space.base));
      return;
    }
    if (space.disabled) {
      if (rest.startsWith('/api/')) return _json(res, {'error': 'disabled'}, status: HttpStatus.forbidden);
      return _disabledPage(req, res);
    }
    if (space.pending) {
      if (rest.startsWith('/api/')) return _json(res, {'error': 'pending'}, status: HttpStatus.forbidden);
      return _pendingPage(req, res);
    }
    if (!_authorized(req, space)) {
      if (rest.startsWith('/api/')) return _json(res, {'error': 'sign in'}, status: HttpStatus.unauthorized);
      final last = rest.substring(rest.lastIndexOf('/') + 1);
      if (last.contains('.') && last != 'index.html') return _static(req, rest, space);
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.unauthorized;
        return;
      }
      return _loginPage(req, res, space);
    }
    _activity?.hit(space.person?.name ?? '_');
    if (rest.startsWith('/api/')) {
      res.headers.set('cache-control', 'no-store');
      return _api(req, space, rest.substring(5));
    }
    await _static(req, rest, space);
  }

  void _loginPage(HttpRequest req, HttpResponse res, Space space, {bool wrong = false}) {
    final wait = space.locked;
    res.statusCode = wait ? HttpStatus.tooManyRequests : (wrong ? HttpStatus.unauthorized : HttpStatus.ok);
    res.headers
      ..contentType = ContentType.html
      ..set('cache-control', 'no-store');
    res.write(loginPage(
        action: '${space.base}login',
        person: space.person,
        wrong: wrong && !wait,
        wait: wait,
        shared: shared,
        signup: signupEnabled,
        phone: space.person?.phone,
        lang: _lang(req),
        announcement: _settings?.announcement ?? ''));
  }

  Future<void> _login(HttpRequest req, Space space) async {
    final res = req.response;
    if (space.disabled) return _disabledPage(req, res);
    if (space.pending) return _pendingPage(req, res);
    final bytes = await _body(req, 8192);
    var given = '';
    try {
      given = Uri.splitQueryString(utf8.decode(bytes ?? const []))['password'] ?? '';
    } catch (_) {}
    final pass = space.password;
    if (pass != null && space.locked) return _loginPage(req, res, space);
    if (pass != null && !_same(given, pass)) {
      space.failed();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      return _loginPage(req, res, space, wrong: true);
    }
    if (pass != null) _setCookie(req, space, space.token!, 400 * 24 * 3600);
    res.statusCode = HttpStatus.seeOther;
    res.headers
      ..set('cache-control', 'no-store')
      ..set(HttpHeaders.locationHeader, space.base);
  }

  void _setCookie(HttpRequest req, Space space, String value, int maxAge) {
    final secure = req.requestedUri.scheme == 'https' ||
        (req.headers.value('x-forwarded-proto') ?? '').toLowerCase().startsWith('https');
    req.response.headers.add(
        'set-cookie',
        '${space.cookie}=$value; Path=${space.base}; Max-Age=$maxAge; HttpOnly; SameSite=Lax'
            '${secure ? '; Secure' : ''}');
  }

  bool _authorized(HttpRequest req, Space space) {
    if (space.disabled) return false;
    final password = space.password;
    if (password == null) return true;
    final token = space.token;
    for (final line in req.headers[HttpHeaders.cookieHeader] ?? const <String>[]) {
      for (final part in line.split(';')) {
        final eq = part.indexOf('=');
        if (eq < 0 || part.substring(0, eq).trim() != space.cookie) continue;
        if (token != null && _same(part.substring(eq + 1).trim(), token)) return true;
      }
    }
    final header = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!header.toLowerCase().startsWith('basic ')) return false;
    try {
      final decoded = utf8.decode(base64.decode(header.substring(6).trim()));
      final given = decoded.contains(':') ? decoded.substring(decoded.indexOf(':') + 1) : decoded;
      if (space.locked) return false;
      if (_same(given, password)) return true;
      space.failed();
      return false;
    } catch (_) {
      return false;
    }
  }

  static bool _same(String a, String b) {
    final x = utf8.encode(a);
    final y = utf8.encode(b);
    var diff = x.length ^ y.length;
    for (var i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }

  User? _socialUser(Space space) {
    final slug = space.person?.name;
    if (slug == null) return null;
    final user = _users?.bySlug[slug];
    if (user == null || user.disabled || user.pending) return null;
    return user;
  }

  final Map<String, List<DateTime>> _postTimes = {};

  Future<Map<String, dynamic>> _jsonBody(HttpRequest req) async {
    final bytes = await _body(req, 32 * 1024);
    if (bytes == null) return const {};
    try {
      final data = jsonDecode(utf8.decode(bytes));
      return data is Map ? data.cast<String, dynamic>() : const {};
    } catch (_) {
      return const {};
    }
  }

  Future<void> _socialApi(HttpRequest req, HttpResponse res, Space space, String route) async {
    final social = _social;
    final user = _socialUser(space);
    final rootOwner = user == null && space.person == null;
    if (social == null) return _json(res, {'error': 'social off'}, status: HttpStatus.notFound);
    if (user == null && !rootOwner) return _json(res, {'error': 'sign in'}, status: HttpStatus.unauthorized);
    if (_settings?.social == false) return _json(res, {'error': 'social off'}, status: HttpStatus.forbidden);
    final slug = user?.slug ?? 'admin';
    final displayName = user?.name ?? 'Admin';
    final method = req.method;

    if (route == 'feed' && method == 'GET') {
      final q = req.uri.queryParameters;
      final before = DateTime.tryParse(q['before'] ?? '');
      final limit = (int.tryParse(q['limit'] ?? '') ?? 20).clamp(1, 50);
      final posts = social.feedFor(slug, before: before, limit: limit);
      final last = posts.isEmpty ? null : posts.last.createdAt.toIso8601String();
      return _json(res, {
        'posts': [for (final p in posts) p.toJson(viewer: slug)],
        'next': posts.length == limit ? last : null,
        'me': {'slug': slug, 'name': displayName},
      });
    }
    if (route == 'people' && method == 'GET') {
      final people = _users!.all.where((u) => u.slug != slug && !u.disabled && !u.pending).map((u) => {
            'slug': u.slug,
            'name': u.name,
            'following': social.isFollowing(slug, u.slug),
            'followers': social.followerCount(u.slug),
          }).toList();
      return _json(res, {'people': people});
    }
    if (route == 'posts' && method == 'POST') {
      final data = await _jsonBody(req);
      final text = (data['text'] ?? '').toString().trim();
      final summary = (data['summary'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
      if (text.isEmpty && summary.isEmpty) {
        return _json(res, {'error': 'empty'}, status: HttpStatus.badRequest);
      }
      final now = DateTime.now();
      final times = _postTimes[slug] ??= [];
      times.removeWhere((t) => now.difference(t).inHours >= 1);
      if (times.length >= 10) return _json(res, {'error': 'busy'}, status: HttpStatus.tooManyRequests);
      times.add(now);
      final kind = (data['kind'] ?? 'activity').toString();
      final visibility = (data['visibility'] ?? 'server').toString();
      final cleanSummary = <String, dynamic>{};
      summary.forEach((k, v) {
        if (const {'title', 'detail', 'stat', 'kind'}.contains(k) && v != null) {
          cleanSummary[k] = v.toString().replaceAll(RegExp(r'[\x00-\x1f<>]'), ' ').trim();
        }
      });
      final post = await social.add(
        author: slug,
        name: displayName,
        text: text,
        kind: const {'activity', 'workout', 'record'}.contains(kind) ? kind : 'activity',
        summary: cleanSummary,
        visibility: visibility,
      );
      _audit?.add(admin: slug, action: 'social post', target: post.id, ip: _ip(req));
      return _json(res, {'post': post.toJson(viewer: slug)});
    }
    final react = RegExp(r'^posts/([a-f0-9]+)/react$').firstMatch(route);
    if (react != null && method == 'POST') {
      final data = await _jsonBody(req);
      final emoji = (data['emoji'] ?? 'heart').toString();
      if (!const {'heart', 'fire', 'clap'}.contains(emoji)) {
        return _json(res, {'error': 'emoji'}, status: HttpStatus.badRequest);
      }
      final post = social.byId(react.group(1)!);
      if (post == null || !social.canSee(slug, post)) return _json(res, {'error': 'missing'}, status: HttpStatus.notFound);
      await social.toggleReaction(post.id, slug, emoji);
      return _json(res, {'post': post.toJson(viewer: slug)});
    }
    final delete = RegExp(r'^posts/([a-f0-9]+)$').firstMatch(route);
    if (delete != null && method == 'DELETE') {
      final post = social.byId(delete.group(1)!);
      if (post == null) return _json(res, {'error': 'missing'}, status: HttpStatus.notFound);
      if (post.author != slug) return _json(res, {'error': 'forbidden'}, status: HttpStatus.forbidden);
      await social.remove(post.id);
      _audit?.add(admin: slug, action: 'social delete', target: post.id, ip: _ip(req));
      return _json(res, {'ok': true});
    }
    final follow = RegExp(r'^follow/([a-z0-9_-]+)$').firstMatch(route);
    if (follow != null && (method == 'POST' || method == 'DELETE')) {
      final target = follow.group(1)!;
      if (target == slug) return _json(res, {'error': 'self'}, status: HttpStatus.badRequest);
      final other = _users?.bySlug[target];
      if (other == null || other.disabled || other.pending) {
        return _json(res, {'error': 'missing'}, status: HttpStatus.notFound);
      }
      await social.follow(slug, target, on: method == 'POST');
      return _json(res, {'following': method == 'POST'});
    }
    _json(res, {'error': 'not found'}, status: HttpStatus.notFound);
  }

  void _json(HttpResponse res, Object body, {int status = HttpStatus.ok}) {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
  }

  Future<List<int>?> _body(HttpRequest req, int max) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in req) {
      out.add(chunk);
      if (out.length > max) return null;
    }
    return out.takeBytes();
  }

  Future<void> _api(HttpRequest req, Space space, String route) async {
    final res = req.response;
    final method = req.method;
    final store = space.store;
    final media = space.media;
    final sync = space.sync;
    if (route == 'health') return _json(res, {'ok': true});
    if (route == 'info' && method == 'GET') {
      final now = store.current;
      return _json(res, {
        'app': 'gymmane',
        'version': serverVersion,
        'rev': now.rev,
        if (now.savedAt != null) 'savedAt': now.savedAt!.toIso8601String(),
        'source': now.source,
        'auth': space.password != null,
        'announcement': _settings?.announcement ?? '',
        'maintenance': _settings?.maintenance ?? false,
        'features': _settings?.features ?? const <String, bool>{},
        if (space.person != null) 'person': space.person!.display,
        if (space.person != null) 'id': space.person!.name,
        'sync': sync?.info ?? {'enabled': false},
      });
    }
    if (route.startsWith('social')) return _socialApi(req, res, space, route.substring(7));
    if (route == 'rev' && method == 'GET') return _json(res, {'rev': store.current.rev});
    if (route == 'state') {
      if (method == 'GET') {
        final now = store.current;
        res.headers
          ..set('x-gymmane-rev', '${now.rev}')
          ..set('x-gymmane-source', now.source);
        if (now.text == null) {
          res.statusCode = HttpStatus.noContent;
          return;
        }
        res.headers.contentType = ContentType.json;
        res.write(now.text);
        return;
      }
      if (method == 'PUT') {
        final bytes = await _body(req, _maxState);
        if (bytes == null) return _json(res, {'error': 'too large'}, status: HttpStatus.requestEntityTooLarge);
        final text = utf8.decode(bytes, allowMalformed: false);
        if (!StateStore.isValid(text)) return _json(res, {'error': 'invalid'}, status: HttpStatus.badRequest);
        final base = int.tryParse(req.headers.value('x-gymmane-base-rev') ?? '');
        final result = await store.write(text, baseRev: base);
        if (result.conflict) return _json(res, {'rev': result.rev}, status: HttpStatus.conflict);
        sync?.changed();
        return _json(res, {'rev': result.rev});
      }
    }
    if (route.startsWith('media/')) {
      final name = Uri.decodeComponent(route.substring(6));
      if (!MediaFiles.validName(name)) return _json(res, {'error': 'name'}, status: HttpStatus.badRequest);
      switch (method) {
        case 'GET' || 'HEAD':
          final bytes = await media.read(name);
          if (bytes == null) return _json(res, {'error': 'missing'}, status: HttpStatus.notFound);
          res.headers
            ..contentType = ContentType.parse(MediaFiles.typeOf(name))
            ..set('cache-control', 'private, max-age=31536000, immutable');
          if (method == 'GET') res.add(bytes);
          return;
        case 'PUT':
          final bytes = await _body(req, _maxMedia);
          if (bytes == null) return _json(res, {'error': 'too large'}, status: HttpStatus.requestEntityTooLarge);
          await media.write(name, bytes);
          sync?.changed();
          return _json(res, {'ok': true});
        case 'DELETE':
          await media.delete(name);
          return _json(res, {'ok': true});
      }
    }
    if (route == 'sync/scan' && method == 'POST') {
      final s = sync;
      if (s == null) return _json(res, {'enabled': false});
      final imported = await s.scan();
      return _json(res, {'imported': imported, 'rev': store.current.rev, ...s.info});
    }
    if (route == 'sync/export' && method == 'POST') {
      final s = sync;
      if (s == null) return _json(res, {'enabled': false});
      return _json(res, {'exported': await s.exportZip(), ...s.info});
    }
    _json(res, {'error': 'not found'}, status: HttpStatus.notFound);
  }

  static const _types = {
    'html': 'text/html; charset=utf-8',
    'js': 'text/javascript; charset=utf-8',
    'mjs': 'text/javascript; charset=utf-8',
    'json': 'application/json; charset=utf-8',
    'css': 'text/css; charset=utf-8',
    'wasm': 'application/wasm',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'webp': 'image/webp',
    'svg': 'image/svg+xml',
    'ico': 'image/x-icon',
    'ttf': 'font/ttf',
    'otf': 'font/otf',
    'woff2': 'font/woff2',
    'txt': 'text/plain; charset=utf-8',
    'wav': 'audio/wav',
    'mp3': 'audio/mpeg',
    'bin': 'application/octet-stream',
    'frag': 'application/octet-stream',
  };

  Future<void> _signupRoute(HttpRequest req, String path) async {
    final res = req.response;
    final lang = _lang(req);
    final service = _signup;
    if (service == null) {
      res.statusCode = HttpStatus.notFound;
      return;
    }
    if (path == '/signup') {
      if (req.method != 'GET') {
        res.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      final settings = _settings;
      return _sendHtml(
          res,
          signupPhonePage(
            lang: lang,
            phone: req.uri.queryParameters['phone'],
            name: req.uri.queryParameters['name'],
            username: req.uri.queryParameters['username'],
            invite: req.uri.queryParameters['invite'],
            inviteRequired: settings?.invite.isNotEmpty ?? false,
            announcement: settings?.announcement ?? '',
          ));
    }
    if (req.method != 'POST') {
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader, '/signup');
      return;
    }
    final form = await _form(req);
    final phone = form['phone'] ?? '';
    final name = form['name'] ?? '';
    final settings = _settings;
    final username = (form['username'] ?? '').trim().toLowerCase();
    if (path == '/signup/request' || path == '/signup/resend') {
      if (name.trim().isEmpty) {
        return _sendHtml(res, signupPhonePage(
          lang: lang,
          error: signupErrorText(lang, 'name'),
          phone: phone,
          name: name,
          username: username,
          invite: form['invite'],
          inviteRequired: settings?.invite.isNotEmpty ?? false,
          announcement: settings?.announcement ?? '',
        ));
      }
      if (username.isNotEmpty && !RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(username)) {
        return _sendHtml(res, signupPhonePage(
          lang: lang,
          error: signupErrorText(lang, 'username'),
          phone: phone,
          name: name,
          username: username,
          invite: form['invite'],
          inviteRequired: settings?.invite.isNotEmpty ?? false,
          announcement: settings?.announcement ?? '',
        ));
      }
      if (username.isNotEmpty && _users!.bySlug.containsKey(username)) {
        return _sendHtml(res, signupPhonePage(
          lang: lang,
          error: signupErrorText(lang, 'username'),
          phone: phone,
          name: name,
          username: username,
          invite: form['invite'],
          inviteRequired: settings?.invite.isNotEmpty ?? false,
          announcement: settings?.announcement ?? '',
        ));
      }
      if (settings != null && settings.invite.isNotEmpty && form['invite'] != settings.invite) {
        return _sendHtml(
            res,
            signupPhonePage(
              lang: lang,
              error: signupErrorText(lang, 'invite'),
              phone: phone,
              name: name,
              invite: form['invite'],
              inviteRequired: true,
              announcement: settings.announcement,
            ));
      }
      final normalized = normalizePhone(phone);
      if (settings != null && settings.prefixes.trim().isNotEmpty && normalized != null) {
        final ok = settings.prefixes
            .split(',')
            .map((p) => p.trim())
            .where((p) => p.isNotEmpty)
            .any(normalized.startsWith);
        if (!ok) {
          return _sendHtml(
              res,
              signupPhonePage(
                lang: lang,
                error: signupErrorText(lang, 'prefix'),
                phone: phone,
                name: name,
                invite: form['invite'],
                inviteRequired: settings.invite.isNotEmpty,
                announcement: settings.announcement,
              ));
        }
      }
      final result = await service.request(phone, _ip(req), template: settings?.smsTemplate ?? config.smsTemplate);
      if (!result.ok) {
        final error = signupErrorText(lang, result.error!.id);
        return _sendHtml(
            res,
            signupPhonePage(
              lang: lang,
              error: error,
              phone: phone,
              name: name,
              invite: form['invite'],
              inviteRequired: settings?.invite.isNotEmpty ?? false,
              announcement: settings?.announcement ?? '',
            ));
      }
      return _sendHtml(res, signupCodePage(lang: lang, phone: result.phone!, name: name, username: username));
    }
    if (path == '/signup/verify') {
      if (name.trim().isEmpty) {
        return _sendHtml(res, signupPhonePage(
          lang: lang,
          error: signupErrorText(lang, 'name'),
          phone: phone,
          name: name,
          username: username,
          invite: form['invite'],
          inviteRequired: settings?.invite.isNotEmpty ?? false,
          announcement: settings?.announcement ?? '',
        ));
      }
      final result = service.verify(phone, form['code'] ?? '');
      if (!result.ok) {
        final error = signupErrorText(lang, result.error!.id);
        if (result.error == SignupError.phone) {
          return _sendHtml(res, signupPhonePage(lang: lang, error: error, phone: phone, name: name));
        }
        return _sendHtml(res, signupCodePage(lang: lang, phone: phone, name: name, error: error));
      }
      final existing = result.user;
      if (existing == null && (settings?.approval ?? false)) {
        final created = await _users!.create(result.phone!, name);
        await _users!.setPending(created, true);
        final pendingSpace = await _ensureUserSpace(created);
        pendingSpace.pending = true;
        return _sendHtml(res, pendingPage(lang: lang));
      }
      User? user = existing;
      if (user == null) {
        try {
          user = await _users!.create(result.phone!, name, slug: username.isEmpty ? null : username);
        } on StateError {
          return _sendHtml(res, signupPhonePage(
            lang: lang,
            error: signupErrorText(lang, 'username'),
            phone: phone,
            name: name,
            username: username,
            invite: form['invite'],
            inviteRequired: settings?.invite.isNotEmpty ?? false,
            announcement: settings?.announcement ?? '',
          ));
        }
      }
      final space = await _ensureUserSpace(user);
      if (user.pending) return _sendHtml(res, pendingPage(lang: lang));
      _setCookie(req, space, space.token!, 400 * 24 * 3600);
      res.statusCode = HttpStatus.seeOther;
      res.headers
        ..set('cache-control', 'no-store')
        ..set(HttpHeaders.locationHeader, space.base);
      return;
    }
    res.statusCode = HttpStatus.seeOther;
    res.headers.set(HttpHeaders.locationHeader, '/signup');
  }

  Future<Space> _ensureUserSpace(User user) async {
    final existing = spaceOf(user.slug);
    if (existing != null) return existing;
    final dir = '${config.dataDir}/people/${user.slug}';
    final space = Space(
        person: Person(user.slug, user.name, user.secret, phone: user.phone),
        dataDir: dir,
        syncDir: config.syncDir == null ? null : '$dir/sync',
        password: user.secret,
        keepDays: config.keepDays);
    space.disabled = user.disabled;
    space.pending = user.pending;
    await space.start();
    spaces.add(space);
    await _users!.touch(user);
    return space;
  }

  Future<Map<String, String>> _form(HttpRequest req) async {
    final bytes = await _body(req, 16 * 1024);
    if (bytes == null) return const {};
    final text = utf8.decode(bytes, allowMalformed: true);
    try {
      return Uri.splitQueryString(text);
    } catch (_) {}
    final out = <String, String>{};
    String decode(String value) {
      try {
        return Uri.decodeQueryComponent(value);
      } catch (_) {
        return value;
      }
    }

    for (final pair in text.split('&')) {
      final cut = pair.indexOf('=');
      if (cut < 0) continue;
      out[decode(pair.substring(0, cut))] = decode(pair.substring(cut + 1));
    }
    return out;
  }

  String _ip(HttpRequest req) {
    final forwarded = req.headers.value('x-forwarded-for');
    if (forwarded != null && forwarded.trim().isNotEmpty) {
      return forwarded.split(',').first.trim();
    }
    return req.connectionInfo?.remoteAddress.address ?? 'unknown';
  }

  String _lang(HttpRequest req) {
    final header = (req.headers.value('accept-language') ?? '').toLowerCase();
    if (header.startsWith('fa') || header.contains(',fa')) return 'fa';
    if (header.startsWith('es') || header.contains(',es')) return 'es';
    return 'en';
  }

  void _pendingPage(HttpRequest req, HttpResponse res) {
    res.statusCode = HttpStatus.forbidden;
    res.headers
      ..contentType = ContentType.html
      ..set('cache-control', 'no-store');
    res.write(pendingPage(lang: _lang(req)));
  }

  void _disabledPage(HttpRequest req, HttpResponse res) {
    res.statusCode = HttpStatus.forbidden;
    res.headers
      ..contentType = ContentType.html
      ..set('cache-control', 'no-store');
    res.write(disabledPage(lang: _lang(req)));
  }

  void _sendHtml(HttpResponse res, String html, {int status = HttpStatus.ok}) {
    res.statusCode = status;
    res.headers
      ..contentType = ContentType.html
      ..set('cache-control', 'no-store');
    res.write(html);
  }

  Future<void> _static(HttpRequest req, String path, Space? space) async {
    final res = req.response;
    if (req.method != 'GET' && req.method != 'HEAD') {
      res.statusCode = HttpStatus.methodNotAllowed;
      return;
    }
    final root = Directory(config.webDir).absolute.path;
    var rel = Uri.decodeComponent(path);
    if (rel.isEmpty || rel.endsWith('/')) rel = '${rel}index.html';
    final parts = rel.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.any((p) => p == '..' || p.startsWith('.'))) {
      res.statusCode = HttpStatus.notFound;
      return;
    }
    var file = File([root, ...parts].join(Platform.pathSeparator));
    if (!await file.exists()) {
      final last = parts.isEmpty ? '' : parts.last;
      if (last.contains('.')) {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      file = File('$root${Platform.pathSeparator}index.html');
      if (!await file.exists()) {
        res.statusCode = HttpStatus.serviceUnavailable;
        res.headers.contentType = ContentType.text;
        res.write('The Gym+ web files are missing. Set GYMMANE_WEB to the folder with index.html.');
        return;
      }
    }
    final name = file.uri.pathSegments.last;
    final ext = name.contains('.') ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : '';
    final stat = await file.stat();
    final modified = stat.modified.toUtc();
    final since = req.headers.ifModifiedSince;
    final entry = name == 'index.html' || name == 'flutter_bootstrap.js' || name == 'flutter_service_worker.js';
    final person = space?.person;
    final own = person != null &&
        (name == 'index.html' || name == 'manifest.json') &&
        file.path == '$root${Platform.pathSeparator}$name';
    res.headers
      ..set('content-type', _types[ext] ?? 'application/octet-stream')
      ..set('cache-control', entry || own ? 'no-cache' : 'public, max-age=300')
      ..set('cross-origin-opener-policy', 'same-origin')
      ..set('cross-origin-embedder-policy', 'require-corp')
      ..set('cross-origin-resource-policy', 'same-origin')
      ..set(HttpHeaders.varyHeader, 'accept-encoding');
    final accepts = req.headers[HttpHeaders.acceptEncodingHeader]?.join(',').contains('gzip') ?? false;
    if (own) {
      final text = await file.readAsString();
      var bytes = utf8.encode(name == 'index.html' ? personalPage(text, person) : personalManifest(text, person));
      if (accepts) {
        bytes = Uint8List.fromList(gzip.encode(bytes));
        res.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      }
      res.contentLength = bytes.length;
      if (req.method == 'GET') res.add(bytes);
      return;
    }
    res.headers.set(HttpHeaders.lastModifiedHeader, HttpDate.format(modified));
    if (since != null && !modified.isAfter(since.add(const Duration(seconds: 1)))) {
      res.statusCode = HttpStatus.notModified;
      return;
    }
    if (accepts && _packable.contains(ext) && stat.size > 1024) {
      final packed = await _packed(file, modified);
      res.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      res.contentLength = packed.length;
      if (req.method == 'HEAD') return;
      res.add(packed);
      return;
    }
    res.contentLength = stat.size;
    if (req.method == 'HEAD') return;
    await res.addStream(file.openRead());
  }

  static const _packable = {'html', 'js', 'mjs', 'json', 'css', 'wasm', 'svg', 'txt', 'ttf', 'otf', 'frag', 'bin'};
  final Map<String, (DateTime, List<int>)> _gz = {};

  Future<List<int>> _packed(File file, DateTime modified) async {
    final hit = _gz[file.path];
    if (hit != null && hit.$1 == modified) return hit.$2;
    final bytes = gzip.encode(await file.readAsBytes());
    _gz[file.path] = (modified, bytes);
    return bytes;
  }
}
