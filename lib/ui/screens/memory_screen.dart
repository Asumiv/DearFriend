import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/context_summary_chunk.dart';
import '../../data/models/memory_item.dart';
import '../../services/token_estimator.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_detail_page.dart';
import '../widgets/clade_ui.dart';
import '../widgets/persona_avatar.dart';

part 'memory_member_picker.dart';

/// Standalone route wrapper around [MemoryView].
class MemoryScreen extends StatelessWidget {
  const MemoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final persona = context.watch<AppState>().activePersona;
    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            CladeDetailHeader(
              title: persona == null ? l10n.paletteMemoryTitle : l10n.memoryScreenTitle(persona.name),
            ),
            const Expanded(child: MemoryView(showPersonaSwitcher: false)),
          ],
        ),
      ),
    );
  }
}

/// Embeddable Clade-styled Memory Archive view used both in [HomeScreen] and [MemoryScreen].
class MemoryView extends StatefulWidget {
  const MemoryView({
    super.key,
    this.showPersonaSwitcher = true,
  });

  final bool showPersonaSwitcher;

  static Future<void> openEditor(
    BuildContext context, {MemoryItem? existing, MemoryItem? seed, QqGroupMember? qqMember}
  ) async {
    final state = context.read<AppState>();
    final initial = existing ?? seed;
    final member = initial?.qqMember ?? qqMember;
    final persona = initial == null ? state.activePersona
        : state.personas.where((p) => p.id == initial.personaId).firstOrNull;
    if (persona == null || existing?.isPendingConflict == true) return;
    final l10n = context.l10n;

    var currentContent = initial?.content ?? '';
    var selectedCategory = (initial == null || seed != null)
        ? MemoryItem.categories.first : initial.category;
    var importance = initial?.importance ?? MemoryImportance.normal;
    var expiryText = existing?.effectiveExpiry == null
        ? '' : _MemoryViewState._dateFmt.format(existing!.effectiveExpiry!.subtract(
          const Duration(milliseconds: 1),
        ));
    DateTime? chosenExpiry;
    String? validateExpiry() {
      if (importance != MemoryImportance.temporary || expiryText.trim().isEmpty) {
        chosenExpiry = null;
        return null;
      }
      final raw = expiryText.trim();
      final day = DateTime.tryParse(raw);
      if (day == null || _MemoryViewState._dateFmt.format(day) != raw) return l10n.memoryInvalidExpiry;
      chosenExpiry = DateTime(day.year, day.month, day.day + 1);
      return chosenExpiry!.isAfter(DateTime.now()) ? null : l10n.memoryInvalidExpiry;
    }

    final saved = await showCladeModal<bool>(
      context: context,
      title: existing == null ? l10n.addMemoryTitle : l10n.editMemoryTitle,
      subtitle: member == null ? l10n.memoryModalSub(persona.name)
          : _memberTitle(state, l10n, member),
      maxWidth: 480,
      bodyBuilder: (ctx) => _MemoryEditorModalBody(
        initialContent: currentContent,
        initialCategory: selectedCategory,
        onContentChanged: (value) => currentContent = value,
        onCategoryChanged: (value) => selectedCategory = value,
        initialImportance: importance,
        initialExpiry: expiryText,
        onImportanceChanged: (value) => importance = value,
        onExpiryChanged: (value) => expiryText = value,
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            if (currentContent.trim().isEmpty) return;
            final error = validateExpiry();
            if (error != null) {
              showCladeToast(context, error, isError: true);
              return;
            }
            Navigator.pop(ctx, true);
          },
          child: Text(ctx.l10n.save),
        ),
      ],
    );

    final text = currentContent.trim();

    if (saved == true && text.isNotEmpty && context.mounted) {
      final current = DateTime.now();
      final expires = importance == MemoryImportance.temporary
          ? chosenExpiry ?? (existing?.importance == MemoryImportance.temporary
              ? existing?.effectiveExpiry
              : current.add(MemoryItem.defaultTemporaryLifetime))
          : null;
      final item = (initial ?? MemoryItem(
        id: const Uuid().v4(), personaId: persona.id, content: text, createdAt: current,
        qqMember: member,
      )).copyWith(
        content: text, category: selectedCategory, importance: importance,
        expiresAt: expires, clearExpiry: expires == null,
      );
      final changed = await state.saveMemory(item, expected: existing);
      if (!changed && context.mounted) {
        showCladeToast(context, l10n.memoryChanged, isError: true);
      } else if (seed != null && context.mounted) {
        showCladeToast(context, l10n.chatMemorySaved);
      }
    }
  }

  @override
  State<MemoryView> createState() => _MemoryViewState();
}

