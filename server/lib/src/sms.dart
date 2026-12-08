import 'dart:async';
import 'dart:convert';
import 'dart:io';

abstract class SmsTransport {
  Future<SmsResult> send(String to, String text, {String? code});
}

class SmsConfig {
  const SmsConfig({
    required this.username,
    required this.password,
    required this.from,
    this.endpoint = defaultEndpoint,
    this.patternId = '',
    this.dry = false,
  });

  static const defaultEndpoint = 'https://rest.payamak-panel.com/api/SendSMS/SendSMS';

  final String username;
  final String password;
  final String from;
  final String endpoint;
  final String patternId;
  final bool dry;

  bool get patternMode => patternId.trim().isNotEmpty;

  bool get configured =>
      dry || (username.isNotEmpty && password.isNotEmpty && (from.isNotEmpty || patternMode));

  Map<String, String> payload(String to, String text) => {
        'username': username,
        'password': password,
        'from': from,
        'to': to,
        'text': text,
        'isflash': 'false',
      };

  String get _base {
    if (endpoint.endsWith('/')) return endpoint;
    final cut = endpoint.lastIndexOf('/');
    return cut < 0 ? endpoint : endpoint.substring(0, cut + 1);
  }

  String get creditEndpoint => '${_base}GetCredit';
  String get deliveryEndpoint => '${_base}GetDeliveries';
  String get patternEndpoint => '${_base}BaseServiceNumber';

  Map<String, String> patternPayload(String to, String code) => {
        'username': username,
        'password': password,
        'to': to,
        'text': code,
        'bodyId': patternId,
      };
}

class SmsResult {
  const SmsResult.ok([this.value]) : ok = true, error = null;

  const SmsResult.fail(this.error, {this.value}) : ok = false;

  final bool ok;
  final String? error;
  final String? value;
}

class SmsProbe {
  const SmsProbe({required this.ok, this.credit, this.error});

  final bool ok;
  final num? credit;
  final String? error;
}

class SmsDelivery {
  const SmsDelivery({required this.ok, this.status, this.error});

  final bool ok;
  final String? status;
  final String? error;
}

class MelliPayamakSms implements SmsTransport {
  MelliPayamakSms(this.config);

  final SmsConfig config;

  @override
  Future<SmsResult> send(String to, String text, {String? code}) async {
    if (config.dry) {
      stderr.writeln('[sms dry] $to: $text');
      return const SmsResult.ok();
    }
    final parsed = config.patternMode
        ? (code == null || code.isEmpty
            ? const _Parsed(ok: false, error: '-5')
            : await _post(config.patternEndpoint, config.patternPayload(to, code)))
        : await _post(config.endpoint, config.payload(to, text));
    if (parsed == null) return const SmsResult.fail('network');
    if (!parsed.ok) {
      stderr.writeln('[sms] rejected: ${parsed.error}');
      return SmsResult.fail(parsed.error ?? 'rejected');
    }
    return SmsResult.ok(parsed.value);
  }

  Future<SmsResult> sendPattern(String to, String code) async {
    if (!config.patternMode) return const SmsResult.fail('-5');
    final parsed = await _post(config.patternEndpoint, config.patternPayload(to, code));
    if (parsed == null) return const SmsResult.fail('network');
    if (!parsed.ok) return SmsResult.fail(parsed.error ?? 'rejected');
    return SmsResult.ok(parsed.value);
  }

  Future<SmsResult> sendTest(String to, String text) async {
    if (config.dry) {
      stderr.writeln('[sms dry test] $to: $text');
      return const SmsResult.ok();
    }
    final parsed = await _post(config.endpoint, config.payload(to, text));
    if (parsed == null) return const SmsResult.fail('network');
    if (!parsed.ok) return SmsResult.fail(parsed.error ?? 'rejected');
    return SmsResult.ok(parsed.value);
  }

  Future<SmsProbe> probe() async {
    if (config.dry) return const SmsProbe(ok: true);
    if (!config.configured) return const SmsProbe(ok: false, error: 'not configured');
    final parsed = await _post(config.creditEndpoint, {
      'username': config.username,
      'password': config.password,
    });
    if (parsed == null) return const SmsProbe(ok: false, error: 'network');
    if (!parsed.ok) return SmsProbe(ok: false, error: parsed.error ?? 'rejected');
    return SmsProbe(ok: true, credit: num.tryParse(parsed.value ?? '') ?? 0);
  }

  Future<SmsDelivery> delivery(String recId) async {
    if (config.dry) return const SmsDelivery(ok: false, error: 'dry');
    final parsed = await _post(config.deliveryEndpoint, {
      'username': config.username,
      'password': config.password,
      'recId': recId,
    });
    if (parsed == null) return const SmsDelivery(ok: false, error: 'network');
    if (!parsed.ok) return SmsDelivery(ok: false, error: parsed.error ?? 'rejected');
    return SmsDelivery(ok: true, status: parsed.value);
  }

  Future<num?> credit() async => (await probe()).credit;

  Future<_Parsed?> _post(String url, Map<String, String> payload) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(Uri(queryParameters: payload).query);
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode != HttpStatus.ok) {
        stderr.writeln('[sms] http ${res.statusCode}');
        return _Parsed(ok: false, error: 'http ${res.statusCode}');
      }
      return _parse(body);
    } on SocketException catch (e) {
      stderr.writeln('[sms] network: ${e.message}');
      return const _Parsed(ok: false, error: 'network');
    } on TimeoutException {
      stderr.writeln('[sms] timeout');
      return const _Parsed(ok: false, error: 'timeout');
    } catch (e) {
      stderr.writeln('[sms] error: $e');
      return const _Parsed(ok: false, error: 'error');
    } finally {
      client.close(force: true);
    }
  }

  static _Parsed _parse(String body) {
    final text = body.trim();
    final asNumber = num.tryParse(text);
    if (asNumber != null) {
      return asNumber > 0 ? _Parsed(ok: true, value: text) : const _Parsed(ok: false, error: 'rejected');
    }
    if (text.toLowerCase() == 'true') return const _Parsed(ok: true);
    try {
      final data = jsonDecode(text);
      if (data is bool) return _Parsed(ok: data);
      if (data is Map) {
        final status = data['RetStatus'] ?? data['retStatus'] ?? data['Status'];
        final value = data['Value'] ?? data['value'];
        final message = data['StrRetStatus'] ?? data['Message'] ?? data['message'];
        final ok = switch (status) {
          num n => n.toInt() == 1,
          String s => int.tryParse(s) == 1 || s.toLowerCase() == 'ok',
          _ => value is num ? value > 0 : false,
        };
        final out = value?.toString();
        if (ok) return _Parsed(ok: true, value: out);
        final msg = message?.toString().trim() ?? '';
        final code = num.tryParse(out ?? '');
        if (msg.isEmpty || int.tryParse(msg) != null) {
          if (code != null && code < 0) return _Parsed(ok: false, error: out);
        }
        return _Parsed(ok: false, error: msg.isNotEmpty ? msg : (out ?? 'rejected'));
      }
    } catch (_) {}
    return const _Parsed(ok: false, error: 'unexpected response');
  }
}

class _Parsed {
  const _Parsed({required this.ok, this.value, this.error});

  final bool ok;
  final String? value;
  final String? error;
}
