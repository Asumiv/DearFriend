import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/chat_album.dart';
import 'clade_ui.dart';

/// The Clade modal supplies the title and keeps a bounded viewport inside its
/// body so the album can lazily build its own scrolling slivers.
Future<void> showChatAlbum(BuildContext context, ChatAlbumView album) =>
    showCladeModal<void>(
      context: context,
      title: context.l10n.chatAlbumTitle,
      subtitle: album.personaName,
      maxWidth: 860,
      bodyBuilder: (ctx) => SizedBox(height: _albumHeight(ctx), child: album),
    );

double _albumHeight(BuildContext context) =>
    (MediaQuery.sizeOf(context).height * 0.61).clamp(170.0, 650.0);

typedef _EntryKey = (String, int);
_EntryKey _keyOf(ChatAlbumEntry entry) =>
    (entry.messageId, entry.attachmentIndex);

class ChatAlbumView extends StatefulWidget {
  const ChatAlbumView({
    super.key,
    required this.personaName,
    required this.loadPage,
    required this.resolve,
    required this.saveOriginal,
    required this.copyImage,
    required this.exportOriginals,
    required this.loadStorageBytes,
    required this.inspectUnreferenced,
    required this.jumpToMessage,
  });

  final String personaName;
  final Future<ChatAlbumPage> Function(ChatAlbumCursor?) loadPage;
  final Future<File?> Function(String) resolve;
  final Future<bool> Function(String) saveOriginal;
  final Future<bool> Function(String)? copyImage;
  final Future<({int saved, int failed})?> Function(Iterable<String>)?
      exportOriginals;
  final Future<int?> Function() loadStorageBytes;
  final Future<void> Function() inspectUnreferenced;
  final Future<bool> Function(String messageId) jumpToMessage;

  @override
  State<ChatAlbumView> createState() => _ChatAlbumViewState();
}

class _AlbumMonth {
  _AlbumMonth(this.month, this.start, this.end);

  final DateTime month;
  final int start;
  int end;
}

class _AlbumPages extends ChangeNotifier {
  _AlbumPages(this._loadPage);
  final Future<ChatAlbumPage> Function(ChatAlbumCursor?) _loadPage;
  final entries = <ChatAlbumEntry>[];
  final groups = <_AlbumMonth>[];
  final _keys = <_EntryKey>{};
  ChatAlbumCursor? _cursor;
  bool _receivedPage = false;
  bool _disposed = false;
  bool loading = false;
  bool failed = false;

  bool get hasMore => !_receivedPage || _cursor != null;

