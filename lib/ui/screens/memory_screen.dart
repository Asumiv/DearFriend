import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/memory_item.dart';

class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key});

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  final _uuid = const Uuid();

  Future<void> _triggerExtract() async {
    final state = context.read<AppState>();
    try {
      final added = await state.extractMemoriesNow(silent: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            added > 0
                ? '整理完成，新增了 $added 条长期记忆'
                : '整理完成，最近对话中暂无需要新增的长期记忆',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('整理记忆失败：$e')),
      );
    }
  }

  Future<void> _openMemoryDialog({MemoryItem? existing}) async {
    final state = context.read<AppState>();
    final persona = state.activePersona;
    if (persona == null) return;

    final contentCtrl = TextEditingController(text: existing?.content ?? '');
    var selectedCategory = existing?.category ?? MemoryItem.categories.first;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: Text(existing == null ? '新增长期记忆' : '编辑记忆'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: MemoryItem.categories.map((cat) {
                        return ChoiceChip(
                          label: Text(cat),
                          selected: selectedCategory == cat,
                          onSelected: (_) =>
                              setDialogState(() => selectedCategory = cat),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: contentCtrl,
                      minLines: 2,
                      maxLines: 5,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: '记忆内容',
                        hintText: '例如：喜欢喝冰美式、最近在准备考研…',
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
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
          },
        );
      },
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
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑前情摘要'),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: ctrl,
            minLines: 4,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: '概括你们更早聊过的关键背景，会在每次对话时轻量化注入上下文…',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final text = ctrl.text;
    ctrl.dispose();
    if (saved == true && mounted) {
      await context.read<AppState>().updateConversationSummary(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final state = context.watch<AppState>();
    final persona = state.activePersona;
    final memories = state.memories;

    if (persona == null) {
      return const Scaffold(body: Center(child: Text('未选择朋友角色')));
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('${persona.name} 的长期记忆'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.tonalIcon(
              onPressed: state.isExtractingMemory ? null : _triggerExtract,
              icon: state.isExtractingMemory
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome_outlined, size: 17),
              label: Text(state.isExtractingMemory ? '整理中…' : '提炼最近对话'),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openMemoryDialog(),
        backgroundColor: warm.accent,
        foregroundColor: Colors.white,
        elevation: 1,
        icon: const Icon(Icons.add_rounded),
        label: const Text('手动添加'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
            children: [
              // Rolling conversation summary card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.history_edu_outlined,
                            size: 18,
                            color: warm.accent,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '对话前情摘要',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () =>
                                _editSummaryDialog(persona.conversationSummary),
                            child: const Text('编辑'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        persona.conversationSummary.trim().isEmpty
                            ? '暂无摘要。聊天积累一定轮数后会自动整理，也可以随时点右上角「提炼最近对话」。'
                            : persona.conversationSummary,
                        style: TextStyle(
                          color: persona.conversationSummary.trim().isEmpty
                              ? warm.textMuted
                              : warm.textPrimary,
                          fontSize: 14,
                          height: 1.55,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),

              Row(
                children: [
                  Text(
                    '关于你的记忆（${memories.where((m) => m.enabled).length}/${memories.length} 启用）',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ],
              ),
              const SizedBox(height: 10),

              if (memories.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 36,
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.bookmark_border_rounded,
                          size: 36,
                          color: warm.textMuted,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '还没有记录下长期记忆',
                          style: TextStyle(
                            color: warm.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '每条记忆都完全透明可控，你可以随时手动添加、编辑或关闭。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: warm.textMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                )
              else
                ...memories.map((mem) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: warm.accentSoft,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          mem.category,
                                          style: TextStyle(
                                            color: warm.accent,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        DateFormat('yyyy-MM-dd')
                                            .format(mem.createdAt),
                                        style: TextStyle(
                                          color: warm.textMuted,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    mem.content,
                                    style: TextStyle(
                                      color: mem.enabled
                                          ? warm.textPrimary
                                          : warm.textMuted,
                                      decoration: mem.enabled
                                          ? null
                                          : TextDecoration.lineThrough,
                                      fontSize: 14.5,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Column(
                              children: [
                                Switch(
                                  value: mem.enabled,
                                  onChanged: (_) =>
                                      state.toggleMemoryEnabled(mem),
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '编辑',
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(
                                        Icons.edit_outlined,
                                        size: 18,
                                        color: warm.textSecondary,
                                      ),
                                      onPressed: () =>
                                          _openMemoryDialog(existing: mem),
                                    ),
                                    IconButton(
                                      tooltip: '删除',
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18,
                                        color: warm.danger,
                                      ),
                                      onPressed: () =>
                                          state.deleteMemory(mem.id),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    );
  }
}
