import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_ui.dart';
import '../widgets/persona_avatar.dart';

class PersonaEditorScreen extends StatefulWidget {
  const PersonaEditorScreen({super.key, this.existing});

  final Persona? existing;

  @override
  State<PersonaEditorScreen> createState() => _PersonaEditorScreenState();
}

class _PersonaEditorScreenState extends State<PersonaEditorScreen> {
  final _formKey = GlobalKey<FormState>();
  final _uuid = const Uuid();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _taglineCtrl;
  late final TextEditingController _emojiCtrl;
  late final TextEditingController _nicknameCtrl;
  late final TextEditingController _greetingCtrl;
  late final TextEditingController _promptCtrl;

  late int _avatarColor;
  String? _avatarImagePath;
  late bool _humanizedPacing;
  String? _providerId;

  bool get _isEditing => widget.existing != null;

  static const _quickEmojis = [
    '☕',
    '🍋',
    '🌿',
    '🌙',
    '📖',
    '🎧',
    '🐾',
    '✨',
    '🍂',
    '🫧',
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _taglineCtrl = TextEditingController(text: e?.tagline ?? '');
    _emojiCtrl = TextEditingController(text: e?.avatarEmoji ?? '🌿');
    _nicknameCtrl = TextEditingController(text: e?.userNickname ?? '');
    _greetingCtrl = TextEditingController(
      text: e?.greeting ?? '嗨，我来了。今天想聊点什么？',
    );
    _promptCtrl = TextEditingController(text: e?.systemPrompt ?? '');
    _avatarColor = e?.avatarColor ?? kWarmAvatarColors.first;
    _avatarImagePath = e?.avatarImagePath;
    _humanizedPacing = e?.humanizedPacing ?? true;
    _providerId = e?.providerId;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _taglineCtrl.dispose();
    _emojiCtrl.dispose();
    _nicknameCtrl.dispose();
    _greetingCtrl.dispose();
    _promptCtrl.dispose();
    super.dispose();
  }

