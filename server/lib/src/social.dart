import 'dart:convert';
import 'dart:io';
import 'dart:math';

class SocialPost {
  SocialPost({
    required this.id,
    required this.author,
    required this.name,
    required this.text,
    required this.kind,
    required this.summary,
    required this.visibility,
    required this.createdAt,
    Map<String, List<String>>? reactions,
  }) : reactions = reactions ?? {};

  final String id;
  final String author;
  final String name;
  final String text;
  final String kind;
  final Map<String, dynamic> summary;
  final String visibility;
  final DateTime createdAt;
  final Map<String, List<String>> reactions;

  bool get visibleToServer => visibility == 'server';
  bool get visibleToFollowers => visibility == 'followers';

  int reactionCount(String emoji) => reactions[emoji]?.length ?? 0;

  bool reacted(String emoji, String slug) => reactions[emoji]?.contains(slug) ?? false;

  bool toggleReaction(String emoji, String slug) {
    final list = reactions[emoji] ??= [];
    if (list.contains(slug)) {
      list.remove(slug);
      if (list.isEmpty) reactions.remove(emoji);
      return false;
    }
    list.add(slug);
    return true;
  }

  Map<String, dynamic> toJson({String? viewer}) => {
        'id': id,
        'author': author,
        'name': name,
        'text': text,
        'kind': kind,
        'summary': summary,
        'visibility': visibility,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'reactions': {for (final e in reactions.entries) e.key: e.value.length},
        if (viewer != null) 'reacted': [for (final e in reactions.entries) if (e.value.contains(viewer)) e.key],
        if (viewer != null) 'mine': author == viewer,
      };

  Map<String, dynamic> toStore() => {
        'id': id,
        'author': author,
        'name': name,
        'text': text,
        'kind': kind,
        'summary': summary,
        'visibility': visibility,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'reactions': reactions,
      };

  static SocialPost? fromStore(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final author = raw['author'];
    final name = raw['name'];
    final text = raw['text'];
    final visibility = raw['visibility'];
    final createdAt = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    if (id is! String || author is! String || name is! String || text is! String || visibility is! String || createdAt == null) {
      return null;
    }
    final reactions = <String, List<String>>{};
    final stored = raw['reactions'];
    if (stored is Map) {
      stored.forEach((emoji, users) {
        if (users is List) reactions[emoji.toString()] = users.map((e) => e.toString()).toList();
      });
    }
    return SocialPost(
      id: id,
      author: author,
      name: name,
      text: text,
      kind: raw['kind']?.toString() ?? 'activity',
      summary: (raw['summary'] as Map?)?.cast<String, dynamic>() ?? const {},
      visibility: visibility,
      createdAt: createdAt,
      reactions: reactions,
    );
  }
}

class SocialStore {
  SocialStore(this.dir);

  final Directory dir;
  final List<SocialPost> posts = [];
  final Map<String, Set<String>> follows = {};
  final Random _random = Random.secure();

  File get _postsFile => File('${dir.path}/posts.json');
  File get _followsFile => File('${dir.path}/follows.json');

  static const visibilities = {'server', 'followers', 'private'};
  static const maxPosts = 2000;
  static const maxText = 500;

  Future<void> load() async {
    posts.clear();
    follows.clear();
    await dir.create(recursive: true);
    try {
      if (await _postsFile.exists()) {
        final data = jsonDecode(await _postsFile.readAsString());
        if (data is List) posts.addAll(data.map(SocialPost.fromStore).whereType<SocialPost>());
      }
    } catch (e) {
      stderr.writeln('[social] posts unreadable: $e');
    }
    try {
      if (await _followsFile.exists()) {
        final data = jsonDecode(await _followsFile.readAsString());
        if (data is Map) {
          data.forEach((k, v) {
            if (v is List) follows[k.toString()] = v.map((e) => e.toString()).toSet();
          });
        }
      }
    } catch (e) {
      stderr.writeln('[social] follows unreadable: $e');
    }
  }

  Future<void> _savePosts() async {
    if (posts.length > maxPosts) posts.removeRange(0, posts.length - maxPosts);
    final tmp = File('${_postsFile.path}.tmp');
    await tmp.writeAsString(jsonEncode([for (final p in posts) p.toStore()]), flush: true);
    await tmp.rename(_postsFile.path);
  }

  Future<void> _saveFollows() async {
    final tmp = File('${_followsFile.path}.tmp');
    await tmp.writeAsString(jsonEncode({for (final e in follows.entries) e.key: e.value.toList()}), flush: true);
    await tmp.rename(_followsFile.path);
  }

  bool isFollowing(String a, String b) => follows[a]?.contains(b) ?? false;

  int followerCount(String slug) => follows.values.where((s) => s.contains(slug)).length;

  String _id() => List.generate(12, (_) => _random.nextInt(16).toRadixString(16)).join();

  Future<SocialPost> add({
    required String author,
    required String name,
    required String text,
    required String kind,
    required Map<String, dynamic> summary,
    required String visibility,
  }) async {
    final clean = text.replaceAll(RegExp(r'[\x00-\x1f<>]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final post = SocialPost(
      id: _id(),
      author: author,
      name: name,
      text: clean.length > maxText ? clean.substring(0, maxText) : clean,
      kind: kind,
      summary: summary,
      visibility: visibilities.contains(visibility) ? visibility : 'server',
      createdAt: DateTime.now().toUtc(),
    );
    posts.add(post);
    await _savePosts();
    return post;
  }

  Future<bool> remove(String id) async {
    final before = posts.length;
    posts.removeWhere((p) => p.id == id);
    if (posts.length == before) return false;
    await _savePosts();
    return true;
  }

  Future<bool> toggleReaction(String id, String slug, String emoji) async {
    final post = byId(id);
    if (post == null) return false;
    post.toggleReaction(emoji, slug);
    await _savePosts();
    return true;
  }

  SocialPost? byId(String id) {
    for (final p in posts) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<bool> follow(String viewer, String target, {required bool on}) async {
    final set = follows[viewer] ??= {};
    final changed = on ? set.add(target) : set.remove(target);
    if (changed) await _saveFollows();
    return changed;
  }

  bool canSee(String viewer, SocialPost post) {
    if (post.author == viewer) return true;
    return switch (post.visibility) {
      'server' => true,
      'followers' => isFollowing(post.author, viewer) || isFollowing(viewer, post.author),
      _ => false,
    };
  }

  List<SocialPost> feedFor(String viewer, {DateTime? before, int limit = 20}) {
    final all = posts.where((p) => canSee(viewer, p)).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return all.where((p) => before == null || p.createdAt.isBefore(before)).take(limit).toList();
  }
}
