import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'server_link.dart';
import 'transport_stub.dart' if (dart.library.js_interop) 'transport_web.dart' as net;

class SocialApi {
  static bool get available => kIsWeb && ServerLink.instance.available;

  static Future<Map<String, dynamic>?> _send(String method, String path, [Map<String, dynamic>? body]) async {
    if (!available) return null;
    final r = await net.send(
      method,
      'api/social/$path',
      body: body == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(body))),
      headers: body == null ? const {} : const {'content-type': 'application/json'},
    );
    if (r.bytes == null) return null;
    try {
      final data = jsonDecode(utf8.decode(r.bytes!));
      return data is Map ? data.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> feed({String? before}) =>
      _send('GET', 'feed?limit=20${before == null ? '' : '&before=${Uri.encodeQueryComponent(before)}'}');

  static Future<Map<String, dynamic>?> people() => _send('GET', 'people');

  static Future<Map<String, dynamic>?> post({
    required String text,
    required String visibility,
    Map<String, dynamic>? summary,
  }) =>
      _send('POST', 'posts', {
        'text': text,
        'kind': summary == null ? 'activity' : 'workout',
        'visibility': visibility,
        'summary': ?summary,
      });

  static Future<Map<String, dynamic>?> react(String id, String emoji) =>
      _send('POST', 'posts/$id/react', {'emoji': emoji});

  static Future<Map<String, dynamic>?> delete(String id) => _send('DELETE', 'posts/$id');

  static Future<Map<String, dynamic>?> follow(String slug, bool on) =>
      _send(on ? 'POST' : 'DELETE', 'follow/$slug');
}
