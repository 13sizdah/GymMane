import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'sms.dart';

class AdminUser {
  AdminUser({
    required this.id,
    required this.username,
    required this.name,
    required this.role,
    required this.salt,
    required this.hash,
    required this.createdAt,
    this.lastLogin,
    this.disabled = false,
  });

  final String id;
  final String username;
  String name;
  String role;
  String salt;
  String hash;
  final DateTime createdAt;
  DateTime? lastLogin;
  bool disabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'name': name,
        'role': role,
        'salt': salt,
        'hash': hash,
        'createdAt': createdAt.toIso8601String(),
        if (lastLogin != null) 'lastLogin': lastLogin!.toIso8601String(),
        'disabled': disabled,
      };

  static AdminUser? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final username = raw['username'];
    final name = raw['name'];
    final role = raw['role'];
    final salt = raw['salt'];
    final hash = raw['hash'];
    if (id is! String || username is! String || name is! String || role is! String || salt is! String || hash is! String) {
      return null;
    }
    return AdminUser(
      id: id,
      username: username,
      name: name,
      role: role,
      salt: salt,
      hash: hash,
      createdAt: DateTime.tryParse(raw['createdAt'] as String? ?? '') ?? DateTime.now(),
      lastLogin: DateTime.tryParse(raw['lastLogin'] as String? ?? ''),
      disabled: raw['disabled'] == true,
    );
  }
}

class AdminStore {
  AdminStore(this.file);

  final File file;
  final List<AdminUser> admins = [];

  static const roles = ['owner', 'operator', 'viewer'];

  static Uint8List hashPassword(String password, List<int> salt, [int iterations = 120000]) {
    final key = utf8.encode(password);
    final hmac = Hmac(sha256, key);
    final out = <int>[];
    var block = 1;
    while (out.length < 32) {
      var u = hmac.convert([
        ...salt,
        (block >> 24) & 0xff,
        (block >> 16) & 0xff,
        (block >> 8) & 0xff,
        block & 0xff,
      ]).bytes;
      final t = List<int>.from(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      out.addAll(t);
      block++;
    }
    return Uint8List.fromList(out.sublist(0, 32));
  }

  static String newSalt() =>
      base64Encode(List<int>.generate(16, (_) => Random.secure().nextInt(256)));

  static String newHash(String password, String salt) =>
      base64Encode(hashPassword(password, base64Decode(salt)));

  static bool verify(String password, String salt, String hash) {
    final computed = hashPassword(password, base64Decode(salt));
    final stored = base64Decode(hash);
    if (computed.length != stored.length) return false;
    var diff = 0;
    for (var i = 0; i < computed.length; i++) {
      diff |= computed[i] ^ stored[i];
    }
    return diff == 0;
  }

  AdminUser? byUsername(String username) {
    final needle = username.trim().toLowerCase();
    for (final a in admins) {
      if (a.username.toLowerCase() == needle) return a;
    }
    return null;
  }

  AdminUser? byId(String id) {
    for (final a in admins) {
      if (a.id == id) return a;
    }
    return null;
  }

  Future<void> load() async {
    admins.clear();
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is List) {
        for (final raw in data) {
          final a = AdminUser.fromJson(raw);
          if (a != null) admins.add(a);
        }
      }
    } catch (e) {
      stderr.writeln('[admin] admins.json unreadable: $e');
    }
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode([for (final a in admins) a.toJson()]), flush: true);
    await tmp.rename(file.path);
  }

  Future<AdminUser> add({
    required String username,
    required String name,
    required String password,
    String role = 'operator',
  }) async {
    final salt = newSalt();
    final a = AdminUser(
      id: 'a${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(999)}',
      username: username.trim(),
      name: name.trim().isEmpty ? username.trim() : name.trim(),
      role: roles.contains(role) ? role : 'operator',
      salt: salt,
      hash: newHash(password, salt),
      createdAt: DateTime.now(),
    );
    admins.add(a);
    await save();
    return a;
  }

  Future<void> setPassword(AdminUser a, String password) async {
    a.salt = newSalt();
    a.hash = newHash(password, a.salt);
    await save();
  }

  Future<void> setDisabled(AdminUser a, bool disabled) async {
    a.disabled = disabled;
    await save();
  }

  Future<void> remove(AdminUser a) async {
    admins.remove(a);
    await save();
  }

  Future<void> touch(AdminUser a) async {
    a.lastLogin = DateTime.now();
    await save();
  }
}

class AdminSession {
  AdminSession({required this.adminId, required this.createdAt, required this.lastAt, required this.expiresAt});

  final String adminId;
  final DateTime createdAt;
  DateTime lastAt;
  DateTime expiresAt;