class _MemoryViewState extends State<MemoryView> {
  static const _allKey = '__all__';
  static const _archiveKey = '__archived__';
  static final DateFormat _dateFmt = DateFormat('yyyy-MM-dd');
  static final DateFormat _rangeFmt = DateFormat('MM-dd HH:mm');
  final _scrollController = ScrollController();
  String _selectedCategory = _allKey;
  QqGroupMember? _selectedMember;
  _Group? _selectedGroup;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _triggerExtract(QqGroupMember? member) async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    try {
      final added = await state.extractMemoriesNow(qqMember: member);
      if (!mounted) return;
      showCladeToast(context, l10n.extractSuccessToast(added));
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.extractFailToast(e), isError: true);
    }
  }

  Future<void> _showMemorySource(MemoryItem memory) async {
    final original = await context.read<AppState>().getMemoryOriginal(memory);
    if (!mounted) return;
    final l10n = context.l10n;
    final source = memory.source;
    await showCladeModal<void>(
      context: context,
      title: l10n.memoryViewOriginal,
      subtitle: source == null ? l10n.memorySourceUnknown
          : l10n.memorySourceDate(_dateFmt.format(source.createdAt.toLocal())),
      maxWidth: 540,
      bodyBuilder: (ctx) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 300),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (source != null && memory.contentEdited)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(l10n.memoryEditedSinceSource),
                ),
              if (source != null && original == null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(l10n.memorySourceUnavailable),
                ),
              if (original != null) SelectableText(original.content),
            ],
          ),
        ),
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.close)),
      ],
    );
  }

  Future<void> _reviewConflict(MemoryItem proposed) async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    final old = state.memories.where((m) =>
        m.id == proposed.conflictWithId && m.qqMember == proposed.qqMember).firstOrNull;
    final original = await state.getMemoryOriginal(proposed);
    if (!mounted) return;
    final accept = await showCladeModal<bool>(
      context: context,
      title: l10n.memoryReviewConflict,
      subtitle: proposed.qqMember == null ? l10n.memoryConflictHint
          : _memberTitle(state, l10n, proposed.qqMember!),
      maxWidth: 500,
      bodyBuilder: (ctx) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.memoryOldFact, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(old?.content ?? l10n.memoryOldMissing),
              const SizedBox(height: 12),
              Text(l10n.memoryNewFact, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(proposed.content),
              if (proposed.source case final source?) ...[
                const SizedBox(height: 8),
                Text(l10n.memorySourceDate(_dateFmt.format(source.createdAt.toLocal()))),
                if (original != null) SelectableText(source.text)
                else Text(l10n.memorySourceUnavailable),
              ],
            ],
          ),
        ),
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.cancel)),
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.l10n.memoryKeepOld)),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l10n.memoryReplace)),
      ],
    );
    if (accept == null || !mounted) return;
    final changed = await state.resolveMemoryConflict(proposed, old, accept: accept);
    if (!changed && mounted) showCladeToast(context, l10n.memoryChanged, isError: true);
  }

  Future<void> _togglePin(MemoryItem memory) async {
    final l10n = context.l10n;
    final changed = await context.read<AppState>().saveMemory(
      memory.copyWith(pinned: !memory.pinned), expected: memory,
    );
    if (!changed && mounted) showCladeToast(context, l10n.memoryChanged, isError: true);
  }

  Widget _memoryRow(BuildContext context, AppState state, MemoryItem memory, DateTime now) {
    final l10n = context.l10n;
    final warm = context.warm;
    final archive = memory.isArchivedAt(now);
    final active = memory.enabled && !archive && !memory.qqLegacyUnsafe;
    final sourceDate = memory.source?.createdAt;
    final used = memory.lastUsedAt;
    final expiry = memory.effectiveExpiry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Wrap(
                spacing: 8, runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  CladePillBadge(label: l10n.categoryDisplay(memory.category), accent: active),
                  CladePillBadge(label: l10n.memoryImportanceLabel(memory.importance), accent: memory.pinned),
                  if (archive) Text(l10n.memoryArchiveLabel)
                  else Text(active ? l10n.memoryEnabled : l10n.disabledBadge),
                  if (memory.pinned) Icon(Icons.push_pin, size: 14, color: warm.primary),
                ],
              ),
            ),
            if (!archive && !memory.qqLegacyUnsafe) CladeSwitch(
              value: memory.enabled,
              onChanged: (_) => state.toggleMemoryEnabled(memory),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (memory.qqLegacyUnsafe)
          Text(l10n.legacyQqExcluded, style: TextStyle(fontSize: 12, color: warm.muted)),
        if (memory.qqMember case final member?)
          Text(_memberTitle(state, l10n, member),
              style: TextStyle(fontSize: 12, color: warm.muted)),
        Text(memory.content, style: TextStyle(
          color: active ? warm.bodyStrong : warm.mutedSoft,
          fontSize: 14, height: 1.55,
        )),
        const SizedBox(height: 6),
        Wrap(
          spacing: 12, runSpacing: 3,
          children: [
            Text(sourceDate == null ? l10n.memorySourceUnknown
                : memory.contentEdited ? l10n.memoryEditedSinceSource
                : l10n.memorySourceDate(_dateFmt.format(sourceDate.toLocal())),
                style: TextStyle(fontSize: 11, color: warm.muted)),
            Tooltip(
              message: used == null ? l10n.memoryNeverUsed
                  : '${l10n.memoryUseMeansSent} · ${_dateFmt.format(used.toLocal())}',
              child: Text(used == null ? l10n.memoryNeverUsed
                  : l10n.memoryLastUse(l10n.memoryDaysAgo(now.difference(used).inDays.clamp(0, 36500))),
                  style: TextStyle(fontSize: 11, color: warm.muted)),
            ),
            if (expiry != null) Text(
              l10n.memoryExpiresDate(_dateFmt.format(expiry.subtract(const Duration(milliseconds: 1)))),
              style: TextStyle(fontSize: 11, color: warm.muted),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6, runSpacing: 3,
          children: [
            if (memory.source != null)
              TextButton(onPressed: () => _showMemorySource(memory), child: Text(l10n.memoryViewOriginal)),
            CladeCircleButton(
              icon: Icons.edit_outlined, tooltip: l10n.edit, size: 28, iconSize: 14,
              onTap: () => MemoryView.openEditor(context, existing: memory),
            ),
            if (!archive) CladeCircleButton(
              icon: memory.pinned ? Icons.push_pin : Icons.push_pin_outlined,
              tooltip: memory.pinned ? l10n.memoryUnpin : l10n.memoryPin,
              size: 28, iconSize: 14, onTap: () => _togglePin(memory),
            ),
            CladeCircleButton(
              icon: Icons.delete_outline_rounded, tooltip: l10n.delete,
              size: 28, iconSize: 14, danger: true, onTap: () => state.deleteMemory(memory.id),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _triggerCompress() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    if (state.isCompressingContext) return;
    try {
      final outcome = await state.compressContextNow(silent: false);
      if (!mounted) return;
      if (outcome.didCompress) {
        showCladeToast(
          context,
          l10n.compressSuccessToast(
            outcome.compressedTurns,
            outcome.newMemoriesCount,
            outcome.archivedOldChunks,
          ),
        );
      } else {
        showCladeToast(context, l10n.compressNothingToast);
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.compressFailToast(e), isError: true);
    }
  }

  Future<void> _editChunkDialog(ContextSummaryChunk chunk) async {
    final l10n = context.l10n;
    var currentText = chunk.summary;
    final saved = await showCladeModal<bool>(
      context: context,
      title: l10n.editChunkTitle,
      subtitle: l10n.editChunkSub,
      maxWidth: 540,
      bodyBuilder: (ctx) => _TextFieldModalBody(
        initialText: currentText,
        minLines: 6,
        maxLines: 12,
        hintText: ctx.l10n.editSummaryHint,
        onChanged: (value) => currentText = value,
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.save),
        ),
      ],
    );
    final text = currentText.trim();
    if (saved == true && text.isNotEmpty && mounted) {
      await context.read<AppState>().updateContextSummaryChunk(
            chunk.copyWith(summary: text),
          );
      if (mounted) showCladeToast(context, l10n.chunkUpdatedToast);
    }
  }

  Future<void> _confirmResetCompression() async {
    final l10n = context.l10n;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: l10n.resetCompressionConfirmTitle,
      maxWidth: 440,
      bodyBuilder: (ctx) => Text(
        ctx.l10n.resetCompressionConfirmBody,
        style: TextStyle(color: ctx.warm.body, fontSize: 14, height: 1.55),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.resetCompression),
        ),
      ],
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().resetContextCompression();
      if (mounted) showCladeToast(context, l10n.resetCompressionDoneToast);
    }
  }

  Future<void> _editSummaryDialog(String currentSummary) async {
    final l10n = context.l10n;
    var currentText = currentSummary;
    final saved = await showCladeModal<bool>(
      context: context,
      title: l10n.editSummaryTitle,
      subtitle: l10n.editSummarySub,
      maxWidth: 520,
      bodyBuilder: (ctx) => _TextFieldModalBody(
        initialText: currentText,
        minLines: 5,
        maxLines: 9,
        hintText: ctx.l10n.editSummaryHint,
        onChanged: (value) => currentText = value,
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.saveSummary),
        ),
      ],
    );
    if (saved == true && mounted) {
      await context.read<AppState>().updateConversationSummary(currentText);
      if (mounted) showCladeToast(context, l10n.summaryUpdatedToast);
    }
  }

  List<QqMemberStats> _directory = const [];
  (String?, int)? _directoryKey;
  bool _directoryFailed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = Provider.of<AppState>(context);
    final key = (state.activePersonaId, state.qqDirectoryRevision);
    if (_directoryKey == key) return;
    if (_directoryKey?.$1 != key.$1) {
      _selectedMember = null;
      _selectedGroup = null;
      _directory = const [];
    }
    _directoryKey = key;
    _directoryFailed = false;
    if (key.$1 != null) _loadDirectory(state);
  }

  Future<void> _loadDirectory(AppState state) async {
    final key = _directoryKey!;
    try {
      final rows = await state.qqMemberDirectory(key.$1!);
      if (!mounted || _directoryKey != key) return;
      setState(() {
        _directory = rows;
        _directoryFailed = false;
        if (!rows.any((s) => _groupOf(s.member) == _selectedGroup)) _selectedGroup = null;
        if (_selectedMember != null && !rows.any((s) => s.member == _selectedMember)) {
          _selectedMember = null;
          _selectedCategory = _allKey;
        }
      });
    } catch (_) {
      if (mounted && _directoryKey == key) setState(() => _directoryFailed = true);
    }
  }

  Future<void> _pickMember(AppState state) async {
    final owner = state.activePersonaId;
    final choice = await showCladeModal<({QqGroupMember? member, _Group? group})>(
      context: context, title: context.l10n.qqDirectory,
      bodyBuilder: (_) => _MemberPicker(
        rows: _directory, selected: _selectedMember, state: state,
        initialGroup: _selectedGroup,
      ),
    );
    if (!mounted || choice == null || state.activePersonaId != owner) return;
    if (choice.member != null && !_directory.any((s) => s.member == choice.member)) return;
    setState(() {
      _selectedMember = choice.member;
      _selectedGroup = choice.group;
      _selectedCategory = _allKey;
    });
  }

  Future<void> _clearMember(AppState state, QqGroupMember member) async {
    final owner = state.activePersonaId!;
    final ids = state.memories.where((m) => m.personaId == owner && m.qqMember == member)
        .map((m) => m.id).toSet();
    if (ids.isEmpty) return;
    final l10n = context.l10n;
    final confirmed = await showCladeModal<bool>(
      context: context, title: l10n.qqClear,
      bodyBuilder: (ctx) => Text(
        '${_memberTitle(state, l10n, member, full: true)}\n\n${l10n.qqConfirmClear(ids.length)}',
        style: TextStyle(color: ctx.warm.body, height: 1.5),
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.cancel)),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
          onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.delete),
        ),
      ],
    );
    if (!mounted || confirmed != true || state.activePersonaId != owner) return;
    var cleared = false;
    try {
      cleared = await state.clearQqMemberMemories(owner, member, ids);
    } catch (_) {
      // Keep database diagnostics out of the toast.
    }
    if (mounted) showCladeToast(context, cleared ? l10n.qqCleared : l10n.qqClearFailed);
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final state = context.watch<AppState>();
    final persona = state.activePersona;
    final now = DateTime.now();
    final memories = state.memories;
    final members = _directory;
    final selected = _selectedMember;
    final visible = memories.where((m) => selected == null || m.qqMember == selected);
    final pending = visible.where(
      (m) => m.isPendingConflict && !m.isArchivedAt(now) && !m.qqLegacyUnsafe,
    ).toList();
    final archived = visible.where((m) => m.isArchivedAt(now)).toList();
    final allMemories = visible.where(
      (m) => (!m.isPendingConflict || m.qqLegacyUnsafe) && !m.isArchivedAt(now),
    ).toList()..sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final importance = a.importance.index.compareTo(b.importance.index);
      if (importance != 0) return importance;
      final created = b.createdAt.compareTo(a.createdAt);
      return created == 0 ? a.id.compareTo(b.id) : created;
    });

    if (persona == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: CladeEmptyState(
            icon: Icons.bookmark_border_rounded,
            title: l10n.noPersonaSelected,
            subtitle: l10n.noPersonaSelectedSub,
          ),
        ),
      );
    }

    var enabledCount = 0;
    final categoryCounts = <String, int>{};
    for (final m in allMemories) {
      if (m.enabled && !m.qqLegacyUnsafe) enabledCount++;
      categoryCounts[m.category] = (categoryCounts[m.category] ?? 0) + 1;
    }
    final filtered = _selectedCategory == _archiveKey ? archived
        : _selectedCategory == _allKey ? allMemories
        : allMemories.where((m) => m.category == _selectedCategory).toList();

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.shanshui),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final extra = (constraints.maxWidth - 820) / 2;
            final sidePad = 24.0 + (extra > 0 ? extra : 0.0);
            return CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(sidePad, 28, sidePad, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                // Editorial header bar
                Column(
                  spacing: 12,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PersonaAvatar(persona: persona, size: 32),
                            const SizedBox(width: 10),
                            Flexible(child: Text(
                              l10n.memoryScreenTitle(persona.name),
                              style: CladeFonts.serif(
                                context,
                                size: 28,
                                letterSpacing: -0.3,
                              ),
                            )),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.memorySubtitle,
                          style: TextStyle(color: warm.muted, fontSize: 13.5),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed:
                              state.isExtractingMemory ? null : () => _triggerExtract(selected),
                          icon: state.isExtractingMemory
                              ? SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: warm.primary,
                                  ),
                                )
                              : Icon(
                                  Icons.auto_awesome_outlined,
                                  size: 16,
                                  color: warm.primary,
                                ),
                          label: Text(
                            state.isExtractingMemory
                                ? l10n.extracting
                                : l10n.extractRecent,
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: () => MemoryView.openEditor(context, qqMember: selected),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: members.isEmpty ? Text(l10n.addManually) : IndexedStack(
                            alignment: Alignment.center,
                            index: selected == null ? 0 : 1,
                            children: [
                              Text('${l10n.addManually} · ${l10n.memoryPrivate}'),
                              Text(l10n.addManually),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),

                // Persona switcher pills when embedded in top-nav workspace
                if (widget.showPersonaSwitcher && state.personas.length > 1) ...[
                  const SizedBox(height: 18),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: state.personas.map((p) {
                        final selected = p.id == persona.id;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () {
                                setState(() {
                                  _selectedCategory = _allKey;
                                  _selectedMember = null;
                                  _selectedGroup = null;
                                });
                                state.selectPersona(p.id);
                              },
                              child: TweenAnimationBuilder<double>(
                                tween: Tween<double>(
                                  end: selected ? 1.0 : 0.0,
                                ),
                                duration: CladeMotion.fast,
                                curve: CladeMotion.editorial,
                                builder: (context, t, inner) {
                                  return Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Color.lerp(
                                        warm.canvas,
                                        warm.surfaceCard,
                                        t,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        CladeRadius.control,
                                      ),
                                      border: Border.all(
                                        color: Color.lerp(
                                          warm.hairline,
                                          warm.primary.withValues(alpha: 0.45),
                                          t,
                                        )!,
                                      ),
                                    ),
                                    child: inner,
                                  );
                                },
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    PersonaAvatar(persona: p, size: 20),
                                    const SizedBox(width: 7),
                                    Text(
                                      p.name,
                                      style: TextStyle(
                                        color: selected ? warm.ink : warm.muted,
                                        fontSize: 13,
                                        fontWeight: selected
                                            ? FontWeight.w500
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],

                const SizedBox(height: 22),

                if (_directoryFailed)
                  TextButton(onPressed: () => _loadDirectory(state), child: Text(l10n.qqReload)),
                if (members.isNotEmpty) ...[
                  Row(children: [
                    Flexible(child: InkWell(
                      key: const ValueKey('memory-member-filter'),
                      borderRadius: BorderRadius.circular(CladeRadius.control),
                      onTap: () => _pickMember(state),
                      child: _MemoryFilterLabel(
                        selected == null ? Icons.forum_outlined : Icons.person_outline_rounded,
                        selected == null ? l10n.memoryAllChats : _memberTitle(state, l10n, selected),
                        active: selected != null,
                      ),
                    )),
                    if (selected != null && visible.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      CladeCircleButton(
                        icon: Icons.delete_outline_rounded, tooltip: l10n.qqClear,
                        danger: true, size: 30, iconSize: 15,
                        onTap: state.isExtractingMemory ? null : () => _clearMember(state, selected),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 18),
                ],
                if (selected == null) ...[
                // Segmented Compressed Context History card
                _buildCompressedContextCard(context, state),

                const SizedBox(height: 18),

                // Rolling conversation summary editorial card
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: warm.surfaceCard,
                    borderRadius: BorderRadius.circular(CladeRadius.card),
                    border: Border.all(color: warm.hairline),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.history_edu_outlined,
                            size: 17,
                            color: warm.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            l10n.conversationSummary,
                            style: CladeFonts.serif(context, size: 17),
                          ),
                          const SizedBox(width: 8),
                          CladeMonoTag(
                            label: l10n.turnsTag(persona.turnsSinceMemoryExtract),
                          ),
                          const Spacer(),
                          OutlinedButton(
                            onPressed: persona.hasBlockedLegacyQqSummary
                                ? null : () => _editSummaryDialog(persona.conversationSummary),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              minimumSize: const Size(0, 30),
                            ),
                            child: Text(l10n.edit),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (persona.hasBlockedLegacyQqSummary)
                        Text(l10n.legacyQqExcluded, style: TextStyle(fontSize: 12, color: warm.muted)),
                      Text(
                        persona.conversationSummary.trim().isEmpty
                            ? l10n.emptySummaryHint
                            : persona.conversationSummary,
                        style: TextStyle(
                          color: persona.conversationSummary.trim().isEmpty
                              ? warm.mutedSoft
                              : warm.bodyStrong,
                          fontSize: 13.5,
                          height: 1.6,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 26),
                ],

                if (pending.isNotEmpty) ...[
                  Text(l10n.memoryPendingReviews(pending.length),
                      style: CladeFonts.serif(context, size: 18)),
                  const SizedBox(height: 8),
                  CladeSetCard(children: [
                    for (final memory in pending)
                      CladeSetRow(
                        title: memory.content,
                        subtitle: memory.qqMember == null ? null
                            : _memberTitle(state, l10n, memory.qqMember!),
                        titleMaxLines: 2,
                        trailing: TextButton(
                          onPressed: () => _reviewConflict(memory),
                          child: Text(l10n.memoryReviewConflict),
                        ),
                      ),
                  ]),
                  const SizedBox(height: 18),
                ],

                // Filter bar + count
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          members.isEmpty ? l10n.memoriesAboutYou : l10n.paletteMemoryTitle,
                          style: CladeFonts.serif(context, size: 20),
                        ),
                        const SizedBox(width: 10),
                        CladeMonoTag(
                          label: l10n.enabledRatioTag(
                            enabledCount,
                            allMemories.length,
                          ),
                          highlight: enabledCount > 0,
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [_allKey, ...MemoryItem.categories, _archiveKey].map((cat) {
                        final count = cat == _allKey
                            ? allMemories.length
                            : cat == _archiveKey ? archived.length
                            : (categoryCounts[cat] ?? 0);
                        final active = _selectedCategory == cat;
                        final label = cat == _allKey
                            ? l10n.all
                            : cat == _archiveKey ? l10n.memoryArchiveLabel
                            : l10n.categoryDisplay(cat);
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () =>
                                setState(() => _selectedCategory = cat),
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: active ? 1.0 : 0.0),
                              duration: CladeMotion.fast,
                              curve: CladeMotion.editorial,
                              builder: (context, t, inner) {
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Color.lerp(
                                      Colors.transparent,
                                      warm.surfaceCard,
                                      t,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      CladeRadius.control,
                                    ),
                                    border: Border.all(
                                      color: Color.lerp(
                                        Colors.transparent,
                                        warm.hairline,
                                        t,
                                      )!,
                                    ),
                                  ),
                                  child: inner,
                                );
                              },
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    label,
                                    style: TextStyle(
                                      color: active ? warm.ink : warm.muted,
                                      fontSize: 12.5,
                                      fontWeight: active
                                          ? FontWeight.w500
                                          : FontWeight.w400,
                                    ),
                                  ),
                                  if (count > 0) ...[
                                    const SizedBox(width: 5),
                                    Text(
                                      '$count',
                                      style: CladeFonts.mono(
                                        context,
                                        size: 11,
                                        color: active
                                            ? warm.primary
                                            : warm.mutedSoft,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),

                const SizedBox(height: 14),
                      ],
                    ),
                  ),
                ),
                if (filtered.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(sidePad, 0, sidePad, 72),
                    sliver: SliverToBoxAdapter(
                      child: CladeEmptyState(
                        icon: Icons.bookmark_border_rounded,
                        title: _selectedCategory == _archiveKey
                            ? l10n.memoryArchiveEmpty
                            : allMemories.isEmpty
                            ? l10n.noMemoriesTitle
                            : l10n.noMemoriesInCategory(
                                l10n.categoryDisplay(_selectedCategory),
                              ),
                        subtitle: l10n.noMemoriesSubtitle,
                        action: OutlinedButton.icon(
                          onPressed: () => MemoryView.openEditor(context, qqMember: selected),
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: Text(l10n.addFirstMemory),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(sidePad, 0, sidePad, 72),
                    sliver: SliverList.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final mem = filtered[index];
                        final isFirst = index == 0;
                        final isLast = index == filtered.length - 1;
                        return Container(
                          decoration: BoxDecoration(
                            color: warm.surfaceCard,
                            borderRadius: BorderRadius.vertical(
                              top: isFirst
                                  ? const Radius.circular(CladeRadius.card)
                                  : Radius.zero,
                              bottom: isLast
                                  ? const Radius.circular(CladeRadius.card)
                                  : Radius.zero,
                            ),
                            border: Border(
                              top: isFirst
                                  ? BorderSide(color: warm.hairline)
                                  : BorderSide.none,
                              left: BorderSide(color: warm.hairline),
                              right: BorderSide(color: warm.hairline),
                              bottom: isLast
                                  ? BorderSide(color: warm.hairline)
                                  : BorderSide.none,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!isFirst)
                                SizedBox(
                                  height: 1,
                                  child: ColoredBox(color: warm.hairlineSoft),
                                ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  14,
                                  14,
                                  14,
                                ),
                                child: _memoryRow(context, state, mem, now),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildCompressedContextCard(BuildContext context, AppState state) {
    final warm = context.warm;
    final l10n = context.l10n;
    final chunks = state.contextSummaries;
    // Rolling summaries and raw chat are not part of these stored chunks.
    final tokens = chunks.fold<int>(0, (sum, chunk) => sum +
        (chunk.estimatedTokens > 0 ? chunk.estimatedTokens : TokenEstimator.estimateText(chunk.summary)));
    final rangeFmt = _rangeFmt;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: warm.surfaceCard,
        borderRadius: BorderRadius.circular(CladeRadius.card),
        border: Border.all(color: warm.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    Icons.compress_rounded,
                    size: 17,
                    color: warm.primary,
                  ),
                  Text(
                    l10n.compressedHistoryTitle,
                    style: CladeFonts.serif(context, size: 17),
                  ),
                  CladeMonoTag(
                    label: chunks.isNotEmpty
                        ? '${l10n.chunksCountTag(chunks.length)} · ${TokenEstimator.formatCompact(tokens)} tok'
                        : l10n.chunksCountTag(chunks.length),
                    highlight: chunks.isNotEmpty,
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (chunks.isNotEmpty)
                    OutlinedButton(
                      onPressed: state.isCompressingContext
                          ? null
                          : _confirmResetCompression,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: warm.danger,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 30),
                      ),
                      child: Text(l10n.resetCompression),
                    ),
                  OutlinedButton.icon(
                    onPressed:
                        state.isCompressingContext ? null : _triggerCompress,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 30),
                    ),
                    icon: state.isCompressingContext
                        ? SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: warm.primary,
                            ),
                          )
                        : Icon(
                            Icons.compress_rounded,
                            size: 15,
                            color: warm.primary,
                          ),
                    label: Text(
                      state.isCompressingContext
                          ? l10n.compressingContext
                          : l10n.compressNowButton,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            l10n.compressedHistorySub,
            style: TextStyle(color: warm.muted, fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          if (chunks.isEmpty)
            Text(
              l10n.emptyCompressedHistoryHint,
              style: TextStyle(
                color: warm.mutedSoft,
                fontSize: 13.5,
                height: 1.6,
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < chunks.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: warm.canvas,
                      borderRadius: BorderRadius.circular(CladeRadius.control),
                      border: Border.all(color: warm.hairlineSoft),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  CladePillBadge(
                                    label: chunks[i].level > 0
                                        ? l10n.archiveChunkBadge
                                        : l10n.segmentChunkBadge(i + 1),
                                    accent: chunks[i].level > 0,
                                  ),
                                  Text(
                                    '${rangeFmt.format(chunks[i].fromCreatedAt)} ~ ${rangeFmt.format(chunks[i].toCreatedAt)}',
                                    style: CladeFonts.mono(
                                      context,
                                      size: 11,
                                      color: warm.mutedSoft,
                                    ),
                                  ),
                                  CladeMonoTag(
                                    label: l10n.chunkMessagesTag(
                                      chunks[i].messageCount,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            CladeCircleButton(
                              icon: Icons.edit_outlined,
                              tooltip: l10n.edit,
                              size: 26,
                              iconSize: 13,
                              onTap: () => _editChunkDialog(chunks[i]),
                            ),
                            const SizedBox(width: 6),
                            CladeCircleButton(
                              icon: Icons.delete_outline_rounded,
                              tooltip: l10n.delete,
                              size: 26,
                              iconSize: 13,
                              danger: true,
                              onTap: () async {
                                await state
                                    .deleteContextSummaryChunk(chunks[i].id);
                                if (context.mounted) {
                                  showCladeToast(
                                    context,
                                    l10n.chunkDeletedToast,
                                  );
                                }
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Text(
                          chunks[i].summary,
                          style: TextStyle(
                            color: warm.bodyStrong,
                            fontSize: 13.5,
                            height: 1.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

class _MemoryEditorModalBody extends StatefulWidget {
  const _MemoryEditorModalBody({
    required this.initialContent,
    required this.initialCategory,
    required this.onContentChanged,
    required this.onCategoryChanged,
    required this.initialImportance,
    required this.initialExpiry,
    required this.onImportanceChanged,
    required this.onExpiryChanged,
  });

  final String initialContent;
  final String initialCategory;
  final ValueChanged<String> onContentChanged;
  final ValueChanged<String> onCategoryChanged;
  final MemoryImportance initialImportance;
  final String initialExpiry;
  final ValueChanged<MemoryImportance> onImportanceChanged;
  final ValueChanged<String> onExpiryChanged;

  @override
  State<_MemoryEditorModalBody> createState() => _MemoryEditorModalBodyState();
}

class _MemoryEditorModalBodyState extends State<_MemoryEditorModalBody> {
  late final TextEditingController _contentCtrl;
  late String _selectedCategory;
  late MemoryImportance _importance;

  @override
  void initState() {
    super.initState();
    _contentCtrl = TextEditingController(text: widget.initialContent);
    _selectedCategory = widget.initialCategory;
    _importance = widget.initialImportance;
  }

  @override
  void dispose() {
    _contentCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final t = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t.categoryLabel,
          style: TextStyle(
            color: warm.muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: MemoryItem.categories.map((cat) {
            final active = _selectedCategory == cat;
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  setState(() => _selectedCategory = cat);
                  widget.onCategoryChanged(cat);
                },
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: active ? 1.0 : 0.0),
                  duration: CladeMotion.fast,
                  curve: CladeMotion.editorial,
                  builder: (context, progress, _) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          warm.surfaceSoft,
                          warm.primaryWash,
                          progress,
                        ),
                        borderRadius:
                            BorderRadius.circular(CladeRadius.control),
                        border: Border.all(
                          color: Color.lerp(
                            warm.hairline,
                            warm.primary,
                            progress,
                          )!,
                        ),
                      ),
                      child: Text(
                        t.categoryDisplay(cat),
                        style: TextStyle(
                          color: Color.lerp(warm.muted, warm.primary, progress),
                          fontSize: 12.5,
                          fontWeight:
                              active ? FontWeight.w500 : FontWeight.w400,
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<MemoryImportance>(
          initialValue: _importance,
          decoration: InputDecoration(labelText: t.memoryImportanceField),
          items: MemoryImportance.values.map((value) => DropdownMenuItem(
            value: value, child: Text(t.memoryImportanceLabel(value)),
          )).toList(),
          onChanged: (value) {
            if (value == null) return;
            setState(() => _importance = value);
            widget.onImportanceChanged(value);
          },
        ),
        const SizedBox(height: 16),
        if (_importance == MemoryImportance.temporary)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextFormField(
              initialValue: widget.initialExpiry,
              decoration: InputDecoration(labelText: t.memoryExpiresOn),
              onChanged: widget.onExpiryChanged,
            ),
          ),
        TextField(
          controller: _contentCtrl,
          maxLength: MemoryItem.maxContentLength,
          minLines: 3,
          maxLines: 6,
          autofocus: true,
          onChanged: widget.onContentChanged,
          decoration: InputDecoration(
            labelText: t.memoryContentLabel,
            hintText: t.memoryContentHint,
            alignLabelWithHint: true,
          ),
        ),
      ],
    );
  }
}

class _TextFieldModalBody extends StatefulWidget {
  const _TextFieldModalBody({
    required this.initialText,
    required this.minLines,
    required this.maxLines,
    required this.hintText,
    required this.onChanged,
  });

  final String initialText;
  final int minLines;
  final int maxLines;
  final String hintText;
  final ValueChanged<String> onChanged;

  @override
  State<_TextFieldModalBody> createState() => _TextFieldModalBodyState();
}

class _TextFieldModalBodyState extends State<_TextFieldModalBody> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      minLines: widget.minLines,
      maxLines: widget.maxLines,
      autofocus: true,
      onChanged: widget.onChanged,
      decoration: InputDecoration(
        hintText: widget.hintText,
      ),
    );
  }
}
