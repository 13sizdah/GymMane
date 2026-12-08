import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'sms.dart';

class User {
  User({
    required this.phone,
    required this.name,
    required this.slug,
    required this.secret,
    required this.createdAt,
    DateTime? lastLogin,
    this.disabled = false,
    this.pending = false,
  }) : lastLogin = lastLogin ?? createdAt;

  final String phone;
  String name;
  final String slug;
  String secret;
  final DateTime createdAt;
  DateTime lastLogin;
  bool disabled;
  bool pending;

  Map<String, dynamic> toJson() => {
        'phone': phone,
        'name': name,
        'slug': slug,
        'secret': secret,
        'createdAt': createdAt.toIso8601String(),
        'lastLogin': lastLogin.toIso8601String(),
        'disabled': disabled,
        'pending': pending,
      };

  static User? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final phone = raw['phone'];
    final name = raw['name'];
    final slug = raw['slug'];
    final secret = raw['secret'];
    if (phone is! String || name is! String || slug is! String || secret is! String) return null;
    if (normalizePhone(phone) != phone || slug.isEmpty || secret.isEmpty) return null;
    final created = DateTime.tryParse(raw['createdAt'] as String? ?? '') ?? DateTime.now();
    final last = DateTime.tryParse(raw['lastLogin'] as String? ?? '');
    return User(
      phone: phone,
      name: name,
      slug: slug,
      secret: secret,
      createdAt: created,
      lastLogin: last,
      disabled: raw['disabled'] == true,
      pending: raw['pending'] == true,
    );
  }
}

class UserStore {
  UserStore(this.file);

  final File file;
  final Map<String, User> byPhone = {};
  final Map<String, User> bySlug = {};
  final Set<String> taken = {};

  List<User> get all => byPhone.values.toList(growable: false);

  Future<void> load() async {
    byPhone.clear();
    bySlug.clear();
    if (!await file.exists()) return;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is List) {
        for (final raw in data) {
          final user = User.fromJson(raw);
          if (user == null || byPhone.containsKey(user.phone) || bySlug.containsKey(user.slug)) continue;
          byPhone[user.phone] = user;
          bySlug[user.slug] = user;
          taken.add(user.slug);
        }
      }
    } catch (e) {
      stderr.writeln('[signup] users.json unreadable: $e');
    }
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode([for (final u in byPhone.values) u.toJson()]), flush: true);
    await tmp.rename(file.path);
  }

  User? byPhoneOrNull(String phone) => byPhone[phone];

  Future<User> create(String phone, String name, {String? slug}) async {
    var chosen = (slug ?? '').trim();
    if (chosen.isEmpty) {
      chosen = _slug();
      while (taken.contains(chosen)) {
        chosen = _slug();
      }
    } else if (taken.contains(chosen)) {
      throw StateError('slug taken');
    }
    final resolved = chosen;
    final user = User(
      phone: phone,
      name: _label(name, phone),
      slug: resolved,
      secret: _secret(),
      createdAt: DateTime.now(),
    );
    byPhone[phone] = user;
    bySlug[resolved] = user;
    taken.add(resolved);
    await save();
    return user;
  }

  Future<void> setPending(User user, bool pending) async {
    user.pending = pending;
    await save();
  }

  Future<void> setDisabled(User user, bool disabled) async {
    user.disabled = disabled;
    await save();
  }

  Future<void> rename(User user, String name) async {
    user.name = _label(name, user.phone);
    await save();
  }

  Future<void> remove(User user) async {
    byPhone.remove(user.phone);
    bySlug.remove(user.slug);
    taken.remove(user.slug);
    await save();
  }

  Future<String> rotateSecret(User user) async {
    user.secret = _secret();
    await save();
    return user.secret;
  }

  Future<void> touch(User user) async {
    user.lastLogin = DateTime.now();
    await save();
  }

  static String _label(String name, String phone) {
    final clean = name
        .replaceAll(RegExp(r'[\x00-\x1f<>]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) return 'کاربر ${maskPhone(phone)}';
    return clean.length <= 40 ? clean : clean.substring(0, 40);
  }

  static String _slug() {
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final random = Random.secure();
    final out = StringBuffer('u');
    for (var i = 0; i < 7; i++) {
      out.write(alphabet[random.nextInt(alphabet.length)]);
    }
    return out.toString();
  }

  static String _secret() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(32, (_) => random.nextInt(256))).replaceAll('=', '');
  }
}

class SignupError {
  const SignupError._(this.id);
  final String id;
  static const phone = SignupError._('phone');
  static const wait = SignupError._('wait');
  static const busy = SignupError._('busy');
  static const send = SignupError._('send');
  static const code = SignupError._('code');
  static const expired = SignupError._('expired');
  static const attempts = SignupError._('attempts');
  static const closed = SignupError._('closed');
  static const disabled = SignupError._('disabled');
  static const pending = SignupError._('pending');
}

class RequestResult {
  const RequestResult.ok(this.phone) : error = null;
  const RequestResult.fail(this.error) : phone = null;
  bool get ok => error == null;
  final String? phone;
  final SignupError? error;
}

class VerifyResult {
  const VerifyResult.ok(this.phone, this.user) : error = null;
  const VerifyResult.fail(this.error) : phone = null, user = null;
  bool get ok => error == null;
  final String? phone;
  final User? user;
  final SignupError? error;
}