  bool get expired => DateTime.now().isAfter(expiresAt);

  Map<String, dynamic> toJson() => {
        'adminId': adminId,
        'createdAt': createdAt.toIso8601String(),
        'lastAt': lastAt.toIso8601String(),
        'expiresAt': expiresAt.toIso8601String(),
      };

  static AdminSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['adminId'];
    if (id is! String) return null;
    final created = DateTime.tryParse(raw['createdAt'] as String? ?? '') ?? DateTime.now();
    final last = DateTime.tryParse(raw['lastAt'] as String? ?? '') ?? created;
    final exp = DateTime.tryParse(raw['expiresAt'] as String? ?? '');
    if (exp == null) return null;
    return AdminSession(adminId: id, createdAt: created, lastAt: last, expiresAt: exp);
  }
}

class AdminSessions {
  AdminSessions(this.file);

  final File file;
  final Map<String, AdminSession> sessions = {};
  static const lifetime = Duration(days: 7);

  static String _hash(String token) => sha256.convert(utf8.encode(token)).toString();

  Future<void> load() async {
    sessions.clear();
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map) {
        data.forEach((k, v) {
          final s = AdminSession.fromJson(v);
          if (s != null && !s.expired) sessions[k.toString()] = s;
        });
      }
    } catch (e) {
      stderr.writeln('[admin] sessions unreadable: $e');
    }
    await _prune();
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
        jsonEncode({for (final e in sessions.entries) e.key: e.value.toJson()}),
        flush: true);
    await tmp.rename(file.path);
  }

  Future<String> create(String adminId) async {
    final token = base64Url
        .encode(List<int>.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    final now = DateTime.now();
    sessions[_hash(token)] = AdminSession(
      adminId: adminId,
      createdAt: now,
      lastAt: now,
      expiresAt: now.add(lifetime),
    );
    await save();
    return token;
  }

  AdminSession? lookup(String token) {
    final s = sessions[_hash(token)];
    if (s == null || s.expired) return null;
    return s;
  }

  Future<void> touch(AdminSession s) async {
    s.lastAt = DateTime.now();
    s.expiresAt = s.lastAt.add(lifetime);
  }

  Future<void> remove(String token) async {
    sessions.remove(_hash(token));
    await save();
  }

  Future<void> removeOthers(String adminId, String? keepToken) async {
    final keep = keepToken == null ? null : _hash(keepToken);
    sessions.removeWhere((key, s) => s.adminId == adminId && key != keep);
    await save();
  }

  Future<void> removeAdmin(String adminId) async {
    sessions.removeWhere((_, s) => s.adminId == adminId);
    await save();
  }

  Future<void> _prune() async {
    final before = sessions.length;
    sessions.removeWhere((_, s) => s.expired);
    if (sessions.length != before) await save();
  }
}

class Settings {
  Settings({
    this.signup = false,
    this.approval = false,
    this.maintenance = false,
    this.social = true,
    this.invite = '',
    this.prefixes = '',
    this.smsTemplate = '',
    this.announcement = '',
    this.maxUsers = 50,
    this.backupKeep = 7,
    this.features = const {},
  });

  bool signup;
  bool approval;
  bool maintenance;
  bool social;
  String invite;
  String prefixes;
  String smsTemplate;
  String announcement;
  int maxUsers;
  int backupKeep;
  Map<String, bool> features;

  Map<String, dynamic> toJson() => {
        'signup': signup,
        'approval': approval,
        'maintenance': maintenance,
        'social': social,
        'invite': invite,
        'prefixes': prefixes,
        'smsTemplate': smsTemplate,
        'announcement': announcement,
        'maxUsers': maxUsers,
        'backupKeep': backupKeep,
        'features': features,
      };

  static Settings load(File file, {required bool signup, required String smsTemplate, required int maxUsers}) {
    final s = Settings(signup: signup, smsTemplate: smsTemplate, maxUsers: maxUsers);
    try {
      if (!file.existsSync()) return s;
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map) return s;
      s.signup = data['signup'] as bool? ?? s.signup;
      s.approval = data['approval'] as bool? ?? false;
      s.maintenance = data['maintenance'] as bool? ?? false;
      s.social = data['social'] as bool? ?? true;
      s.invite = data['invite'] as String? ?? '';
      s.prefixes = data['prefixes'] as String? ?? '';
      s.smsTemplate = (data['smsTemplate'] as String?)?.trim().isNotEmpty == true
          ? data['smsTemplate'] as String
          : smsTemplate;
      s.announcement = data['announcement'] as String? ?? '';
      s.maxUsers = data['maxUsers'] as int? ?? maxUsers;
      s.backupKeep = data['backupKeep'] as int? ?? 7;
      final f = data['features'];
      if (f is Map) {
        s.features = {for (final e in f.entries) e.key.toString(): e.value == true};
      }
    } catch (e) {
      stderr.writeln('[admin] settings unreadable: $e');
    }
    return s;
  }

  void save(File file) {
    try {
      file.parent.createSync(recursive: true);
      final tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(toJson()), flush: true);
      tmp.renameSync(file.path);
    } catch (e) {
      stderr.writeln('[admin] settings save: $e');
    }
  }
}

