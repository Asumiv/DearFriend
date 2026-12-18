import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/local_storage_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/local_storage_report.dart';
import 'clade_ui.dart';

/// An on-demand local view. Opening Settings does not walk the disk.
class LocalStorageSection extends StatefulWidget {
  const LocalStorageSection({
    super.key,
    required this.inspect,
    required this.previewCache,
    required this.clearCache,
    required this.onExportBackup,
  });

  final Future<LocalStorageReport> Function() inspect;
  final FutureOr<LocalCacheCleanupPreview> Function() previewCache;
  final FutureOr<LocalCacheCleanupResult> Function(LocalCacheCleanupPreview)
  clearCache;
  final VoidCallback onExportBackup;

  @override
  State<LocalStorageSection> createState() => _LocalStorageSectionState();
}

class _LocalStorageSectionState extends State<LocalStorageSection> {
  LocalStorageReport? _report;
  LocalCacheCleanupPreview? _cache;
  bool _isScanning = false;
  bool _isHandlingCache = false;

  bool get _busy => _isScanning || _isHandlingCache;

  Future<void> _scan() async {
    if (_busy) return;
    setState(() => _isScanning = true);
    try {
      final report = await widget.inspect();
      if (!mounted) return;
      setState(() {
        _report = report;
        _cache = LocalCacheCleanupPreview(
          entries: report.cacheEntries,
          bytes: report.cacheMemoryBytes,
        );
      });
    } catch (_) {
      if (mounted) {
        showCladeToast(
          context,
          context.l10n.localStorageScanFailed,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  Future<void> _confirmCacheCleanup() async {
    if (_busy) return;
    setState(() => _isHandlingCache = true);
    try {
      final preview = await widget.previewCache();
      if (!mounted) return;
      setState(() => _cache = preview);
      final t = context.l10n;
      if (preview.entries == 0) {
        showCladeToast(context, t.localStorageRamEmpty);
        return;
      }

      final confirm = await showCladeModal<bool>(
        context: context,
        maxWidth: 460,
        title: t.localStorageClearRam,
        bodyBuilder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CladeMonoTag(
              label: ctx.l10n.localStorageRamAmount(
                preview.entries,
                _size(preview.bytes),
              ),
            ),
            const SizedBox(height: 10),
            _StorageNote(ctx.l10n.localStorageRamScope),
          ],
        ),
        actionsBuilder: (ctx) => [
          Flexible(
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ctx.l10n.cancel),
                ),
                FilledButton(
                  key: const ValueKey('local-storage-confirm-clear'),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ctx.l10n.localStorageConfirmClear),
                ),
              ],
            ),
          ),
        ],
      );
      if (confirm != true || !mounted) return;
      final result = await widget.clearCache(preview);
      if (!mounted) return;
      showCladeToast(
        context,
        result.previewChanged
            ? t.localStorageRamChanged
            : t.localStorageRamCleared(
                result.removedEntries,
                _size(result.releasedBytes),
              ),
      );

      // A failed display refresh must not misreport a completed cleanup.
      try {
        final fresh = await widget.previewCache();
        if (mounted) setState(() => _cache = fresh);
      } catch (_) {
        if (mounted) setState(() => _cache = null);
      }
    } catch (_) {
      if (mounted) {
        showCladeToast(
          context,
          context.l10n.localStorageRamError,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isHandlingCache = false);
    }
  }

  Future<void> _showFriends(LocalStorageReport report) async {
    final t = context.l10n;
    final friends = [...report.friends]
      ..sort((a, b) {
        final bySize = b.totalBytes.compareTo(a.totalBytes);
        return bySize != 0 ? bySize : a.name.compareTo(b.name);
      });
    await showCladeModal<void>(
      context: context,
      title: t.localStorageFriends,
      subtitle: t.localStorageFriendsHint,
      bodyBuilder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!report.inventoryComplete) ...[
            _StorageNote(ctx.l10n.localStorageIncomplete, warning: true),
            const SizedBox(height: 12),
          ],
          if (friends.isEmpty)
            CladeEmptyState(
              icon: Icons.people_outline_rounded,
              title: ctx.l10n.localStorageNoFriends,
            )
          else
            CladeSetCard(
              children: [
                for (final friend in friends)
                  CladeSetRow(
                    title: friend.name,
                    subtitle: [
                      for (final kind in LocalStorageKind.values)
                        if ((friend.bytesByKind[kind] ?? 0) > 0)
                          '${ctx.l10n.localStorageCategory(kind)}: ${_size(friend.bytesByKind[kind]!)}',
                    ].join(' · '),
                    trailing: CladeMonoTag(label: _size(friend.totalBytes)),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _showUnreferenced(LocalStorageReport report) async {
    final t = context.l10n;
    final files = report.filesWithoutDbReferences;
    await showCladeModal<void>(
      context: context,
      title: t.localStorageUnreferenced,
      subtitle: t.localStorageKeepFiles,
      bodyBuilder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!report.inventoryComplete) ...[
            _StorageNote(ctx.l10n.localStorageIncomplete, warning: true),
            const SizedBox(height: 12),
          ],
          if (files.isEmpty && report.possibleUnreferencedCount == 0)
            CladeEmptyState(
              icon: Icons.snippet_folder_outlined,
              title: ctx.l10n.localStorageNoCandidates,
            )
          else ...[
            if (files.length < report.possibleUnreferencedCount) ...[
              _StorageNote(
                ctx.l10n.localStorageCandidateSample(
                  files.length,
                  report.possibleUnreferencedCount,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (files.isNotEmpty)
              CladeSetCard(
                children: [
                  for (final file in files)
                    CladeSetRow(
                      title: file.relativePath,
                      subtitle: ctx.l10n.localStorageCategory(file.kind),
                      trailing: CladeMonoTag(label: _size(file.bytes)),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    final warm = context.warm;
    final report = _report;
    final cache = _cache;
    Widget icon(IconData data) => Icon(data, color: warm.primary, size: 19);
    final chevron = Icon(
      Icons.chevron_right_rounded,
      size: 18,
      color: warm.mutedSoft,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        CladeSetCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 14,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (report != null) ...[
                        Text(
                          t.localStorageOnDisk,
                          style: TextStyle(color: warm.muted, fontSize: 13),
                        ),
                        Text(
                          _size(report.totalBytes),
                          key: const ValueKey('local-storage-total'),
                          style: CladeFonts.serif(context, size: 24),
                        ),
                      ],
                      OutlinedButton.icon(
                        key: const ValueKey('local-storage-scan'),
                        onPressed: _busy ? null : _scan,
                        icon: Icon(
                          report == null
                              ? Icons.storage_rounded
                              : Icons.refresh_rounded,
                          size: 16,
                        ),
                        label: Text(
                          _isScanning
                              ? t.localStorageScanning
                              : report == null
                              ? t.localStorageScan
                              : t.localStorageRefresh,
                        ),
                      ),
                    ],
                  ),
                  if (report == null) ...[
                    const SizedBox(height: 8),
                    _StorageNote(t.localStorageScanPrompt),
                  ] else ...[
                    const SizedBox(height: 12),
                    _StorageDiskBreakdown(bytesByKind: report.bytesByKind),
                    const SizedBox(height: 10),
                    _StorageNote(t.localStorageInventoryHint),
                    if (!report.inventoryComplete) ...[
                      const SizedBox(height: 6),
                      _StorageNote(t.localStorageIncomplete, warning: true),
                    ],
                  ],
                  if (_isScanning) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      minHeight: 3,
                      color: warm.primary,
                      backgroundColor: warm.surfaceSoft,
                    ),
                  ],
                ],
              ),
            ),
            if (report != null) ...[
              CladeSetRow(
                key: const ValueKey('local-storage-friends'),
                leading: icon(Icons.people_outline_rounded),
                title: t.localStorageFriends,
                trailing: chevron,
                onTap: () => _showFriends(report),
              ),
              CladeSetRow(
                key: const ValueKey('local-storage-unreferenced'),
                leading: icon(Icons.folder_open_outlined),
                title: t.localStorageUnreferenced,
                subtitle: t.localStorageCandidateCount(
                  report.possibleUnreferencedCount,
                ),
                trailing: chevron,
                onTap: () => _showUnreferenced(report),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        CladeSetCard(
          children: [
            CladeSetRow(
              key: const ValueKey('local-storage-cache'),
              leading: icon(Icons.memory_outlined),
              title: t.localStorageClearRam,
              subtitle: [
                if (cache != null)
                  t.localStorageRamAmount(cache.entries, _size(cache.bytes)),
                t.localStorageRamScope,
              ].join('\n'),
              trailing: chevron,
              onTap: _busy ? null : _confirmCacheCleanup,
            ),
            CladeSetRow(
              key: const ValueKey('local-storage-backup'),
              leading: icon(Icons.upload_file_outlined),
              title: t.exportBackupTitle,
              subtitle: t.localStorageBackupLimit,
              trailing: chevron,
              onTap: widget.onExportBackup,
            ),
          ],
        ),
      ],
    );
  }
}

String _size(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var amount = bytes.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  final formatted = amount.toStringAsFixed(unit == 0 || amount >= 10 ? 0 : 1);
  return '${formatted.endsWith('.0') ? formatted.substring(0, formatted.length - 2) : formatted} ${units[unit]}';
}

class _StorageNote extends StatelessWidget {
  const _StorageNote(this.note, {this.warning = false});
  final String note;
  final bool warning;

  @override
  Widget build(BuildContext context) => Text(
    note,
    style: TextStyle(
      color: warning ? context.warm.warning : context.warm.muted,
      fontSize: 12.5,
      height: 1.45,
    ),
  );
}

class _StorageDiskBreakdown extends StatelessWidget {
  const _StorageDiskBreakdown({required this.bytesByKind});
  final Map<LocalStorageKind, int> bytesByKind;

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    final warm = context.warm;
    final colors = {
      LocalStorageKind.chatImages: warm.primary,
      LocalStorageKind.chatRecords: warm.teal,
      LocalStorageKind.avatars: warm.amber,
      LocalStorageKind.cache: warm.success,
      LocalStorageKind.memories: warm.backdropAccent,
      LocalStorageKind.other: warm.mutedSoft,
    };
    final slices = [
      for (final kind in LocalStorageKind.values)
        (kind: kind, bytes: bytesByKind[kind] ?? 0, color: colors[kind]!),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(CladeRadius.full),
          child: SizedBox(
            height: 8,
            child: ColoredBox(
              color: warm.surfaceSoft,
              child: slices.every((slice) => slice.bytes == 0)
                  ? null
                  : Row(
                      children: [
                        for (final slice in slices)
                          if (slice.bytes > 0)
                            Expanded(
                              flex: slice.bytes,
                              child: ColoredBox(color: slice.color),
                            ),
                      ],
                    ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (final slice in slices)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: slice.color,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t.localStorageCategory(slice.kind),
                    style: TextStyle(color: warm.body, fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 8),
                CladeMonoTag(label: _size(slice.bytes)),
              ],
            ),
          ),
      ],
    );
  }
}