class _Otp {
  _Otp(this.hash, this.salt, this.expires, this.sentAt);

  final String hash;
  final String salt;
  final DateTime expires;
  DateTime sentAt;
  int attempts = 0;
}

class SignupService {
  SignupService({
    required this.users,
    required this.sms,
    this.maxUsers = 50,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final UserStore users;
  SmsTransport sms;
  int maxUsers;
  final DateTime Function() clock;

  static const codeTtl = Duration(minutes: 2);
  static const resendAfter = Duration(seconds: 60);
  static const maxSendsPerPhone = 5;
  static const maxSendsPerIp = 20;
  static const maxAttempts = 6;

  final Map<String, _Otp> _otps = {};
  final Map<String, List<DateTime>> _ipSends = {};
  final Map<String, List<DateTime>> _phoneSends = {};

  Future<RequestResult> request(String rawPhone, String ip, {required String template}) async {
    if (users.byPhone.length >= maxUsers) return const RequestResult.fail(SignupError.closed);
    final phone = normalizePhone(rawPhone);
    if (phone == null) return const RequestResult.fail(SignupError.phone);
    final now = clock();
    final ipHits = _recent(_ipSends, ip, now);
    if (ipHits >= maxSendsPerIp) return const RequestResult.fail(SignupError.busy);
    final phoneHits = _recent(_phoneSends, phone, now);
    if (phoneHits >= maxSendsPerPhone) return const RequestResult.fail(SignupError.busy);
    final existing = _otps[phone];
    if (existing != null && now.difference(existing.sentAt) < resendAfter) {
      return const RequestResult.fail(SignupError.wait);
    }
    final code = _code();
    final salt = _salt();
    final sent = await sms.send(phone, template.replaceAll('{code}', code), code: code);
    if (!sent.ok) return const RequestResult.fail(SignupError.send);
    _otps[phone] = _Otp(_hash(code, salt), salt, now.add(codeTtl), now);
    _record(_ipSends, ip, now);
    _record(_phoneSends, phone, now);
    return RequestResult.ok(phone);
  }

  VerifyResult verify(String rawPhone, String rawCode) {
    final phone = normalizePhone(rawPhone);
    if (phone == null) return const VerifyResult.fail(SignupError.phone);
    if (users.byPhone[phone]?.disabled ?? false) return const VerifyResult.fail(SignupError.disabled);
    if (users.byPhone[phone]?.pending ?? false) return const VerifyResult.fail(SignupError.pending);
    final code = _normalizeDigits(rawCode).trim();
    final otp = _otps[phone];
    if (otp == null) return const VerifyResult.fail(SignupError.code);
    if (clock().isAfter(otp.expires)) {
      _otps.remove(phone);
      return const VerifyResult.fail(SignupError.expired);
    }
    otp.attempts++;
    if (otp.attempts > maxAttempts) {
      _otps.remove(phone);
      return const VerifyResult.fail(SignupError.attempts);
    }
    if (!_same(_hash(code, otp.salt), otp.hash)) return const VerifyResult.fail(SignupError.code);
    _otps.remove(phone);
    return VerifyResult.ok(phone, users.byPhone[phone]);
  }

  int _recent(Map<String, List<DateTime>> map, String key, DateTime now) {
    final list = map[key];
    if (list == null) return 0;
    final horizon = now.subtract(const Duration(hours: 1));
    list.removeWhere((at) => at.isBefore(horizon));
    return list.length;
  }

  void _record(Map<String, List<DateTime>> map, String key, DateTime now) {
    (map[key] ??= []).add(now);
  }

  static String _code() {
    final random = Random.secure();
    return List<int>.generate(6, (_) => random.nextInt(10)).join();
  }

  static String _salt() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(16, (_) => random.nextInt(256)));
  }

  static String _hash(String code, String salt) =>
      sha256.convert(utf8.encode('$salt:$code')).toString();

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}

const _persianDigits = '۰۱۲۳۴۵۶۷۸۹';
const _arabicDigits = '٠١٢٣٤٥٦٧٨٩';

String _normalizeDigits(String input) {
  final out = StringBuffer();
  for (final ch in input.split('')) {
    final p = _persianDigits.indexOf(ch);
    if (p >= 0) {
      out.write(p);
      continue;
    }
    final a = _arabicDigits.indexOf(ch);
    if (a >= 0) {
      out.write(a);
      continue;
    }
    out.write(ch);
  }
  return out.toString();
}

String? normalizePhone(String raw) {
  var text = _normalizeDigits(raw).trim();
  if (text.isEmpty) return null;
  text = text.replaceAll(RegExp(r'[\s()\-.]'), '');
  if (text.startsWith('+98')) text = '0${text.substring(3)}';
  if (text.startsWith('0098')) text = '0${text.substring(4)}';
  if (text.startsWith('98') && text.length == 12) text = '0${text.substring(2)}';
  if (text.length == 10 && text.startsWith('9')) text = '0$text';
  if (!RegExp(r'^09\d{9}$').hasMatch(text)) return null;
  return text;
}

String maskPhone(String phone) {
  if (phone.length < 8) return '***';
  return '${phone.substring(0, 4)}***${phone.substring(phone.length - 4)}';
}
