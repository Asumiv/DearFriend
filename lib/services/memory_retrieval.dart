import 'dart:convert';

import '../data/models/memory_item.dart';
import 'token_estimator.dart';

/// Local, deterministic retrieval; nothing in the index is sent to a service.
class MemoryRetrieval {
  static const int maxMemoryTokens = 1024;
  static const int _maxResults = 24;
  static const int _maxInputChars = 1600;

  static final _words = RegExp(r'[a-z0-9]+|[\u3400-\u9fff\u3040-\u30ff]+');
  static final _ascii = RegExp(r'^[a-z0-9]+$');
  static const _stop = {
    'a', 'an', 'and', 'are', 'can', 'could', 'do', 'does', 'for', 'from',
    'had', 'has', 'have', 'her', 'him', 'how', 'i', 'is', 'it', 'just',
    'me', 'my', 'of', 'on', 'or', 'she', 'that', 'the', 'their', 'they',
    'to', 'was', 'we', 'will', 'with', 'would', 'you', 'your', 'user',
    '用户', '用戶', '请问', '請問', '我的', '你的', '最近', '关于', '關於',
    '可以', '记得', '記得', '现在', '現在', '因为', '因為', '一下',
  };
  static const _topics = {
    '偏好': ['喜欢', '喜歡', '偏好', 'prefer', 'favorite', 'favourite'],
    '经历': ['经历', '經歷', '以前', '过去', '過去', 'experience', 'previously'],
    '关系': ['家人', '朋友', '同事', '亲人', '親人', 'family', 'friend', 'relation'],
    '约定': ['约定', '約定', '面试', '面試', '记得', '記得', '计划', '計畫',
      'plan', 'remind', 'appointment', 'interview', 'promise'],
  };
  static const _aliases = {
    'coffee': ['咖啡'],
    'tea': ['红茶', '紅茶', '绿茶', '綠茶'],
    'birthday': ['生日'],
    'interview': ['面试', '面試'],
    'sleep': ['睡眠'],
    'family': ['家人'],
    'work': ['工作'],
  };

  /// Terms preserve complete Latin words and CJK bigrams, so searches match
  /// Chinese words even when there are no spaces. Limit work on old imports.
  static Set<String> terms(String text) {
    final normalized = text.length > _maxInputChars
        ? text.substring(0, _maxInputChars).toLowerCase() : text.toLowerCase();
    final result = <String>{};
    for (final match in _words.allMatches(normalized)) {
      final piece = match[0]!;
      if (_ascii.hasMatch(piece)) {
        final word = piece.length > 4 && piece.endsWith('s')
            ? piece.substring(0, piece.length - 1) : piece;
        if (word.length > 1 && !_stop.contains(word)) result.add(word);
      } else {
        for (var i = 0; i < piece.length - 1; i++) {
          final word = piece.substring(i, i + 2);
          if (!_stop.contains(word)) result.add(word);
        }
      }
    }
    for (final entry in _aliases.entries) {
      if (entry.value.any(result.contains)) result.add(entry.key);
    }
    return result;
  }

  static List<MemoryItem> rank({
    required Iterable<MemoryItem> memories,
    required String query,
    required DateTime now,
    bool proactive = false,
  }) {
    final queryTerms = terms(query);
    final queryLower = query.toLowerCase();
    final categories = _topics.entries
        .where((e) => e.value.any((word) => _ascii.hasMatch(word)
            ? queryTerms.contains(word) : queryLower.contains(word)))
        .map((e) => e.key).toSet();
    final scored = <(MemoryItem, double)>[];
    for (final memory in memories) {
      if (!memory.isUsableAt(now)) continue;
      final age = now.difference(memory.source?.createdAt ?? memory.createdAt)
          .inHours.clamp(0, 365 * 24) / 24;
      final overlap = terms(memory.content).intersection(queryTerms).length;
      final categoryMatch = categories.contains(memory.category) ||
          (proactive && memory.category == '约定');
      if (!memory.pinned && memory.importance != MemoryImportance.core &&
          memory.importance != MemoryImportance.important &&
          overlap == 0 && !categoryMatch &&
          !(memory.importance == MemoryImportance.temporary && age <= 2)) {
        continue;
      }
      final tier = memory.pinned ? 1000.0
          : switch (memory.importance) {
            MemoryImportance.core => 750.0,
            MemoryImportance.important => 18.0,
            MemoryImportance.normal => 0.0,
            MemoryImportance.temporary => 4.0,
          };
      final score = tier + overlap.clamp(0, 12) * 16 +
          (categoryMatch ? 11 : 0) + 7 / (1 + age / 3);
      scored.add((memory, score));
    }
    scored.sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      if (score != 0) return score;
      final date = b.$1.createdAt.compareTo(a.$1.createdAt);
      return date == 0 ? a.$1.id.compareTo(b.$1.id) : date;
    });
    return [for (final row in scored) row.$1];
  }

  static List<MemoryItem> select({
    required Iterable<MemoryItem> memories,
    required String query,
    required DateTime now,
    required int tokenBudget,
    bool proactive = false,
  }) {
    var remaining = tokenBudget.clamp(0, maxMemoryTokens);
    final selected = <MemoryItem>[];
    for (final item in rank(
      memories: memories, query: query, now: now, proactive: proactive,
    )) {
      if (selected.length >= _maxResults) break;
      final cost = TokenEstimator.estimateText(jsonEncode(promptRecord(item))) + 2;
      if (cost > remaining) continue;
      selected.add(item);
      remaining -= cost;
    }
    return selected;
  }

  static Map<String, String> promptRecord(MemoryItem memory) => {
        'category': memory.category,
        'fact': memory.content,
      };

  // Conservative offline backstop for explicit changes of preference. The
  // model can also propose a visible ID; either route only creates a review.
  static final _negative = RegExp(
    r"不再|不喜欢|不喜歡|戒掉|戒了|停止|避免|no longer|stopped|quit|don.t like|dislike|avoid",
    caseSensitive: false,
  );
  static final _positive = RegExp(
    r'喜欢|喜歡|爱喝|愛喝|爱吃|愛吃|\blikes?\b|\bloves?\b|\bprefers?\b',
    caseSensitive: false,
  );
  static const _genericPolarity = {
    'likes', 'like', 'love', 'prefer', 'stopped', 'quit', 'no', 'longer',
    'dislike', 'drinking', 'eating', '喜欢', '喜歡', '爱喝', '愛喝', '爱吃',
    '愛吃', '不再', '戒掉', '戒了', '停止', '避免', '欢喝', '歡喝',
  };

  static MemoryItem? findPreferenceConflict(
    MemoryItem candidate, Iterable<MemoryItem> existing, DateTime now,
  ) {
    if (candidate.category != '偏好') return null;
    final aNeg = _negative.hasMatch(candidate.content);
    if (!aNeg && !_positive.hasMatch(candidate.content)) return null;
    final aTerms = terms(candidate.content).difference(_genericPolarity);
    MemoryItem? best;
    var count = 0;
    for (final old in existing) {
      if (old.personaId != candidate.personaId || old.qqMember != candidate.qqMember || old.category != '偏好' ||
          !old.isUsableAt(now) || old.id == candidate.id) {
        continue;
      }
      if (aNeg == _negative.hasMatch(old.content) ||
          (aNeg && !_positive.hasMatch(old.content))) {
        continue;
      }
      final shared = aTerms.intersection(
        terms(old.content).difference(_genericPolarity),
      ).length;
      if (shared > count) {
        best = old;
        count = shared;
      }
    }
    return best;
  }
}
