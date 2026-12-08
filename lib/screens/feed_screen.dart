import 'package:flutter/material.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import '../l10n/l10n.dart';
import '../l10n/social_strings.dart';
import '../services/server/social_api.dart';
import '../state/fit_state.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  final _text = TextEditingController();
  final _social = const SocialText();
  final List<Map<String, dynamic>> _posts = [];
  String _visibility = 'server';
  String? _next;
  bool _loading = true;
  bool _sending = false;
  bool _attach = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    setState(() => _error = null);
    final data = await SocialApi.feed(before: more ? _next : null);
    if (!mounted) return;
    if (data == null) {
      setState(() {
        _loading = false;
        _error = _social.failed;
      });
      return;
    }
    final posts = (data['posts'] as List?)?.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() ?? [];
    setState(() {
      if (!more) _posts.clear();
      _posts.addAll(posts);
      _next = data['next'] as String?;
      _loading = false;
    });
  }

  Map<String, dynamic>? _lastSummary() {
    if (!_attach || fit.sessions.isEmpty) return null;
    final s = fit.sessions.last;
    final sets = s.setCount;
    final volume = s.volume.round();
    final minutes = (s.durationSec / 60).round();
    final parts = <String>[
      if (sets > 0) '$sets ${_social.sets}',
      if (volume > 0) '$volume kg',
      if (minutes > 0) '$minutes ${_social.minutesUnit}',
    ];
    return {
      'title': s.name ?? _social.workout,
      'detail': parts.join(' · '),
    };
  }

  Future<void> _publish() async {
    final text = _text.text.trim();
    final summary = _lastSummary();
    if (text.isEmpty && summary == null) return;
    setState(() => _sending = true);
    final data = await SocialApi.post(text: text, visibility: _visibility, summary: summary);
    if (!mounted) return;
    setState(() => _sending = false);
    if (data == null) {
      _snack(_social.failed);
      return;
    }
    _text.clear();
    setState(() => _attach = false);
    await _load();
  }

  void _snack(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _react(Map<String, dynamic> post, String emoji) async {
    final data = await SocialApi.react(post['id'] as String, emoji);
    if (!mounted || data == null) return;
    final fresh = data['post'];
    if (fresh is Map) {
      final index = _posts.indexWhere((p) => p['id'] == post['id']);
      if (index >= 0) setState(() => _posts[index] = fresh.cast<String, dynamic>());
    }
  }

  Future<void> _delete(Map<String, dynamic> post) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(_social.deleteConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t.cancel)),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(_social.delete)),
        ],
      ),
    );
    if (ok != true) return;
    await SocialApi.delete(post['id'] as String);
    if (mounted) await _load();
  }

  Future<void> _peopleSheet() async {
    final data = await SocialApi.people();
    if (!mounted) return;
    final people = (data?['people'] as List?)?.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() ?? [];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.gc.bg,
      builder: (c) => _PeopleSheet(people: people),
    );
  }

  String _visibilityLabel(String v) => switch (v) {
        'followers' => _social.visFollowers,
        'private' => _social.visPrivate,
        _ => _social.visServer,
      };

  @override
  Widget build(BuildContext context) {
    final gc = context.gc;
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 116),
        children: [
          Row(
            children: [
              IconButton(
                onPressed: () => fit.popRoute(fallback: 'home'),
                icon: Icon(PhosphorIconsRegular.caretLeft, size: 20, color: gc.text),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_social.title, style: AppTheme.f(22, weight: FontWeight.w800, color: gc.text)),
                    Text(_social.subtitle, style: AppTheme.f(11.5, color: gc.textTertiary)),
                  ],
                ),
              ),
              if (SocialApi.available)
                TextButton.icon(
                  onPressed: _peopleSheet,
                  icon: Icon(PhosphorIconsRegular.users, size: 16, color: gc.accent),
                  label: Text(_social.people, style: AppTheme.f(12, weight: FontWeight.w700, color: gc.accent)),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (!SocialApi.available)
            _card(gc, Text(_social.failed, style: AppTheme.f(13, color: gc.textSecondary)))
          else ...[
            _card(
              gc,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _text,
                    maxLines: 4,
                    minLines: 2,
                    maxLength: 500,
                    style: AppTheme.f(14, color: gc.text),
                    decoration: InputDecoration(
                      hintText: _social.composeHint,
                      hintStyle: AppTheme.f(13.5, color: gc.textTertiary),
                      border: InputBorder.none,
                      counterText: '',
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (fit.sessions.isNotEmpty)
                        FilterChip(
                          selected: _attach,
                          onSelected: (v) => setState(() => _attach = v),
                          label: Text(_social.attachLast, style: AppTheme.f(11.5, weight: FontWeight.w600)),
                          avatar: Icon(PhosphorIconsRegular.barbell, size: 14, color: gc.accent),
                        ),
                      PopupMenuButton<String>(
                        tooltip: _social.visibility,
                        onSelected: (v) => setState(() => _visibility = v),
                        itemBuilder: (c) => [
                          for (final v in const ['server', 'followers', 'private'])
                            PopupMenuItem(value: v, child: Text(_visibilityLabel(v))),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(color: gc.bgRaised, borderRadius: BorderRadius.circular(100)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(PhosphorIconsRegular.eye, size: 14, color: gc.textSecondary),
                            const SizedBox(width: 5),
                            Text(_visibilityLabel(_visibility),
                                style: AppTheme.f(11.5, weight: FontWeight.w600, color: gc.textSecondary)),
                          ]),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton(
                      onPressed: _sending ? null : _publish,
                      child: _sending
                          ? const SizedBox(
                              width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : Text(_social.publish),
                    ),
                  ),
                ],
              ),
            ),
            if (_loading)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              _card(
                gc,
                Column(
                  children: [
                    Text(_error!, style: AppTheme.f(13, color: gc.textSecondary)),
                    TextButton(onPressed: _load, child: Text(_social.retry)),
                  ],
                ),
              )
            else if (_posts.isEmpty)
              _card(gc, Text(_social.empty, style: AppTheme.f(13, color: gc.textSecondary)))
            else
              for (final post in _posts) _postCard(gc, post),
            if (_next != null && !_loading)
              TextButton(onPressed: () => _load(more: true), child: Text(_social.retry)),
          ],
        ],
      ),
    );
  }

  Widget _card(GymColors gc, Widget child) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: gc.bgRaised,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: gc.border.withValues(alpha: 0.5)),
        ),
        child: child,
      );

  Widget _postCard(GymColors gc, Map<String, dynamic> post) {
    final name = (post['name'] ?? '').toString();
    final author = (post['author'] ?? '').toString();
    final text = (post['text'] ?? '').toString();
    final summary = post['summary'] is Map ? (post['summary'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final reactions = post['reactions'] is Map ? (post['reactions'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final reacted = (post['reacted'] as List?)?.map((e) => e.toString()).toSet() ?? <String>{};
    final mine = post['mine'] == true;
    final created = DateTime.tryParse(post['createdAt']?.toString() ?? '') ?? DateTime.now();
    return _card(
      gc,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: gc.accent.withValues(alpha: 0.15),
                child: Text(name.isEmpty ? '?' : name.characters.first,
                    style: AppTheme.f(13, weight: FontWeight.w800, color: gc.accent)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: AppTheme.f(13.5, weight: FontWeight.w700, color: gc.text)),
                    Text('@$author · ${_ago(created)}', style: AppTheme.f(10.5, color: gc.textTertiary)),
                  ],
                ),
              ),
              if (mine)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _delete(post),
                  icon: Icon(PhosphorIconsRegular.trash, size: 16, color: gc.textTertiary),
                ),
            ],
          ),
          if (text.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(text, style: AppTheme.f(13.5, height: 1.65, color: gc.text)),
          ],
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(color: gc.accent.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(12)),
              child: Row(
                children: [
                  Icon(PhosphorIconsRegular.barbell, size: 15, color: gc.accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text((summary['title'] ?? '').toString(),
                            style: AppTheme.f(12, weight: FontWeight.w700, color: gc.text)),
                        if ((summary['detail'] ?? '').toString().isNotEmpty)
                          Text(summary['detail'].toString(),
                              style: AppTheme.f(10.5, color: gc.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              for (final entry in const {'heart': '❤️', 'fire': '🔥', 'clap': '👏'}.entries)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(100),
                    onTap: () => _react(post, entry.key),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                      decoration: BoxDecoration(
                        color: reacted.contains(entry.key)
                            ? gc.accent.withValues(alpha: 0.15)
                            : gc.bg.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(100),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(entry.value, style: const TextStyle(fontSize: 12)),
                        const SizedBox(width: 4),
                        Text('${reactions[entry.key] ?? 0}',
                            style: AppTheme.f(10.5, weight: FontWeight.w700, color: gc.textSecondary)),
                      ]),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _ago(DateTime at) {
    final d = DateTime.now().difference(at.toLocal());
    if (d.inMinutes < 1) return _social.justNow;
    if (d.inHours < 1) return '${d.inMinutes} ${_social.minutesUnit}';
    if (d.inDays < 1) return '${d.inHours} ${_social.hours}';
    return '${d.inDays} ${_social.days}';
  }
}

class _PeopleSheet extends StatelessWidget {
  const _PeopleSheet({required this.people});

  final List<Map<String, dynamic>> people;

  @override
  Widget build(BuildContext context) {
    final gc = context.gc;
    final social = const SocialText();
    final state = _PeopleState(people);
    return StatefulBuilder(
      builder: (context, setState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 36, height: 4, decoration: BoxDecoration(color: gc.border, borderRadius: BorderRadius.circular(4)))),
              const SizedBox(height: 14),
              Text(social.people, style: AppTheme.f(17, weight: FontWeight.w800, color: gc.text)),
              const SizedBox(height: 10),
              if (state.people.isEmpty)
                Text(social.noPeople, style: AppTheme.f(13, color: gc.textSecondary))
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: state.people.length,
                    separatorBuilder: (_, _) => Divider(color: gc.border.withValues(alpha: 0.5), height: 1),
                    itemBuilder: (c, i) {
                      final p = state.people[i];
                      final following = p['following'] == true;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          backgroundColor: gc.accent.withValues(alpha: 0.15),
                          child: Text((p['name'] ?? '?').toString().characters.first,
                              style: AppTheme.f(13, weight: FontWeight.w800, color: gc.accent)),
                        ),
                        title: Text((p['name'] ?? '').toString(), style: AppTheme.f(13.5, weight: FontWeight.w600, color: gc.text)),
                        subtitle: Text('@${p['slug']}', style: AppTheme.f(11, color: gc.textTertiary)),
                        trailing: TextButton(
                          onPressed: () async {
                            final on = !following;
                            await SocialApi.follow(p['slug'].toString(), on);
                            setState(() => p['following'] = on);
                          },
                          child: Text(following ? social.unfollow : social.follow),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PeopleState {
  _PeopleState(this.people);

  final List<Map<String, dynamic>> people;
}
