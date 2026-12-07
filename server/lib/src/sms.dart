import 'dart:async';
import 'dart:convert';
import 'dart:io';

abstract class SmsTransport {
  Future<SmsResult> send(String to, String text);
}

class SmsConfig {
  const SmsConfig({
    required this.username,
    required this.password,
    required this.from,
    this.endpoint = defaultEndpoint,
    this.dry = false,
  });

  static const defaultEndpoint = 'https://rest.payamak-panel.com/api/SendSMS/SendSMS';

  final String username;
  final String password;
  final String from;
  final String endpoint;
  final bool dry;

  bool get configured => dry || (username.isNotEmpty && password.isNotEmpty && from.isNotEmpty);

  Map<String, String> payload(String to, String text) => {
        'username': username,
        'password': password,
        'from': from,
        'to': to,
        'text': text,
        'isflash': 'false',
      };
}

class SmsResult {
  const SmsResult.ok() : ok = true, error = null;
  const SmsResult.fail(this.error) : ok = false;

  final bool ok;
  final String? error;
}

class MelliPayamakSms implements SmsTransport {
  MelliPayamakSms(this.config);

  final SmsConfig config;

  @override
  Future<SmsResult> send(String to, String text) async {
    if (config.dry) {
      stderr.writeln('[sms dry] $to: $text');
      return const SmsResult.ok();
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse(config.endpoint));
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(Uri(queryParameters: config.payload(to, text)).query);
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode != HttpStatus.ok) {
        stderr.writeln('[sms] http ${res.statusCode}');
        return const SmsResult.fail('http');
      }
      if (_isSuccess(body)) return const SmsResult.ok();
      stderr.writeln('[sms] rejected: $body');
      return const SmsResult.fail('rejected');
    } on SocketException catch (e) {
      stderr.writeln('[sms] network: ${e.message}');
      return const SmsResult.fail('network');
    } on TimeoutException {
      stderr.writeln('[sms] timeout');
      return const SmsResult.fail('timeout');
    } catch (e) {
      stderr.writeln('[sms] error: $e');
      return const SmsResult.fail('error');
    } finally {
      client.close(force: true);
    }
  }

  Future<num?> credit() async {
    if (config.dry) return null;
    final base = config.endpoint.endsWith('/')
        ? config.endpoint
        : config.endpoint.substring(0, config.endpoint.lastIndexOf('/') + 1);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse('${base}GetCredit'));
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.write(Uri(queryParameters: {'username': config.username, 'password': config.password}).query);
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode != HttpStatus.ok) return null;
      final direct = num.tryParse(body.trim());
      if (direct != null) return direct;
      final data = jsonDecode(body);
      if (data is Map) {
        final value = data['Value'] ?? data['Credit'] ?? data['value'];
        if (value is num) return value;
        if (value is String) return num.tryParse(value);
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return null;
  }

  static bool _isSuccess(String body) {
    final text = body.trim();
    final asNumber = int.tryParse(text);
    if (asNumber != null) return asNumber > 0;
    if (text.toLowerCase() == 'true') return true;
    try {
      final data = jsonDecode(text);
      if (data is Map) {
        final status = data['RetStatus'] ?? data['retStatus'] ?? data['Status'];
        if (status is num) return status.toInt() == 1;
        if (status is String) {
          final n = int.tryParse(status);
          if (n != null) return n == 1;
          return status.toLowerCase() == 'ok';
        }
        final value = data['Value'];
        if (value is num) return value > 0;
        if (value is String) return (int.tryParse(value) ?? 0) > 0;
      }
      if (data is bool) return data;
    } catch (_) {}
    return false;
  }
}
