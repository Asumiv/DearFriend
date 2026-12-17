import 'dart:async';
import 'dart:ui';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/history_search.dart';
import '../../data/models/persona.dart';
import 'persona_avatar.dart';

class CladePaletteAction {
  const CladePaletteAction({
    required this.group,
    required this.title,
    this.subtitle,
    this.icon,
    this.persona,
    this.shortcut,
    required this.onSelect,
  });

  final String group;
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Persona? persona;
  final String? shortcut;
  final VoidCallback onSelect;
}

/// Clade `.palette` top-aligned command palette (`Ctrl+K`) with blurred scrim.
Future<void> showCladeCommandPalette({
  required BuildContext context,
  required List<CladePaletteAction> actions,
  required AppState state,
  required ValueChanged<HistoryHit> onHit,
  String? initialPersonaId,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.close,
    // Keep the existing dark scrim for contrast in both themes.
    barrierColor: const Color(0x61141413),
    transitionDuration: CladeMotion.fast,
    pageBuilder: (dialogCtx, _, _) {
      return _CommandPaletteDialog(
        actions: actions,
        state: state,
        onHit: onHit,
        initialPersonaId: initialPersonaId,
      );
    },
    transitionBuilder: (ctx, anim, _, child) {
      final t = CladeMotion.editorial.transform(anim.value.clamp(0.0, 1.0));
      return BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: 6 * t,
          sigmaY: 6 * t,
        ),
        child: Opacity(
          opacity: t,
          child: FractionalTranslation(
            translation: Offset(0, -0.04 * (1.0 - t)),
            child: child,
          ),
        ),
      );
    },
  );
}