class AuditLog {
  AuditLog(this.file);

  final File file;

  void add({required String admin, required String action, String target = '', String ip = ''}) {
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        '${jsonEncode({
          'ts': DateTime.now().toUtc().toIso8601String(),
          'admin': admin,
          'action': action,
          'target': target,
          'ip': ip,
        })}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (e) {
      stderr.writeln('[admin] audit: $e');
    }
  }

  List<Map<String, dynamic>> tail(int n, {String? action, String? admin}) {
    try {
      if (!file.existsSync()) return const [];
      final lines = file.readAsLinesSync().reversed;
      final out = <Map<String, dynamic>>[];
      for (final line in lines) {
        try {
          final m = jsonDecode(line);
          if (m is! Map) continue;
          if (action != null && action.isNotEmpty && m['action'] != action) continue;
          if (admin != null && admin.isNotEmpty && m['admin'] != admin) continue;
          out.add(m.cast<String, dynamic>());
          if (out.length >= n) break;
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  int count({String? action, String? admin}) {
    var n = 0;
    try {
      if (!file.existsSync()) return 0;
      for (final line in file.readAsLinesSync()) {
        try {
          final m = jsonDecode(line);
          if (m is! Map) continue;
          if (action != null && action.isNotEmpty && m['action'] != action) continue;
          if (admin != null && admin.isNotEmpty && m['admin'] != admin) continue;
          n++;
        } catch (_) {}
      }
    } catch (_) {}
    return n;
  }
}

class AdminNotifications {
  AdminNotifications(this.file);

  final File file;
  final Map<String, Set<String>> read = {};

  Future<void> load() async {
    read.clear();
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map) {
        data.forEach((admin, value) {
          if (value is List) read[admin.toString()] = value.map((e) => e.toString()).toSet();
        });
      }
    } catch (_) {}
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({for (final e in read.entries) e.key: e.value.toList()}), flush: true);
    await tmp.rename(file.path);
  }

  bool isRead(String adminId, String key) => read[adminId]?.contains(key) ?? false;

  Future<void> mark(String adminId, String key) async {
    (read[adminId] ??= {}).add(key);
    await save();
  }

  Future<void> markAll(String adminId, Iterable<String> keys) async {
    (read[adminId] ??= {}).addAll(keys);
    await save();
  }
}

class ActivityLog {
  ActivityLog(this.file);

  final File file;
  final Map<String, Set<String>> usersByDay = {};
  final Map<String, int> requestsByDay = {};
  bool _dirty = false;

  Future<void> load() async {
    usersByDay.clear();
    requestsByDay.clear();
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map) {
        final users = data['users'];
        if (users is Map) {
          users.forEach((day, value) {
            if (value is List) usersByDay[day.toString()] = value.map((e) => e.toString()).toSet();
          });
        }
        final req = data['requests'];
        if (req is Map) {
          req.forEach((day, value) {
            if (value is num) requestsByDay[day.toString()] = value.toInt();
          });
        }
      }
    } catch (_) {}
    _prune();
  }

  static String dayOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void hit(String who) {
    final day = dayOf(DateTime.now());
    (usersByDay[day] ??= {}).add(who);
    requestsByDay[day] = (requestsByDay[day] ?? 0) + 1;
    _dirty = true;
  }

  int activeOn(DateTime d) => usersByDay[dayOf(d)]?.length ?? 0;
  int requestsOn(DateTime d) => requestsByDay[dayOf(d)] ?? 0;

  void _prune() {
    final cut = DateTime.now().subtract(const Duration(days: 90));
    final keep = dayOf(cut);
    usersByDay.removeWhere((k, _) => k.compareTo(keep) < 0);
    requestsByDay.removeWhere((k, _) => k.compareTo(keep) < 0);
  }

  Future<void> flush() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'users': {for (final e in usersByDay.entries) e.key: e.value.toList()},
          'requests': requestsByDay,
        }),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (e) {
      stderr.writeln('[admin] activity: $e');
    }
  }
}

class SmsStore {
  SmsStore(this.file, {this.env});

  final File file;
  final SmsConfig? env;

  String username = '';
  String password = '';
  String from = '';
  String endpoint = SmsConfig.defaultEndpoint;
  String patternId = '';
  bool _loaded = false;

