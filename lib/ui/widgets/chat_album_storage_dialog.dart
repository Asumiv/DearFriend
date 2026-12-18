import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/local_storage_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/local_storage_report.dart';
import 'clade_ui.dart';

/// A local, read-only inspection of shared persistent images. A file missing
/// from current SQLite still may belong to another revision, draft, backup or
/// cloud target. This surface intentionally has no persistent-file deletion API.
Future<void> showChatAlbumStorageInspection(
  BuildContext context,
  AppState state,
) {
  return showCladeModal<void>(
    context: context,
    title: context.l10n.chatAlbumStorageInspectTitle,
    bodyBuilder: (_) => ChatAlbumStorageInspection(
      inspect: state.inspectLocalStorage,
      previewCache: state.previewLocalCacheCleanup,
      clearCache: state.clearLocalCache,
    ),
  );
}

class ChatAlbumStorageInspection extends StatefulWidget {
  const ChatAlbumStorageInspection({
    super.key,
    required this.inspect,
    required this.previewCache,
    required this.clearCache,
  });

  final Future<LocalStorageReport> Function() inspect;
  final LocalCacheCleanupPreview Function() previewCache;
  final LocalCacheCleanupResult Function(LocalCacheCleanupPreview) clearCache;

  @override
  State<ChatAlbumStorageInspection> createState() =>
      _ChatAlbumStorageInspectionState();
}

class _ChatAlbumStorageInspectionState
    extends State<ChatAlbumStorageInspection> {
  late Future<LocalStorageReport> _inspection;
  var _confirming = false;

  @override
  void initState() {
    super.initState();
    _inspection = widget.inspect();
  }

  Future<void> _confirmClearCache() async {
    if (_confirming) return;
    setState(() => _confirming = true);
    try {
      final preview = widget.previewCache();
      final t = context.l10n;
      if (preview.entries == 0) {
        showCladeToast(context, t.localStorageRamEmpty);
        return;
      }
      final confirmed = await showCladeModal<bool>(
        context: context,
        title: t.localStorageClearRam,
        subtitle: t.localStorageRamAmount(
          preview.entries,
          _size(preview.bytes),
        ),
        bodyBuilder: (ctx) => Text(ctx.l10n.localStorageRamScope),
        actionsBuilder: (ctx) => [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.localStorageConfirmClear),
          ),
        ],
      );
      if (!mounted || confirmed != true) return;
      final result = widget.clearCache(preview);
      showCladeToast(
        context,
        result.previewChanged
            ? t.localStorageRamChanged
            : t.localStorageRamCleared(
                result.removedEntries,
                _size(result.releasedBytes),
              ),
      );
    } catch (_) {
      if (mounted) {
        showCladeToast(
          context,
          context.l10n.localStorageRamError,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t.chatAlbumStorageInspectScope,
          style: TextStyle(
            color: context.warm.muted,
            fontSize: 12.5,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 12),
        FutureBuilder<LocalStorageReport>(
          future: _inspection,
          builder: (ctx, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return Row(
                children: [
                  const SizedBox(
                    height: 15,
                    width: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(t.localStorageScanning)),
                ],
              );
            }
            final report = snapshot.data;
            if (report == null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.localStorageScanFailed),
                  TextButton(
                    onPressed: () =>
                        setState(() => _inspection = widget.inspect()),
                    child: Text(t.localStorageRefresh),
                  ),
                ],
              );
            }
            if (!report.inventoryComplete) {
              return Text(t.localStorageIncomplete);
            }

            final files = report.filesWithoutDbReferences
                .where((f) => f.kind == LocalStorageKind.chatImages)
                .toList(growable: false);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  files.isEmpty
                      ? t.chatAlbumStorageNoSample
                      : t.chatAlbumStorageSample(files.length),
                ),
                if (files.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: files.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: ctx.warm.hairlineSoft),
                      itemBuilder: (_, i) => CladeSetRow(
                        title: files[i].relativePath,
                        titleMaxLines: 2,
                        trailing: CladeMonoTag(label: _size(files[i].bytes)),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        CladeSetCard(
          children: [
            CladeSetRow(
              key: const ValueKey('chat-album-clear-preview-cache'),
              leading: const Icon(Icons.memory_outlined, size: 18),
              title: t.localStorageClearRam,
              subtitle: t.localStorageRamScope,
              onTap: _confirming ? null : _confirmClearCache,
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
  var index = 0;
  while (amount >= 1024 && index < units.length - 1) {
    amount /= 1024;
    index++;
  }
  return '${amount.toStringAsFixed(index == 0 ? 0 : 1)} ${units[index]}';
}