enum _Tab { all, messages, friends, memories, images }

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({
    required this.actions,
    required this.state,
    required this.initialPersonaId,
    required this.onHit,
  });

  final List<CladePaletteAction> actions;
  final AppState state;
  final String? initialPersonaId;
  final ValueChanged<HistoryHit> onHit;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final _searchCtrl = TextEditingController();
  final _resultsScroll = ScrollController();
  late final _friends = {for (final p in widget.state.personas) p.id: p};
  late String? _personaId = widget.initialPersonaId;
  late _Tab _tab = _personaId == null ? _Tab.all : _Tab.messages;
  DateTimeRange? _dates;
  String _keyword = '';
  Timer? _debounce;
  int _generation = 0;
  bool _loading = false;
  bool _failed = false;
  bool _submitWhenReady = false;
  final _hits = <HistoryKind, List<HistoryHit>>{};
  final _more = <HistoryKind>{};

  bool get _filtered => _personaId != null || _dates != null;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _resultsScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _refresh({bool debounce = false}) {
    _debounce?.cancel();
    _generation++;
    _submitWhenReady = false;
    _failed = false;
    _hits.clear();
    _more.clear();
    if (_resultsScroll.hasClients) _resultsScroll.jumpTo(0);
    _loading = _tab != _Tab.friends &&
        (_tab != _Tab.all || _keyword.isNotEmpty || _filtered);
    if (!_loading) return;
    if (debounce) {
      _debounce = Timer(const Duration(milliseconds: 180), _load);
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final generation = _generation;
    final kinds = switch (_tab) {
      _Tab.all => [HistoryKind.messages, HistoryKind.memories],
      _Tab.messages => [HistoryKind.messages],
      _Tab.images => [HistoryKind.images],
      _Tab.memories => [HistoryKind.memories],
      _Tab.friends => <HistoryKind>[],
    };
    final size = _tab == _Tab.all ? 4 : 30;
    try {
      final pages = await Future.wait(kinds.map((kind) =>
          widget.state.searchHistory(HistoryQuery(
            kind: kind,
            keyword: _keyword,
            personaId: _personaId,
            startDay: _dates?.start,
            endDay: _dates?.end,
            offset: _hits[kind]?.length ?? 0,
            limit: size + 1,
          ))));
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _more.clear();
        for (var i = 0; i < kinds.length; i++) {
          final kind = kinds[i];
          if (pages[i].length > size) _more.add(kind);
          (_hits[kind] ??= []).addAll(pages[i].take(size));
        }
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
    if (_submitWhenReady && ModalRoute.of(context)?.isCurrent == true) {
      _submitWhenReady = false;
      _submit();
    }
  }

  void _chooseTab(_Tab tab) {
    setState(() {
      _tab = tab;
      _refresh();
    });
  }

  Future<void> _pickDates() async {
    final l10n = context.l10n;
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime.now(),
      initialDateRange: _dates,
      helpText: l10n.searchDates,
      builder: (ctx, child) => Localizations.override(
        context: ctx,
        locale: l10n.language.locale,
        delegates: GlobalMaterialLocalizations.delegates,
        child: child!,
      ),
    );
    if (!mounted || range == null) return;
    setState(() {
      _dates = range;
      _refresh();
    });
  }

  Iterable<CladePaletteAction> get _actions {
    if (_tab != _Tab.all && _tab != _Tab.friends) return const [];
    final q = _keyword.toLowerCase();
    return widget.actions.where((a) {
      if (_tab == _Tab.friends && a.persona == null) return false;
      if (_tab == _Tab.all && _filtered) return false;
      return q.isEmpty || a.title.toLowerCase().contains(q) ||
          (a.subtitle?.toLowerCase().contains(q) ?? false) ||
          (a.persona != null && [a.persona!.roster.group, a.persona!.roster.note,
            ...a.persona!.roster.tags].any((s) => s.toLowerCase().contains(q))) ||
          a.group.toLowerCase().contains(q);
    });
  }

  void _select(VoidCallback action) {
    _submitWhenReady = false;
    Navigator.of(context).pop();
    action();
  }

  void _submit() {
    final action = _actions.firstOrNull;
    if (action != null) {
      _select(action.onSelect);
    } else if (_hits.values.expand((hits) => hits).firstOrNull case final hit?) {
      _select(() => widget.onHit(hit));
    } else if (_loading) {
      _submitWhenReady = true;
    }
  }

  Widget _tabs(BuildContext context) {
    final l10n = context.l10n;
    final warm = context.warm;
    final labels = [l10n.all, l10n.searchChats, l10n.navFriends,
        l10n.navMemory, l10n.searchImages];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          for (final tab in _Tab.values)
            Semantics(
              selected: _tab == tab,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: _tab == tab ? warm.primary : warm.muted,
                  backgroundColor: _tab == tab ? warm.primaryWash : null,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _chooseTab(tab),
                child: Text(labels[tab.index], style: const TextStyle(fontSize: 13)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _filters(BuildContext context) {
    final l10n = context.l10n;
    final warm = context.warm;
    final range = _dates;
    final fmt = DateFormat('yyyy-MM-dd');
    final dateLabel = range == null ? l10n.searchDates :
        '${fmt.format(range.start)} – ${fmt.format(range.end)}';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          Flexible(
            child: PopupMenuButton<String>(
              tooltip: l10n.searchAllFriends,
              initialValue: _personaId ?? '',
              onSelected: (id) => setState(() {
                _personaId = id.isEmpty ? null : id;
                _refresh();
              }),
              itemBuilder: (_) => [
                PopupMenuItem(value: '', child: Text(l10n.searchAllFriends)),
                for (final friend in _friends.values)
                  PopupMenuItem(value: friend.id, child: Text(friend.name)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.person_outline_rounded, size: 16, color: warm.muted),
                    const SizedBox(width: 5),
                    Flexible(child: Text(
                      _friends[_personaId]?.name ?? l10n.searchAllFriends,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5,
                          color: _personaId == null ? warm.muted : warm.primary),
                    )),
                    Icon(Icons.expand_more_rounded, size: 16, color: warm.muted),
                  ],
                ),
              ),
            ),
          ),
          Flexible(
            flex: range == null ? 1 : 2,
            child: TextButton.icon(
              onPressed: _pickDates,
              icon: const Icon(Icons.date_range_rounded, size: 16),
              label: Text(dateLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
              style: TextButton.styleFrom(
                foregroundColor: range == null ? warm.muted : warm.primary,
                textStyle: const TextStyle(fontSize: 12.5),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          if (range != null)
            IconButton(
              tooltip: l10n.clearSearchDates,
              icon: const Icon(Icons.close_rounded, size: 16),
              onPressed: () => setState(() {
                _dates = null;
                _refresh();
              }),
            ),
        ],
      ),
    );
  }

  Widget _thumbnail(String path) {
    return Builder(builder: (context) {
      final file = widget.state.resolveChatImageFile(path);
      final fallback = Icon(Icons.image_outlined, size: 24, color: context.warm.muted);
      if (file == null) return fallback;
      return ClipRRect(
        borderRadius: BorderRadius.circular(CladeRadius.control),
        child: Image.file(file, width: 36, height: 36, fit: BoxFit.cover,
            cacheWidth: 96, errorBuilder: (_, _, _) => fallback),
      );
    });
  }

  Widget _results(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final rows = <Widget>[];
    Widget heading(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Text(title, style: CladeFonts.mono(context,
          size: 11, color: warm.mutedSoft, letterSpacing: 0.4)),
    );

    String? lastGroup;
    for (final action in _actions) {
      if (action.group != lastGroup) rows.add(heading(action.group));
      lastGroup = action.group;
      rows.add(_PaletteRow(
        action: action,
        keyword: _keyword,
        onSelect: _select,
      ));
    }
    for (final entry in _hits.entries) {
      if (entry.value.isEmpty) continue;
      final kind = entry.key;
      if (_tab == _Tab.all) {
        rows.add(heading(kind == HistoryKind.memories
            ? l10n.paletteMemoryTitle : l10n.searchChats));
      }
      for (final hit in entry.value) {
        final friend = _friends[hit.personaId];
        if (friend == null) continue;
        rows.add(_PaletteRow(
          keyword: _keyword,
          isHit: true,
          leading: hit.imagePath == null ? null : _thumbnail(hit.imagePath!),
          action: CladePaletteAction(
            group: '',
            title: friend.name,
            subtitle: hit.content.trim().isEmpty ? l10n.searchImages : hit.content,
            persona: friend,
            shortcut: l10n.formatFriendlyTime(hit.createdAt),
            onSelect: () => widget.onHit(hit),
          ),
          onSelect: _select,
        ));
      }
      if (_more.contains(kind) && !_loading && !_failed) {
        rows.add(TextButton(
          onPressed: () {
            if (_tab == _Tab.all) {
              _chooseTab(kind == HistoryKind.messages ? _Tab.messages : _Tab.memories);
            } else {
              setState(() => _loading = true);
              _load();
            }
          },
          child: Text(l10n.searchMore),
        ));
      }
    }
    if (_loading) {
      rows.add(const Center(child: Padding(
        padding: EdgeInsets.all(14),
        child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
      )));
    } else if (_failed) {
      rows.add(TextButton(
        onPressed: () => setState(_refresh),
        child: Text(l10n.searchFailed),
      ));
    } else if (rows.isEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 34),
        child: Center(child: Text(l10n.paletteEmpty,
            style: TextStyle(color: warm.mutedSoft, fontSize: 13))),
      ));
    }
    return ListView(
      controller: _resultsScroll,
      shrinkWrap: true,
      padding: const EdgeInsets.all(10),
      children: rows,
    );
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final screenH = MediaQuery.sizeOf(context).height - keyboard;
    final compact = screenH < 400;
    final l10n = context.l10n;
    final hint = switch (_tab) {
      _Tab.images => l10n.searchImageHint,
      _Tab.messages => l10n.searchChats,
      _Tab.memories => l10n.paletteMemoryTitle,
      _Tab.friends => l10n.navFriends,
      _Tab.all => l10n.palettePlaceholder,
    };

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(
          top: compact ? 4 : (screenH * 0.12).clamp(36.0, 110.0),
          bottom: keyboard + 8,
          left: 16,
          right: 16,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 580),
          child: Material(
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                color: warm.canvas,
                borderRadius: BorderRadius.circular(CladeRadius.modal),
                border: Border.all(color: warm.hairline),
                boxShadow: [
                  BoxShadow(
                    color: warm.modalShadow,
                    blurRadius: 48,
                    offset: const Offset(0, 18),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 52px borderless search input (.pal-in)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SizedBox(
                      height: 52,
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: warm.mutedSoft,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _searchCtrl,
                              autofocus: true,
                              onChanged: (v) => setState(() {
                                _keyword = v.trim();
                                _refresh(debounce: true);
                              }),
                              onSubmitted: (_) => _submit(),
                              style: TextStyle(color: warm.ink, fontSize: 14.5),
                              decoration: InputDecoration(
                                hintText: hint,
                                hintStyle: TextStyle(
                                  color: warm.mutedSoft,
                                  fontSize: 14,
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                isDense: true,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: warm.surfaceSoft,
                              borderRadius:
                                  BorderRadius.circular(CladeRadius.tag),
                              border: Border.all(color: warm.hairline),
                            ),
                            child: Text(
                              'ESC',
                              style: CladeFonts.mono(
                                context,
                                size: 10.5,
                                color: warm.mutedSoft,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Divider(height: 1, color: warm.hairlineSoft),

                  const SizedBox(height: 6),
                  _tabs(context),
                  if (_tab != _Tab.friends) _filters(context),
                  Divider(height: 1, color: warm.hairlineSoft),
                  Flexible(child: _results(context)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PaletteRow extends StatefulWidget {
  const _PaletteRow({
    required this.action,
    required this.onSelect,
    required this.keyword,
    this.leading,
    this.isHit = false,
  });

  final String keyword;
  final Widget? leading;
  final bool isHit;

  final CladePaletteAction action;
  final ValueChanged<VoidCallback> onSelect;

  @override
  State<_PaletteRow> createState() => _PaletteRowState();
}

class _PaletteRowState extends State<_PaletteRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final action = widget.action;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => widget.onSelect(action.onSelect),
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, t, inner) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: Color.lerp(Colors.transparent, warm.surfaceSoft, t),
                borderRadius: BorderRadius.circular(CladeRadius.control),
              ),
              child: inner,
            );
          },
          child: Row(
            children: [
              if (widget.leading != null)
                widget.leading!
              else if (action.persona != null)
                PersonaAvatar(persona: action.persona!, size: 24)
              else if (action.icon != null)
                Icon(
                  action.icon,
                  size: 17,
                  color: _hovered ? warm.primary : warm.muted,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text.rich(
                            _highlight(context, action.title, widget.keyword),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: warm.ink,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (action.shortcut != null)
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: (MediaQuery.sizeOf(context).width * 0.42)
                                  .clamp(0.0, 210.0),
                            ),
                            child: Text(
                              action.shortcut!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: CladeFonts.mono(context,
                                  size: 11, color: warm.mutedSoft),
                            ),
                          ),
                      ],
                    ),
                    if (action.subtitle != null &&
                        action.subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text.rich(
                        _highlight(context, action.subtitle!, widget.keyword),
                        maxLines: widget.isHit ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: warm.mutedSoft, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

TextSpan _highlight(BuildContext context, String text, String keyword) {
  final pattern = keyword.isEmpty ? null :
      RegExp(RegExp.escape(keyword), caseSensitive: false, unicode: true);
  final first = pattern?.firstMatch(text);
  final start = first == null ? 0 : (first.start - 10).clamp(0, text.length);
  final end = (start + 140 + keyword.length).clamp(0, text.length);
  // Avoid splitting surrogate pairs when trimming a long message.
  bool lowSurrogate(int i) =>
      i > 0 && i < text.length && (text.codeUnitAt(i) & 0xfc00) == 0xdc00;
  final excerpt = text.substring(lowSurrogate(start) ? start - 1 : start,
      lowSurrogate(end) ? end - 1 : end);
  final warm = context.warm;
  final spans = <TextSpan>[];
  String plain(int from, int to) =>
      excerpt.substring(from, to).replaceAll(RegExp(r'\s+'), ' ');
  if (start > 0) spans.add(const TextSpan(text: '…'));
  var offset = 0;
  if (pattern != null) {
    for (final match in pattern.allMatches(excerpt)) {
      spans.add(TextSpan(text: plain(offset, match.start)));
      spans.add(TextSpan(text: match[0], style: TextStyle(
        color: warm.primary, backgroundColor: warm.primaryWash,
        fontWeight: FontWeight.w700,
      )));
      offset = match.end;
    }
  }
  spans.add(TextSpan(text: plain(offset, excerpt.length)));
  if (end < text.length) spans.add(const TextSpan(text: '…'));
  return TextSpan(children: spans);
}