  Future<void> loadNext() async {
    if (_disposed || loading || !hasMore) return;
    failed = false;
    loading = true;
    notifyListeners();
    try {
      final page = await _loadPage(_cursor);
      if (_disposed) return;
      for (final entry in page.entries) {
        // Distinguish two attachments of the same file, even if a mutable
        // history makes two pages overlap.
        if (!_keys.add(_keyOf(entry))) continue;
        final date = entry.createdAt.toLocal();
        final lastGroup = groups.lastOrNull;
        final index = entries.length;
        entries.add(entry);
        // Increment only the affected month on append. Storage/control
        // changes do not scan every already loaded photo.
        if (lastGroup != null && lastGroup.month.year == date.year &&
            lastGroup.month.month == date.month) {
          lastGroup.end = index + 1;
        } else {
          groups.add(_AlbumMonth(date, index, index + 1));
        }
      }
      _cursor = page.nextCursor;
      _receivedPage = true;
    } catch (_) {
      failed = true;
    } finally {
      loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class _ChatAlbumViewState extends State<ChatAlbumView> {
  late final _AlbumPages _pages;
  final _selected = <_EntryKey>{};
  bool _choosing = false;
  bool _exporting = false;
  bool _inspecting = false;
  bool _loadingStorage = false;
  bool _storageTried = false;
  int? _storageBytes;

  @override
  void initState() {
    super.initState();
    _pages = _AlbumPages(widget.loadPage);
    unawaited(_pages.loadNext());
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _measureStorage() async {
    if (_loadingStorage) return;
    setState(() => _loadingStorage = true);
    int? bytes;
    try {
      bytes = await widget.loadStorageBytes();
    } catch (_) {
      // Keep the album usable if a file changes while being measured.
    }
    if (mounted) {
      setState(() {
        _storageTried = true;
        _storageBytes = bytes;
        _loadingStorage = false;
      });
    }
  }

  Future<void> _inspectUnreferenced() async {
    if (_inspecting) return;
    setState(() => _inspecting = true);
    try {
      await widget.inspectUnreferenced();
    } catch (_) {
      if (mounted) {
        showCladeToast(context, context.l10n.chatAlbumInspectFailed, isError: true);
      }
    } finally {
      if (mounted) setState(() => _inspecting = false);
    }
  }

  Future<void> _exportSelected() async {
    final exporter = widget.exportOriginals;
    if (exporter == null || _selected.isEmpty || _exporting) return;
    final paths = [
      for (final item in _pages.entries)
        if (_selected.contains(_keyOf(item))) item.path,
    ];
    setState(() => _exporting = true);
    try {
      final result = await exporter(paths);
      if (!mounted || result == null) return;
      showCladeToast(
        context,
        context.l10n.chatAlbumExportResult(result.saved, result.failed),
        isError: result.failed > 0 && result.saved == 0,
      );
      if (result.failed == 0) {
        setState(() {
          _selected.clear();
          _choosing = false;
        });
      }
    } catch (_) {
      if (mounted) {
        showCladeToast(context, context.l10n.chatAlbumExportFailed, isError: true);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _openImage(int index) async {
    final jumped = await showCladeModal<bool>(
      context: context,
      title: context.l10n.chatAlbumViewer,
      maxWidth: 900,
      bodyBuilder: (ctx) => SizedBox(
        height: _albumHeight(ctx),
        child: _ChatAlbumViewer(
          pages: _pages,
          initialIndex: index,
          resolve: widget.resolve,
          save: widget.saveOriginal,
          copy: widget.copyImage,
          jump: widget.jumpToMessage,
        ),
      ),
    );
    if (!mounted || jumped != true || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    Navigator.of(context).pop();
  }

  bool _handleGridScroll(ScrollNotification event) {
    if (event.depth == 0 && event is ScrollUpdateNotification &&
        (event.scrollDelta ?? 0) > 0 && event.metrics.extentAfter < 300 &&
        !_pages.failed && !_pages.loading && _pages.hasMore) {
      unawaited(_pages.loadNext());
    }
    return false;
  }

  void _onTile(int index) {
    if (!_choosing) {
      unawaited(_openImage(index));
      return;
    }
    if (_exporting) return;
    final key = _keyOf(_pages.entries[index]);
    setState(() {
      if (!_selected.add(key)) _selected.remove(key);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final warm = context.warm;
    return AnimatedBuilder(
      animation: _pages,
      builder: (context, _) {
        final entries = _pages.entries;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.exportOriginals != null && entries.isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('chat-album-select'),
                    onPressed: _exporting ? null : () => setState(() {
                      _choosing = !_choosing;
                      if (!_choosing) _selected.clear();
                    }),
                    icon: Icon(
                      _choosing ? Icons.close_rounded : Icons.checklist_rounded,
                      size: 17,
                    ),
                    label: Text(_choosing
                        ? l10n.chatAlbumDone : l10n.chatAlbumSelect),
                  ),
                if (_choosing) ...[
                  CladeMonoTag(label: l10n.chatAlbumSelected(_selected.length)),
                  FilledButton.tonalIcon(
                    key: const ValueKey('chat-album-export'),
                    onPressed: _selected.isEmpty || _exporting ? null : _exportSelected,
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: Text(l10n.chatAlbumExport),
                  ),
                ] else ...[
                  Tooltip(
                    message: l10n.chatAlbumStorageHint,
                    child: TextButton.icon(
                      key: const ValueKey('chat-album-storage'),
                      onPressed: _loadingStorage ? null : _measureStorage,
                      icon: _loadingStorage ? const _AlbumSpinner(size: 15)
                          : Icon(_storageTried
                              ? Icons.refresh_rounded : Icons.storage_rounded, size: 16),
                      label: Text(!_storageTried ? l10n.chatAlbumStorage
                          : _storageBytes == null ? l10n.chatAlbumStorageUnknown
                          : '${l10n.chatAlbumStorage}: ${_albumBytes(_storageBytes!)}'),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('chat-album-inspect'),
                    onPressed: _inspecting ? null : _inspectUnreferenced,
                    icon: const Icon(Icons.folder_open_outlined, size: 16),
                    label: Text(l10n.chatAlbumInspect),
                  ),
                ],
              ],
            ),
            Divider(height: 12, color: warm.hairlineSoft),
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: _handleGridScroll,
                child: CustomScrollView(
                  key: const ValueKey('chat-album-grid'),
                  primary: false,
                  slivers: [
                    for (final group in _pages.groups) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
                          child: Text(
                            l10n.chatAlbumMonth(group.month),
                            style: CladeFonts.serif(context, size: 16),
                          ),
                        ),
                      ),
                      SliverGrid.builder(
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 164,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: group.end - group.start,
                        itemBuilder: (ctx, item) {
                          final index = group.start + item;
                          final entry = entries[index];
                          return _AlbumTile(
                            key: ValueKey(
                              'chat-album-image-${entry.messageId}-${entry.attachmentIndex}',
                            ),
                            entry: entry,
                            resolve: widget.resolve,
                            choosing: _choosing,
                            selected: _selected.contains(_keyOf(entry)),
                            onTap: () => _onTile(index),
                          );
                        },
                      ),
                    ],
                    if (entries.isEmpty && !_pages.hasMore && !_pages.failed)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: CladeEmptyState(
                            icon: Icons.photo_library_outlined,
                            title: l10n.chatAlbumEmpty,
                          ),
                        ),
                      )
                    else
                      SliverToBoxAdapter(child: _loadFooter(context)),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _loadFooter(BuildContext context) {
    final l10n = context.l10n;
    if (_pages.loading) {
      return Padding(
        padding: const EdgeInsets.all(18),
        child: Center(
          child: Semantics(label: l10n.chatAlbumLoading, child: const _AlbumSpinner()),
        ),
      );
    }
    if (_pages.failed) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 14),
          Text(l10n.chatAlbumLoadFailed),
          TextButton(
            key: const ValueKey('chat-album-retry'),
            onPressed: _pages.loadNext,
            child: Text(l10n.chatAlbumRetry),
          ),
        ],
      );
    }
    if (!_pages.hasMore) return const SizedBox(height: 12);
    return Center(
      child: TextButton.icon(
        key: const ValueKey('chat-album-more'),
        onPressed: _pages.loadNext,
        icon: const Icon(Icons.unfold_more_rounded, size: 18),
        label: Text(l10n.chatAlbumMore),
      ),
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({
    super.key,
    required this.entry,
    required this.resolve,
    required this.choosing,
    required this.selected,
    required this.onTap,
  });

  final ChatAlbumEntry entry;
  final Future<File?> Function(String) resolve;
  final bool choosing;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final t = context.l10n;
    return Semantics(
      button: true,
      selected: choosing ? selected : null,
      label: t.chatAlbumThumbnail(t.chatDateLabel(entry.createdAt), entry.attachmentIndex + 1),
      child: Material(
        color: warm.surfaceSoft,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CladeRadius.tile),
          side: BorderSide(color: selected ? warm.primary : warm.hairlineSoft),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _AlbumImage(path: entry.path, resolve: resolve, thumbnail: true),
            if (choosing)
              Positioned(
                top: 6,
                right: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? warm.primary : warm.canvas,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(
                      selected ? Icons.check_rounded : Icons.circle_outlined,
                      color: selected ? warm.onPrimary : warm.muted,
                      size: 16,
                    ),
                  ),
                ),
              ),
            Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatAlbumViewer extends StatefulWidget {
  const _ChatAlbumViewer({
    required this.pages,
    required this.initialIndex,
    required this.resolve,
    required this.save,
    required this.copy,
    required this.jump,
  });

  final _AlbumPages pages;
  final int initialIndex;
  final Future<File?> Function(String) resolve;
  final Future<bool> Function(String) save;
  final Future<bool> Function(String)? copy;
  final Future<bool> Function(String) jump;

  @override
  State<_ChatAlbumViewer> createState() => _ChatAlbumViewerState();
}

class _ChatAlbumViewerState extends State<_ChatAlbumViewer> {
  late final PageController _controller;
  late int _index;
  bool _busy = false;
  String? _feedback;
  bool _feedbackFailed = false;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _controller = PageController(initialPage: _index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prefetchIfNearEnd();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _prefetchIfNearEnd() {
    final pages = widget.pages;
    if (pages.entries.length - _index <= 2 && pages.hasMore &&
        !pages.loading && !pages.failed) {
      unawaited(pages.loadNext());
    }
  }

  Future<void> _move(int delta) async {
    if (_busy) return;
    final target = _index + delta;
    if (target < 0) return;
    final pages = widget.pages;
    if (target >= pages.entries.length && pages.hasMore) {
      await pages.loadNext();
    }
    if (!mounted || !_controller.hasClients || target >= pages.entries.length) {
      return;
    }
    await _controller.animateToPage(
      target, duration: CladeMotion.page, curve: CladeMotion.editorial,
    );
  }

  Future<void> _run(
    Future<bool> Function() job, {
    String? success,
    required String failure,
    bool jump = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _feedback = null;
    });
    var ok = false;
    try {
      ok = await job();
    } catch (_) {
      // Same gentle failure message for an unavailable image or a picker
      // failure. Do not expose local paths or raw platform errors.
    }
    if (!mounted) return;
    if (ok && jump) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _feedbackFailed = !ok;
      _feedback = ok ? success : failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    final warm = context.warm;
    final pages = widget.pages;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => unawaited(_move(-1)),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => unawaited(_move(1)),
      },
      child: Focus(
        autofocus: true,
        child: AnimatedBuilder(
          animation: pages,
          builder: (context, _) {
            final entry = pages.entries[_index];
            final copy = widget.copy;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(CladeRadius.tile),
                    child: ColoredBox(
                      color: warm.surfaceSoft,
                      child: PageView.builder(
                        key: const ValueKey('chat-album-viewer-pages'),
                        controller: _controller,
                        physics: _busy ? const NeverScrollableScrollPhysics() : null,
                        itemCount: pages.entries.length,
                        onPageChanged: (index) {
                          setState(() {
                            _index = index;
                            _feedback = null;
                          });
                          _prefetchIfNearEnd();
                        },
                        itemBuilder: (_, index) {
                          final shown = pages.entries[index];
                          return _AlbumImage(
                            key: ValueKey('chat-album-preview-${shown.messageId}-${shown.attachmentIndex}'),
                            path: shown.path,
                            resolve: widget.resolve,
                          );
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.center,
                  children: [
                    IconButton(
                      key: const ValueKey('chat-album-previous'),
                      tooltip: t.chatAlbumPrevious,
                      onPressed: _index == 0 ? null : () => unawaited(_move(-1)),
                      icon: const Icon(Icons.chevron_left_rounded),
                    ),
                    CladeMonoTag(
                      key: const ValueKey('chat-album-position'),
                      label: '${_index + 1} / ${pages.entries.length}${pages.hasMore ? '+' : ''}',
                    ),
                    IconButton(
                      key: const ValueKey('chat-album-next'),
                      tooltip: t.chatAlbumNext,
                      onPressed: _index >= pages.entries.length - 1 &&
                          (!pages.hasMore || pages.loading)
                          ? null : () => unawaited(_move(1)),
                      icon: pages.loading && _index == pages.entries.length - 1
                          ? const _AlbumSpinner(size: 16)
                          : const Icon(Icons.chevron_right_rounded),
                    ),
                    if (pages.failed)
                      TextButton(
                        onPressed: pages.loadNext,
                        child: Text(t.chatAlbumRetry),
                      ),
                  ],
                ),
                if (_feedback case final feedback?)
                  Semantics(
                    liveRegion: true,
                    child: Text(feedback, textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _feedbackFailed ? warm.warning : warm.muted,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                Wrap(
                  spacing: 4,
                  runSpacing: 3,
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton.icon(
                      key: const ValueKey('chat-album-save'),
                      onPressed: _busy ? null : () => _run(
                        () => widget.save(entry.path),
                        success: t.chatAlbumSaved, failure: t.chatAlbumNotSaved,
                      ),
                      icon: const Icon(Icons.download_outlined, size: 17),
                      label: Text(t.chatAlbumSave),
                    ),
                    if (copy != null)
                      TextButton.icon(
                        key: const ValueKey('chat-album-copy'),
                        onPressed: _busy ? null : () => _run(
                          () => copy(entry.path),
                          success: t.chatAlbumCopied, failure: t.chatAlbumCopyFailed,
                        ),
                        icon: const Icon(Icons.copy_outlined, size: 17),
                        label: Text(t.chatAlbumCopy),
                      ),
                    TextButton.icon(
                      key: const ValueKey('chat-album-source'),
                      onPressed: _busy ? null : () => _run(
                        () => widget.jump(entry.messageId),
                        failure: t.chatAlbumSourceMissing, jump: true,
                      ),
                      icon: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
                      label: Text(t.chatAlbumSource),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AlbumImage extends StatefulWidget {
  const _AlbumImage({
    super.key,
    required this.path,
    required this.resolve,
    this.thumbnail = false,
  });

  final String path;
  final Future<File?> Function(String) resolve;
  final bool thumbnail;

  @override
  State<_AlbumImage> createState() => _AlbumImageState();
}

class _AlbumImageState extends State<_AlbumImage> {
  late Future<File?> _file;
  void _resolveFile() {
    // Start at tile construction or the viewer's adjacent page, not during
    // album indexing. Bound decodes separately from original-file exports.
    _file = Future<File?>.sync(() => widget.resolve(widget.path));
  }

  @override
  void initState() {
    super.initState();
    _resolveFile();
  }

  @override
  void didUpdateWidget(covariant _AlbumImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _resolveFile();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    final warm = context.warm;
    Widget missing() => Center(
      child: Semantics(
        label: t.chatAlbumMissing,
        child: Tooltip(
          message: t.chatAlbumMissing,
          child: Icon(Icons.image_not_supported_outlined, color: warm.muted, size: 26),
        ),
      ),
    );
    return FutureBuilder<File?>(
      future: _file,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: _AlbumSpinner());
        }
        final file = snapshot.data;
        if (file == null) return missing();
        return LayoutBuilder(
          builder: (context, constraints) {
            final ratio = MediaQuery.devicePixelRatioOf(context);
            final limit = widget.thumbnail ? 480 : 1920;
            int bounded(double edge) => edge.isFinite
                ? (edge * ratio).round().clamp(64, limit) : limit;
            return Image(
              image: ResizeImage(
                FileImage(file),
                width: bounded(constraints.maxWidth),
                height: bounded(constraints.maxHeight),
                policy: ResizeImagePolicy.fit,
              ),
              fit: widget.thumbnail ? BoxFit.cover : BoxFit.contain,
              width: constraints.maxWidth.isFinite ? constraints.maxWidth : null,
              height: constraints.maxHeight.isFinite ? constraints.maxHeight : null,
              errorBuilder: (_, _, _) => missing(),
            );
          },
        );
      },
    );
  }
}

class _AlbumSpinner extends StatelessWidget {
  const _AlbumSpinner({this.size = 19});
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CircularProgressIndicator(
      color: context.warm.primary,
      strokeWidth: 2,
    ),
  );
}

String _albumBytes(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB'];
  var amount = bytes.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  return '${amount.toStringAsFixed(unit == 0 || amount == amount.roundToDouble() ? 0 : 1)} ${units[unit]}';
}
