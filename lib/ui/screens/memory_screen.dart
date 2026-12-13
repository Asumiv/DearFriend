import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/memory_item.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_ui.dart';
import '../widgets/persona_avatar.dart';

/// Standalone route wrapper around [MemoryView].
class MemoryScreen extends StatelessWidget {
  const MemoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final persona = context.watch<AppState>().activePersona;
    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            Container(
              height: 52,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: warm.canvas,
                border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
              ),
              child: Row(
                children: [
                  CladeCircleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    persona != null ? '${persona.name} 的长期记忆' : '长期记忆',
                    style: CladeFonts.serif(context, size: 19),
                  ),
                ],
              ),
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

  @override
  State<MemoryView> createState() => _MemoryViewState();
}

class _MemoryViewState extends State<MemoryView> {
  final _uuid = const Uuid();
  String _selectedCategory = '全部';

  Future<void> _triggerExtract() async {
    final state = context.read<AppState>();
    try {
      final added = await state.extractMemoriesNow(silent: false);
      if (!mounted) return;
      showCladeToast(
        context,
        added > 0 ? '整理完成，新增了 $added 条长期记忆' : '整理完成，最近对话中暂无需要新增的记忆',
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, '整理记忆失败：$e', isError: true);
    }
  }

  Future<void> _openMemoryDialog({MemoryItem? existing}) async {
    final state = context.read<AppState>();
    final persona = state.activePersona;
    if (persona == null) return;

    final contentCtrl = TextEditingController(text: existing?.content ?? '');
    var selectedCategory = existing?.category ?? MemoryItem.categories.first;

    final saved = await showCladeModal<bool>(
      context: context,
      title: existing == null ? '新增长期记忆' : '编辑记忆',
      subtitle: '仅对「${persona.name}」生效，可随时开关或修改',
      maxWidth: 480,
      bodyBuilder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final warm = ctx.warm;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '分类标签',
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
                    final active = selectedCategory == cat;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () =>
                            setDialogState(() => selectedCategory = cat),
                        child: AnimatedContainer(
                          duration: CladeMotion.fast,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: active ? warm.primaryWash : warm.surfaceSoft,
                            borderRadius:
                                BorderRadius.circular(CladeRadius.control),
                            border: Border.all(
                              color: active ? warm.primary : warm.hairline,
                            ),
                          ),
                          child: Text(
                            cat,
                            style: TextStyle(
                              color: active ? warm.primary : warm.muted,
                              fontSize: 12.5,
                              fontWeight:
                                  active ? FontWeight.w500 : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: contentCtrl,
                  minLines: 3,
                  maxLines: 6,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: '记忆内容',
                    hintText: '例如：喜欢喝冰美式、最近在准备考研…',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            );
          },
        );
      },
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('保存'),
        ),
      ],
    );

    final text = contentCtrl.text.trim();
    contentCtrl.dispose();

    if (saved == true && text.isNotEmpty) {
      final item = MemoryItem(
        id: existing?.id ?? _uuid.v4(),
        personaId: persona.id,
        content: text,
        category: selectedCategory,
        enabled: existing?.enabled ?? true,
        createdAt: existing?.createdAt ?? DateTime.now(),
      );
      await state.saveMemory(item);
    }
  }

  Future<void> _editSummaryDialog(String currentSummary) async {
    final ctrl = TextEditingController(text: currentSummary);
    final saved = await showCladeModal<bool>(
      context: context,
      title: '编辑前情摘要',
      subtitle: '轻量化概括你们更早聊过的背景，对话时自动注入上下文',
      maxWidth: 520,
      bodyBuilder: (ctx) => TextField(
        controller: ctrl,
        minLines: 5,
        maxLines: 9,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: '写下你们的重要共同背景，留空则不注入…',
        ),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('保存摘要'),
        ),
      ],
    );
    final text = ctrl.text;
    ctrl.dispose();
    if (saved == true && mounted) {
      await context.read<AppState>().updateConversationSummary(text);
      if (mounted) showCladeToast(context, '前情摘要已更新');
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final state = context.watch<AppState>();
    final persona = state.activePersona;
    final allMemories = state.memories;

    if (persona == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CladeEmptyState(
            icon: Icons.bookmark_border_rounded,
            title: '还没有选择朋友角色',
            subtitle: '请先在「朋友」页创建或选择一位聊天伙伴。',
          ),
        ),
      );
    }

    final enabledCount = allMemories.where((m) => m.enabled).length;
    final filtered = _selectedCategory == '全部'
        ? allMemories
        : allMemories.where((m) => m.category == _selectedCategory).toList();

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.shanshui),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 72),
              children: [
                // Editorial header bar
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PersonaAvatar(persona: persona, size: 32),
                            const SizedBox(width: 10),
                            Text(
                              '${persona.name} 的长期记忆',
                              style: CladeFonts.serif(
                                context,
                                size: 28,
                                letterSpacing: -0.3,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '每条记忆完全透明、按角色隔离，你可以随时编辑、关闭或让模型静默整理。',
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
                              state.isExtractingMemory ? null : _triggerExtract,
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
                            state.isExtractingMemory ? '整理中…' : '提炼最近对话',
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: () => _openMemoryDialog(),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('手动添加'),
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
                                setState(() => _selectedCategory = '全部');
                                state.selectPersona(p.id);
                              },
                              child: AnimatedContainer(
                                duration: CladeMotion.fast,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? warm.surfaceCard
                                      : warm.canvas,
                                  borderRadius: BorderRadius.circular(
                                      CladeRadius.control),
                                  border: Border.all(
                                    color: selected
                                        ? warm.primary.withValues(alpha: 0.45)
                                        : warm.hairline,
                                  ),
                                ),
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
                            '对话前情摘要',
                            style: CladeFonts.serif(context, size: 17),
                          ),
                          const SizedBox(width: 8),
                          CladeMonoTag(
                            label: '已聊 ${persona.turnsSinceMemoryExtract} 轮',
                          ),
                          const Spacer(),
                          OutlinedButton(
                            onPressed: () => _editSummaryDialog(
                              persona.conversationSummary,
                            ),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              minimumSize: const Size(0, 30),
                            ),
                            child: const Text('编辑'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        persona.conversationSummary.trim().isEmpty
                            ? '暂无摘要。聊天积累设定轮数后会在后台静默更新，也可以随时点击「提炼最近对话」。'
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
                          '关于你的记忆',
                          style: CladeFonts.serif(context, size: 20),
                        ),
                        const SizedBox(width: 10),
                        CladeMonoTag(
                          label: '$enabledCount / ${allMemories.length} 启用',
                          highlight: enabledCount > 0,
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: ['全部', ...MemoryItem.categories].map((cat) {
                        final count = cat == '全部'
                            ? allMemories.length
                            : allMemories
                                .where((m) => m.category == cat)
                                .length;
                        final active = _selectedCategory == cat;
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () =>
                                setState(() => _selectedCategory = cat),
                            child: AnimatedContainer(
                              duration: CladeMotion.fast,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: active
                                    ? warm.surfaceCard
                                    : Colors.transparent,
                                borderRadius:
                                    BorderRadius.circular(CladeRadius.control),
                                border: Border.all(
                                  color: active
                                      ? warm.hairline
                                      : Colors.transparent,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    cat,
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

                if (filtered.isEmpty)
                  CladeEmptyState(
                    icon: Icons.bookmark_border_rounded,
                    title: allMemories.isEmpty
                        ? '还没有记录下长期记忆'
                        : '「$_selectedCategory」分类下暂无记忆',
                    subtitle: '每条记忆都完全透明可控，你可以随时手动添加、编辑或关闭。',
                    action: OutlinedButton.icon(
                      onPressed: () => _openMemoryDialog(),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('记下第一条'),
                    ),
                  )
                else
                  CladeSetCard(
                    children: filtered.map((mem) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      CladePillBadge(
                                        label: mem.category,
                                        accent: mem.enabled,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        DateFormat('yyyy-MM-dd')
                                            .format(mem.createdAt),
                                        style: CladeFonts.mono(
                                          context,
                                          size: 11,
                                          color: warm.mutedSoft,
                                        ),
                                      ),
                                      if (!mem.enabled) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          '已停用',
                                          style: TextStyle(
                                            color: warm.mutedSoft,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    mem.content,
                                    style: TextStyle(
                                      color: mem.enabled
                                          ? warm.bodyStrong
                                          : warm.mutedSoft,
                                      decoration: mem.enabled
                                          ? null
                                          : TextDecoration.lineThrough,
                                      fontSize: 14,
                                      height: 1.55,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 14),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                CladeSwitch(
                                  value: mem.enabled,
                                  onChanged: (_) =>
                                      state.toggleMemoryEnabled(mem),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CladeCircleButton(
                                      icon: Icons.edit_outlined,
                                      tooltip: '编辑',
                                      size: 28,
                                      iconSize: 14,
                                      onTap: () =>
                                          _openMemoryDialog(existing: mem),
                                    ),
                                    const SizedBox(width: 6),
                                    CladeCircleButton(
                                      icon: Icons.delete_outline_rounded,
                                      tooltip: '删除',
                                      size: 28,
                                      iconSize: 14,
                                      danger: true,
                                      onTap: () => state.deleteMemory(mem.id),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
