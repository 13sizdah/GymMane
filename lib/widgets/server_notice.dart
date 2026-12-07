import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import '../l10n/l10n.dart';
import '../services/local_store.dart';
import '../services/server/server_link.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

class ServerNotice extends StatefulWidget {
  const ServerNotice({super.key, this.bottom = 14});

  final double bottom;

  @override
  State<ServerNotice> createState() => _ServerNoticeState();
}

class _ServerNoticeState extends State<ServerNotice> {
  String _text = '';

  @override
  void initState() {
    super.initState();
    if (kIsWeb) _load();
  }

  Future<void> _load() async {
    if (!ServerLink.instance.available) return;
    final info = await ServerLink.instance.info();
    final text = (info?['announcement'] as String? ?? '').trim();
    if (!mounted || text.isEmpty) return;
    if (Store.instance.note('notice_seen') == text) return;
    setState(() => _text = text);
  }

  void _dismiss() {
    Store.instance.setNote('notice_seen', _text);
    setState(() => _text = '');
  }

  @override
  Widget build(BuildContext context) {
    if (_text.isEmpty) return const SizedBox.shrink();
    final gc = context.gc;
    return Padding(
      padding: EdgeInsets.only(bottom: widget.bottom),
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 8, 12),
        decoration: BoxDecoration(
          color: gc.accentSoft,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: gc.accent.withValues(alpha: 0.22)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(PhosphorIconsRegular.megaphone, size: 20, color: gc.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _text,
                style: AppTheme.s(13, weight: FontWeight.w600, color: gc.text, height: 1.5),
              ),
            ),
            IconButton(
              onPressed: _dismiss,
              icon: Icon(PhosphorIconsRegular.x, size: 18, color: gc.textSecondary),
              tooltip: t.cancel,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            ),
          ],
        ),
      ),
    );
  }
}
