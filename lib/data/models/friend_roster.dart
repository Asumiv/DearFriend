import 'dart:convert';

/// Personal filing details; not persona traits or instructions for the model.
/// Revision zero means an old client or a friend with no annotations yet.
class FriendRoster {
  const FriendRoster({this.pinned = false, this.archived = false,
    this.muted = false, this.group = '', this.note = '', this.tags = const [],
    this.rank, this.revision = 0});

  final bool pinned, archived, muted;
  final String group, note;
  final List<String> tags;
  final int? rank;
  final int revision;
  bool get quiet => archived || muted;

  FriendRoster copyWith({bool? pinned, bool? archived, bool? muted, String? group,
    String? note, Iterable<String>? tags, int? rank, int? revision}) => FriendRoster(
    pinned: pinned ?? this.pinned, archived: archived ?? this.archived,
    muted: muted ?? this.muted, group: group?.trim() ?? this.group,
    note: note?.trim() ?? this.note, rank: rank ?? this.rank, revision: revision ?? this.revision,
    tags: tags == null ? this.tags : List.unmodifiable(tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toSet()),
  );

  Map<String, dynamic> toJson() => {'revision': revision, 'pinned': pinned,
    'archived': archived, 'muted': muted, 'group': group, 'note': note,
    'tags': tags, 'rank': ?rank};

  static FriendRoster fromJson(Object? value) {
    if (value is! Map || value['revision'] is! int || (value['revision'] as int) <= 0) {
      return const FriendRoster();
    }
    String field(String key) => value[key] is String ? (value[key] as String).trim() : '';
    return FriendRoster(
      revision: value['revision'] as int, pinned: value['pinned'] == true,
      archived: value['archived'] == true, muted: value['muted'] == true,
      group: field('group'), note: field('note'), rank: value['rank'] is int ? value['rank'] as int : null,
      tags: value['tags'] is List ? List.unmodifiable((value['tags'] as List).whereType<String>()
        .map((t) => t.trim()).where((t) => t.isNotEmpty).toSet()) : const [],
    );
  }

  static FriendRoster fromStorage(Object? raw) {
    if (raw is! String || raw.isEmpty) return const FriendRoster();
    try { return fromJson(jsonDecode(raw)); } on FormatException { return const FriendRoster(); }
  }
}