  bool get panelConfigured =>
      username.trim().isNotEmpty && password.trim().isNotEmpty && from.trim().isNotEmpty;

  bool get envConfigured => env?.configured ?? false;

  bool get configured => panelConfigured || envConfigured;

  String get source => panelConfigured ? 'panel' : (envConfigured ? 'env' : 'none');

  String get displayUsername => panelConfigured ? username : (env?.username ?? '');
  String get displayFrom => panelConfigured ? from : (env?.from ?? '');
  String get displayEndpoint => panelConfigured ? endpoint : (env?.endpoint ?? SmsConfig.defaultEndpoint);
  String get displayPattern => panelConfigured ? patternId : (env?.patternId ?? '');

  SmsConfig? get config {
    if (panelConfigured) {
      return SmsConfig(
        username: username.trim(),
        password: password.trim(),
        from: from.trim(),
        endpoint: endpoint.trim().isEmpty ? SmsConfig.defaultEndpoint : endpoint.trim(),
        patternId: patternId.trim(),
      );
    }
    return envConfigured ? env : null;
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map) {
        username = data['username'] as String? ?? '';
        password = data['password'] as String? ?? '';
        from = data['from'] as String? ?? '';
        endpoint = (data['endpoint'] as String?)?.trim().isNotEmpty == true
            ? data['endpoint'] as String
            : SmsConfig.defaultEndpoint;
        patternId = data['patternId'] as String? ?? '';
      }
    } catch (e) {
      stderr.writeln('[sms] config unreadable: $e');
    }
  }

  Future<void> save({
    required String username,
    required String from,
    required String endpoint,
    String? password,
    String patternId = '',
  }) async {
    this.username = username.trim();
    this.from = from.trim();
    if (endpoint.trim().isNotEmpty) this.endpoint = endpoint.trim();
    this.patternId = patternId.trim();
    final pass = password?.trim() ?? '';
    if (pass.isNotEmpty) this.password = pass;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'username': this.username,
        'password': this.password,
        'from': this.from,
        'endpoint': this.endpoint,
        'patternId': this.patternId,
      }),
      flush: true,
    );
    await tmp.rename(file.path);
    try {
      if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
    } catch (_) {}
  }
}

class SmsLogEntry {
  SmsLogEntry({required this.at, required this.phone, required this.ok, this.error, this.purpose = '', this.recId});

  final DateTime at;
  final String phone;
  final bool ok;
  final String? error;
  final String purpose;
  final String? recId;

  Map<String, dynamic> toJson() => {
        'ts': at.toUtc().toIso8601String(),
        'phone': phone,
        'ok': ok,
        if (error != null) 'error': error,
        'purpose': purpose,
        if (recId != null) 'recId': recId,
      };
}

class SmsLog {
  SmsLog(this.file);

  final File file;

  void add(String phone, bool ok, String? error, {String purpose = '', String? recId}) {
    final masked = phone.length < 8 ? '***' : '${phone.substring(0, 4)}***${phone.substring(phone.length - 4)}';
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
          '${jsonEncode(SmsLogEntry(at: DateTime.now(), phone: masked, ok: ok, error: error, purpose: purpose, recId: recId).toJson())}\n',
          mode: FileMode.append,
          flush: true);
    } catch (e) {
      stderr.writeln('[admin] sms log: $e');
    }
  }

  List<Map<String, dynamic>> tail(int n) {
    try {
      if (!file.existsSync()) return const [];
      final lines = file.readAsLinesSync().reversed;
      final out = <Map<String, dynamic>>[];
      for (final line in lines) {
        try {
          final m = jsonDecode(line);
          if (m is Map) out.add(m.cast<String, dynamic>());
          if (out.length >= n) break;
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  int sentToday({bool? ok}) {
    final today = ActivityLog.dayOf(DateTime.now().toUtc());
    var n = 0;
    try {
      if (!file.existsSync()) return 0;
      for (final line in file.readAsLinesSync()) {
        try {
          final m = jsonDecode(line);
          if (m is! Map) continue;
          final ts = m['ts']?.toString() ?? '';
          if (!ts.startsWith(today)) continue;
          if (ok != null && (m['ok'] == true) != ok) continue;
          n++;
        } catch (_) {}
      }
    } catch (_) {}
    return n;
  }
}

class LoggingSms implements SmsTransport {
  LoggingSms(this.inner, this.log, {this.purpose = 'signup'});

  final SmsTransport inner;
  final SmsLog log;
  final String purpose;

  @override
  Future<SmsResult> send(String to, String text, {String? code}) async {
    final result = await inner.send(to, text, code: code);
    log.add(to, result.ok, result.error, purpose: purpose, recId: result.value);
    return result;
  }
}