  Persona _previewPersona() {
    final now = DateTime.now();
    return Persona(
      id: widget.existing?.id ?? 'preview',
      name: _nameCtrl.text.trim().isEmpty ? '新朋友' : _nameCtrl.text.trim(),
      tagline: _taglineCtrl.text.trim(),
      systemPrompt: _promptCtrl.text.trim(),
      greeting: _greetingCtrl.text.trim(),
      avatarEmoji: _emojiCtrl.text.trim().isEmpty ? '🌿' : _emojiCtrl.text.trim(),
      avatarColor: _avatarColor,
      avatarImagePath: _avatarImagePath,
      userNickname: _nicknameCtrl.text.trim(),
      humanizedPacing: _humanizedPacing,
      providerId: _providerId,
      createdAt: widget.existing?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _pickAvatarImage() async {
    final picked = await FilePicker.pickFile(type: FileType.image);
    if (picked?.path != null) {
      setState(() => _avatarImagePath = picked!.path);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final state = context.read<AppState>();
    final now = DateTime.now();
    final base = widget.existing;

    final persona = Persona(
      id: base?.id ?? _uuid.v4(),
      name: _nameCtrl.text.trim(),
      tagline: _taglineCtrl.text.trim(),
      systemPrompt: _promptCtrl.text.trim(),
      greeting: _greetingCtrl.text.trim(),
      avatarEmoji: _emojiCtrl.text.trim().isEmpty ? '🌿' : _emojiCtrl.text.trim(),
      avatarColor: _avatarColor,
      avatarImagePath: _avatarImagePath,
      userNickname: _nicknameCtrl.text.trim(),
      humanizedPacing: _humanizedPacing,
      providerId: _providerId,
      conversationSummary: base?.conversationSummary ?? '',
      turnsSinceMemoryExtract: base?.turnsSinceMemoryExtract ?? 0,
      createdAt: base?.createdAt ?? now,
      updatedAt: now,
    );

    await state.savePersona(persona, isNew: !_isEditing);
    if (mounted) {
      showCladeToast(context, _isEditing ? '人设已保存' : '已创建新朋友「${persona.name}」');
      Navigator.pop(context);
    }
  }

  Future<void> _confirmDelete() async {
    final existing = widget.existing;
    if (existing == null) return;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: '删除「${existing.name}」？',
      subtitle: '此操作无法撤销',
      maxWidth: 440,
      bodyBuilder: (ctx) => Text(
        '这会一并删除该角色的聊天记录和长期记忆库。如需留存，建议先在「设置 → 本地备份」导出 JSON。',
        style: TextStyle(color: ctx.warm.body, fontSize: 14, height: 1.55),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('确认删除'),
        ),
      ],
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().deletePersona(existing.id);
      if (mounted) {
        showCladeToast(context, '已删除「${existing.name}」');
        Navigator.pop(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final providers = context.watch<AppState>().providers;
    final validProviderId =
        providers.any((p) => p.id == _providerId) ? _providerId : null;

    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            // Clade 52px flat editorial header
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
                    _isEditing ? '编辑朋友人设' : '创建新朋友',
                    style: CladeFonts.serif(context, size: 19),
                  ),
                  const Spacer(),
                  if (_isEditing) ...[
                    CladeCircleButton(
                      icon: Icons.delete_outline_rounded,
                      tooltip: '删除角色',
                      danger: true,
                      onTap: _confirmDelete,
                    ),
                    const SizedBox(width: 10),
                  ],
                  FilledButton(
                    onPressed: _save,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ),

            // Body with subtle backdrop
            Expanded(
              child: Stack(
                children: [
                  const Positioned.fill(
                    child: CladeBackdrop(kind: CladeBackdropKind.cardDeck),
                  ),
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: Form(
                        key: _formKey,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(24, 24, 24, 56),
                          children: [
                            // 1. Live identity preview & avatar customization card
                            Container(
                              decoration: BoxDecoration(
                                color: warm.surfaceCard,
                                borderRadius:
                                    BorderRadius.circular(CladeRadius.card),
                                border: Border.all(color: warm.hairline),
                              ),
                              padding: const EdgeInsets.all(20),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      PersonaAvatar(
                                        persona: _previewPersona(),
                                        size: 56,
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              _nameCtrl.text.trim().isEmpty
                                                  ? '给 TA 起个名字'
                                                  : _nameCtrl.text.trim(),
                                              style: CladeFonts.serif(
                                                context,
                                                size: 23,
                                                letterSpacing: -0.2,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 6,
                                              children: [
                                                OutlinedButton.icon(
                                                  onPressed: _pickAvatarImage,
                                                  style: OutlinedButton.styleFrom(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 11,
                                                      vertical: 6,
                                                    ),
                                                    minimumSize:
                                                        const Size(0, 30),
                                                  ),
                                                  icon: const Icon(
                                                    Icons.image_outlined,
                                                    size: 15,
                                                  ),
                                                  label: const Text('选择本地图片'),
                                                ),
                                                if (_avatarImagePath != null)
                                                  TextButton(
                                                    onPressed: () => setState(
                                                      () => _avatarImagePath =
                                                          null,
                                                    ),
                                                    child: const Text('恢复符号头像'),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  Divider(height: 1, color: warm.hairline),
                                  const SizedBox(height: 14),
                                  Text(
                                    '氛围底色与符号',
                                    style: TextStyle(
                                      color: warm.muted,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 10,
                                    children: kWarmAvatarColors.map((c) {
                                      final selected = c == _avatarColor;
                                      return MouseRegion(
                                        cursor: SystemMouseCursors.click,
                                        child: GestureDetector(
                                          onTap: () =>
                                              setState(() => _avatarColor = c),
                                          child: AnimatedContainer(
                                            duration: CladeMotion.fast,
                                            width: 26,
                                            height: 26,
                                            padding: const EdgeInsets.all(2.5),
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: selected
                                                    ? warm.ink
                                                    : Colors.transparent,
                                                width: 1.6,
                                              ),
                                            ),
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: Color(c),
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: _quickEmojis.map((em) {
                                      final selected = _emojiCtrl.text == em &&
                                          _avatarImagePath == null;
                                      return MouseRegion(
                                        cursor: SystemMouseCursors.click,
                                        child: GestureDetector(
                                          onTap: () => setState(() {
                                            _emojiCtrl.text = em;
                                            _avatarImagePath = null;
                                          }),
                                          child: AnimatedContainer(
                                            duration: CladeMotion.fast,
                                            width: 34,
                                            height: 34,
                                            decoration: BoxDecoration(
                                              color: selected
                                                  ? warm.canvas
                                                  : warm.canvas
                                                      .withValues(alpha: 0.45),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                CladeRadius.control,
                                              ),
                                              border: Border.all(
                                                color: selected
                                                    ? warm.primary
                                                    : warm.hairline,
                                              ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              em,
                                              style:
                                                  const TextStyle(fontSize: 16),
                                            ),
                                          ),
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 22),

                            // 2. Identity & System Prompt
                            Text(
                              '角色设定',
                              style: CladeFonts.serif(context, size: 19),
                            ),
                            const SizedBox(height: 10),
                            CladeSetCard(
                              padding: const EdgeInsets.all(18),
                              children: [
                                Column(
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: TextFormField(
                                            controller: _nameCtrl,
                                            decoration: const InputDecoration(
                                              labelText: '朋友名字 *',
                                              hintText: '例如：林深、小满、阿泽',
                                            ),
                                            onChanged: (_) => setState(() {}),
                                            validator: (v) =>
                                                (v == null || v.trim().isEmpty)
                                                    ? '请输入名字'
                                                    : null,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: TextFormField(
                                            controller: _nicknameCtrl,
                                            decoration: const InputDecoration(
                                              labelText: 'TA 怎么称呼你（可选）',
                                              hintText: '留空则自然称呼“你”',
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _taglineCtrl,
                                      decoration: const InputDecoration(
                                        labelText: '一句话简介',
                                        hintText: '例如：温和靠谱的深夜倾听者',
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _promptCtrl,
                                      minLines: 5,
                                      maxLines: 12,
                                      decoration: const InputDecoration(
                                        labelText: '人设与说话风格（System Prompt）',
                                        hintText:
                                            '描述 TA 的性格、背景、表达习惯、你们之间的关系等…',
                                        alignLabelWithHint: true,
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _greetingCtrl,
                                      minLines: 2,
                                      maxLines: 4,
                                      decoration: const InputDecoration(
                                        labelText: '开场问候语',
                                        hintText: '首次对话或清空记录后 TA 会先说的话',
                                        alignLabelWithHint: true,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),

                            const SizedBox(height: 22),

                            // 3. Pacing & API Routing
                            Text(
                              '节奏与接口路由',
                              style: CladeFonts.serif(context, size: 19),
                            ),
                            const SizedBox(height: 10),
                            CladeSetCard(
                              children: [
                                CladeSetRow(
                                  title: '拟人化分段回复',
                                  subtitle:
                                      '开启后像真人发消息一样拆成多条短气泡并模拟打字节奏；关闭则走实时流式单段输出。',
                                  trailing: CladeSwitch(
                                    value: _humanizedPacing,
                                    onChanged: (v) =>
                                        setState(() => _humanizedPacing = v),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(18),
                                  child: DropdownButtonFormField<String?>(
                                    initialValue: validProviderId,
                                    dropdownColor: warm.canvas,
                                    decoration: const InputDecoration(
                                      labelText: '绑定的 API 接口',
                                    ),
                                    items: [
                                      const DropdownMenuItem<String?>(
                                        value: null,
                                        child: Text('跟随全局默认 API'),
                                      ),
                                      ...providers.map(
                                        (p) => DropdownMenuItem<String?>(
                                          value: p.id,
                                          child: Text('${p.name} (${p.model})'),
                                        ),
                                      ),
                                    ],
                                    onChanged: (val) =>
                                        setState(() => _providerId = val),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
