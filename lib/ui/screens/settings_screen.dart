import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/api_provider.dart';
import '../../data/models/backup_bundle.dart';
import '../../data/repositories/local_store.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_ui.dart';

/// Standalone route wrapper around [SettingsView].
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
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
                    '全局设置',
                    style: CladeFonts.serif(context, size: 19),
                  ),
                ],
              ),
            ),
            const Expanded(child: SettingsView()),
          ],
        ),
      ),
    );
  }
}

enum _SettingsSection { providers, appearance, memory, backup }

/// Embeddable Clade `.settings-shell` settings workspace.
class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  final _scrollController = ScrollController();
  final _sectionKeys = {
    _SettingsSection.providers: GlobalKey(),
    _SettingsSection.appearance: GlobalKey(),
    _SettingsSection.memory: GlobalKey(),
    _SettingsSection.backup: GlobalKey(),
  };

  _SettingsSection _activeSection = _SettingsSection.providers;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _jumpToSection(_SettingsSection section) {
    setState(() => _activeSection = section);
    final ctx = _sectionKeys[section]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: CladeMotion.page,
        curve: CladeMotion.editorial,
        alignment: 0.04,
      );
    }
  }

  Future<void> _openProviderEditor({ApiProviderConfig? existing}) async {
    await showCladeModal<void>(
      context: context,
      title: existing == null ? '添加 OpenAI 兼容 API' : '编辑 API 配置',
      subtitle: '所有密钥仅安全存储于本机系统凭证库',
      maxWidth: 540,
      bodyBuilder: (_) => _ProviderEditorForm(existing: existing),
    );
  }

  Future<void> _exportBackup() async {
    var includeProviders = false;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: '导出本地数据备份',
      subtitle: '方便在 Windows 桌面端与 Android 之间迁移',
      maxWidth: 460,
      bodyBuilder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final warm = ctx.warm;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '将所有朋友人设、聊天记录和长期记忆打包为一个 JSON 文件。',
                  style: TextStyle(color: warm.body, fontSize: 13.5, height: 1.55),
                ),
                const SizedBox(height: 14),
                CladeSetCard(
                  children: [
                    CladeSetRow(
                      title: '同时导出 API 配置与 Key',
                      subtitle: '默认关闭，避免误将密钥分享给他人',
                      trailing: CladeSwitch(
                        value: includeProviders,
                        onChanged: (v) =>
                            setDialogState(() => includeProviders = v),
                      ),
                    ),
                  ],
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
          child: const Text('选择保存位置'),
        ),
      ],
    );

    if (confirmed != true || !mounted) return;

    try {
      final state = context.read<AppState>();
      final bundle =
          await state.buildBackup(includeProviders: includeProviders);
      final jsonStr = bundle.toPrettyJson();
      final bytes = utf8.encode(jsonStr);
      final fileName =
          'dear_friend_backup_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.json';

      final savedUri = await FilePicker.saveFile(
        dialogTitle: '导出 DearFriend 备份',
        fileName: fileName,
        mimeType: 'application/json',
        bytes: bytes,
        windowsOptions: const WindowsOptions(saveExtensions: ['json']),
      );

      if (!mounted) return;
      if (savedUri != null) {
        showCladeToast(
          context,
          '导出成功（${bundle.personas.length} 位朋友 · ${bundle.messages.length} 条消息 · ${bundle.memories.length} 条记忆）',
        );
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, '导出失败：$e', isError: true);
    }
  }

  Future<void> _importBackup() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null || !mounted) return;

      final bytes = await file.readAsBytes();
      final rawJson = utf8.decode(bytes);
      final bundle = BackupBundle.fromJsonString(rawJson);
      if (!mounted) return;

      var mode = ImportMode.merge;
      var importProviders = bundle.providers.isNotEmpty;

      final confirmed = await showCladeModal<bool>(
        context: context,
        title: '确认导入备份',
        subtitle:
            '${bundle.personas.length} 位朋友 · ${bundle.messages.length} 条消息 · ${bundle.memories.length} 条记忆'
            '${bundle.providers.isNotEmpty ? ' · ${bundle.providers.length} 个 API' : ''}',
        maxWidth: 480,
        bodyBuilder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CladeSetCard(
                    children: [
                      _ImportModeTile(
                        selected: mode == ImportMode.merge,
                        title: '合并导入（推荐）',
                        subtitle: '保留当前已有记录，按 ID 增量合并备份数据',
                        onTap: () =>
                            setDialogState(() => mode = ImportMode.merge),
                      ),
                      _ImportModeTile(
                        selected: mode == ImportMode.replace,
                        title: '覆盖恢复',
                        subtitle: '清空当前所有朋友与聊天记录，完全替换为备份内容',
                        onTap: () =>
                            setDialogState(() => mode = ImportMode.replace),
                      ),
                    ],
                  ),
                  if (bundle.providers.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    CladeSetCard(
                      children: [
                        CladeSetRow(
                          title: '同时导入备份里的 API 配置',
                          trailing: CladeSwitch(
                            value: importProviders,
                            onChanged: (v) =>
                                setDialogState(() => importProviders = v),
                          ),
                        ),
                      ],
                    ),
                  ],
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
            child: const Text('开始导入'),
          ),
        ],
      );

      if (confirmed != true || !mounted) return;

      final res = await context.read<AppState>().restoreBackup(
            bundle,
            mode: mode,
            importProviders: importProviders,
          );
      if (!mounted) return;
      showCladeToast(
        context,
        '导入完成：${res.personasCount} 位朋友，${res.messagesCount} 条消息，${res.memoriesCount} 条记忆',
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, '导入失败：$e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final state = context.watch<AppState>();
    final isWide = MediaQuery.sizeOf(context).width >= 860;

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.gears),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Clade left .settings-nav sidebar on wide screens
            if (isWide)
              Container(
                width: 224,
                padding: const EdgeInsets.fromLTRB(20, 28, 16, 24),
                decoration: BoxDecoration(
                  border: Border(right: BorderSide(color: warm.hairlineSoft)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 10, bottom: 12),
                      child: Text(
                        '设置目录',
                        style: CladeFonts.mono(
                          context,
                          size: 11,
                          color: warm.mutedSoft,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    _SettingsNavItem(
                      icon: Icons.key_outlined,
                      label: 'API 接口',
                      badge: '${state.providers.length}',
                      active: _activeSection == _SettingsSection.providers,
                      onTap: () => _jumpToSection(_SettingsSection.providers),
                    ),
                    _SettingsNavItem(
                      icon: Icons.palette_outlined,
                      label: '外观主题',
                      active: _activeSection == _SettingsSection.appearance,
                      onTap: () => _jumpToSection(_SettingsSection.appearance),
                    ),
                    _SettingsNavItem(
                      icon: Icons.auto_awesome_outlined,
                      label: '长期记忆',
                      active: _activeSection == _SettingsSection.memory,
                      onTap: () => _jumpToSection(_SettingsSection.memory),
                    ),
                    _SettingsNavItem(
                      icon: Icons.inventory_2_outlined,
                      label: '本地备份',
                      active: _activeSection == _SettingsSection.backup,
                      onTap: () => _jumpToSection(_SettingsSection.backup),
                    ),
                  ],
                ),
              ),

            // Right .settings-main scrolling canvas
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(28, 28, 28, 72),
                    children: [
                      Text(
                        '设置',
                        style: CladeFonts.serif(
                          context,
                          size: 30,
                          letterSpacing: -0.35,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '配置自带 OpenAI 兼容接口、视觉风格、自动记忆整理与纯本地数据迁移。',
                        style: TextStyle(color: warm.muted, fontSize: 13.5),
                      ),
                      const SizedBox(height: 28),

                      // 1. API Providers (.book-grid / selectable tiles)
                      _SectionHeader(
                        key: _sectionKeys[_SettingsSection.providers],
                        title: 'API 接口配置',
                        subtitle: '支持 OpenAI、DeepSeek、OpenRouter、硅基流动及任意兼容中转站',
                        trailing: FilledButton.icon(
                          onPressed: () => _openProviderEditor(),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text('添加接口'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (state.providers.isEmpty)
                        CladeEmptyState(
                          icon: Icons.key_outlined,
                          title: '尚未添加任何 API 接口',
                          subtitle: '填入你自己的 Base URL 与 API Key 即可开始对话，所有密钥仅保存在本机。',
                          action: FilledButton.icon(
                            onPressed: () => _openProviderEditor(),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const Text('添加第一个接口'),
                          ),
                        )
                      else
                        LayoutBuilder(
                          builder: (ctx, constraints) {
                            final cols = constraints.maxWidth >= 560 ? 2 : 1;
                            final cardWidth =
                                (constraints.maxWidth - (cols - 1) * 14) / cols;
                            return Wrap(
                              spacing: 14,
                              runSpacing: 14,
                              children: [
                                ...state.providers.map((provider) {
                                  final isDefault =
                                      provider.id == state.defaultProviderId;
                                  return SizedBox(
                                    width: cardWidth,
                                    child: _ProviderBookCard(
                                      provider: provider,
                                      isDefault: isDefault,
                                      onSelect: () =>
                                          state.setDefaultProvider(provider.id),
                                      onEdit: () => _openProviderEditor(
                                        existing: provider,
                                      ),
                                      onDelete: () =>
                                          state.deleteProvider(provider.id),
                                    ),
                                  );
                                }),
                                SizedBox(
                                  width: cardWidth,
                                  child: CladeDashedCardButton(
                                    icon: Icons.add_rounded,
                                    label: '新增接口',
                                    subtitle: 'OpenAI 兼容协议',
                                    minHeight: 138,
                                    onTap: () => _openProviderEditor(),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                      const SizedBox(height: 32),

                      // 2. Appearance
                      _SectionHeader(
                        key: _sectionKeys[_SettingsSection.appearance],
                        title: '外观主题',
                        subtitle: '暖米白羊皮纸浅色与温润炭黑深色，与顶栏一键切换同步',
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        padding: const EdgeInsets.all(14),
                        children: [
                          CladeSegmentedControl<ThemeMode>(
                            expand: true,
                            selected: state.themeMode,
                            onChanged: state.setThemeMode,
                            items: const [
                              (
                                ThemeMode.system,
                                '跟随系统',
                                Icons.brightness_auto_outlined,
                              ),
                              (
                                ThemeMode.light,
                                '暖纸浅色',
                                Icons.wb_sunny_outlined,
                              ),
                              (
                                ThemeMode.dark,
                                '炭黑暗色',
                                Icons.dark_mode_outlined,
                              ),
                            ],
                          ),
                        ],
                      ),

                      const SizedBox(height: 32),

                      // 3. Auto Memory Extraction
                      _SectionHeader(
                        key: _sectionKeys[_SettingsSection.memory],
                        title: '长期记忆自动整理',
                        subtitle: '达到设定对话轮数后在后台静默提炼细节并更新前情摘要',
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          CladeSetRow(
                            title: '定时静默提炼长期记忆',
                            subtitle: '不打扰正常聊天，提炼结果可在「记忆」页随时审核与开关',
                            trailing: CladeSwitch(
                              value: state.autoMemoryEnabled,
                              onChanged: (v) => state.setAutoMemorySettings(
                                enabled: v,
                                interval: state.autoMemoryInterval,
                              ),
                            ),
                          ),
                          if (state.autoMemoryEnabled)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 12, 18, 14),
                              child: Row(
                                children: [
                                  Text(
                                    '触发间隔',
                                    style: TextStyle(
                                      color: warm.ink,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  CladeMonoTag(
                                    label: '每 ${state.autoMemoryInterval} 轮',
                                    highlight: true,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Slider(
                                      value: state.autoMemoryInterval.toDouble(),
                                      min: 4,
                                      max: 30,
                                      divisions: 26,
                                      onChanged: (val) =>
                                          state.setAutoMemorySettings(
                                        enabled: true,
                                        interval: val.round(),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),

                      const SizedBox(height: 32),

                      // 4. Local Backup
                      _SectionHeader(
                        key: _sectionKeys[_SettingsSection.backup],
                        title: '纯本地存储与迁移',
                        subtitle: '所有对话与记忆仅存于本机 SQLite，无云端账号依赖',
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          CladeSetRow(
                            leading: Icon(
                              Icons.upload_file_outlined,
                              size: 19,
                              color: warm.primary,
                            ),
                            title: '导出 JSON 备份',
                            subtitle: '打包所有人设、聊天记录和长期记忆（默认不含 API Key）',
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: warm.mutedSoft,
                            ),
                            onTap: _exportBackup,
                          ),
                          CladeSetRow(
                            leading: Icon(
                              Icons.download_outlined,
                              size: 19,
                              color: warm.primary,
                            ),
                            title: '从 JSON 导入恢复',
                            subtitle: '支持与现有数据增量合并或整库覆盖恢复',
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: warm.mutedSoft,
                            ),
                            onTap: _importBackup,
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
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: CladeFonts.serif(context, size: 20)),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle!,
                  style: TextStyle(color: warm.muted, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 12),
          trailing!,
        ],
      ],
    );
  }
}

class _SettingsNavItem extends StatefulWidget {
  const _SettingsNavItem({
    required this.icon,
    required this.label,
    this.badge,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String? badge;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_SettingsNavItem> createState() => _SettingsNavItemState();
}

class _SettingsNavItemState extends State<_SettingsNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: widget.active
                  ? warm.surfaceCard
                  : _hovered
                      ? warm.surfaceSoft
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(CladeRadius.control),
            ),
            child: Row(
              children: [
                Icon(
                  widget.icon,
                  size: 16,
                  color: widget.active ? warm.primary : warm.muted,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    widget.label,
                    style: TextStyle(
                      color: widget.active ? warm.ink : warm.muted,
                      fontSize: 13.5,
                      fontWeight:
                          widget.active ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ),
                if (widget.badge != null)
                  Text(
                    widget.badge!,
                    style: CladeFonts.mono(
                      context,
                      size: 11,
                      color: widget.active ? warm.primary : warm.mutedSoft,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Clade `.book-card` representation of an API provider.
class _ProviderBookCard extends StatefulWidget {
  const _ProviderBookCard({
    required this.provider,
    required this.isDefault,
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
  });

  final ApiProviderConfig provider;
  final bool isDefault;
  final VoidCallback onSelect;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_ProviderBookCard> createState() => _ProviderBookCardState();
}

class _ProviderBookCardState extends State<_ProviderBookCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          constraints: const BoxConstraints(minHeight: 138),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: widget.isDefault ? warm.surfaceCard : warm.canvas,
            borderRadius: BorderRadius.circular(CladeRadius.card),
            border: Border.all(
              color: widget.isDefault
                  ? warm.primary
                  : _hovered
                      ? warm.mutedSoft
                      : warm.hairline,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: warm.hoverShadow,
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.provider.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: CladeFonts.serif(context, size: 19),
                        ),
                      ),
                      if (widget.isDefault)
                        const CladePillBadge(label: '默认', accent: true),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CladeMonoTag(
                    label: widget.provider.model,
                    highlight: widget.isDefault,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.provider.normalizedBaseUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CladeFonts.mono(
                        context,
                        size: 11,
                        color: warm.mutedSoft,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CladeCircleButton(
                    icon: Icons.edit_outlined,
                    tooltip: '编辑',
                    size: 28,
                    iconSize: 14,
                    onTap: widget.onEdit,
                  ),
                  const SizedBox(width: 6),
                  CladeCircleButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: '删除',
                    size: 28,
                    iconSize: 14,
                    danger: true,
                    onTap: widget.onDelete,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportModeTile extends StatelessWidget {
  const _ImportModeTile({
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return CladeSetRow(
      onTap: onTap,
      leading: Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? warm.primary : warm.hairline,
            width: selected ? 5 : 1.5,
          ),
        ),
      ),
      title: title,
      subtitle: subtitle,
    );
  }
}

class _ProviderEditorForm extends StatefulWidget {
  const _ProviderEditorForm({this.existing});

  final ApiProviderConfig? existing;

  @override
  State<_ProviderEditorForm> createState() => _ProviderEditorFormState();
}

class _ProviderEditorFormState extends State<_ProviderEditorForm> {
  final _formKey = GlobalKey<FormState>();
  final _uuid = const Uuid();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;

  late double _temperature;
  late int _maxTokens;
  late int _contextLimit;

  bool _obscureKey = true;
  bool _loadingModels = false;
  bool _testing = false;
  String? _testMessage;
  bool? _testSuccess;
  List<String> _fetchedModels = [];

  static const _presets = [
    ('OpenAI', 'https://api.openai.com/v1', 'gpt-4o-mini'),
    ('DeepSeek', 'https://api.deepseek.com/v1', 'deepseek-chat'),
    ('OpenRouter', 'https://openrouter.ai/api/v1', 'anthropic/claude-sonnet-4'),
    ('SiliconFlow', 'https://api.siliconflow.cn/v1', 'Qwen/Qwen2.5-72B-Instruct'),
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _baseUrlCtrl = TextEditingController(
      text: e?.baseUrl ?? 'https://api.openai.com/v1',
    );
    _apiKeyCtrl = TextEditingController(text: e?.apiKey ?? '');
    _modelCtrl = TextEditingController(text: e?.model ?? '');
    _temperature = e?.temperature ?? 0.85;
    _maxTokens = e?.maxTokens ?? 2048;
    _contextLimit = e?.contextMessageLimit ?? 30;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  ApiProviderConfig _draft() {
    return ApiProviderConfig(
      id: widget.existing?.id ?? _uuid.v4(),
      name: _nameCtrl.text.trim().isEmpty ? '自定义 API' : _nameCtrl.text.trim(),
      baseUrl: _baseUrlCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      temperature: _temperature,
      maxTokens: _maxTokens,
      contextMessageLimit: _contextLimit,
      createdAt: widget.existing?.createdAt ?? DateTime.now(),
    );
  }

  Future<void> _fetchModels() async {
    setState(() {
      _loadingModels = true;
      _testMessage = null;
    });
    try {
      final models = await context.read<AppState>().fetchModels(_draft());
      if (!mounted) return;
      setState(() {
        _fetchedModels = models;
        if (_modelCtrl.text.trim().isEmpty && models.isNotEmpty) {
          _modelCtrl.text = models.first;
        }
        _testSuccess = true;
        _testMessage = '已获取 ${models.length} 个可用模型';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testSuccess = false;
        _testMessage = e.toString();
      });
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final res = await context.read<AppState>().testConnection(_draft());
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testSuccess = res.success;
      _testMessage = res.message;
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    await context.read<AppState>().saveProvider(_draft());
    if (mounted) {
      showCladeToast(context, 'API 配置已保存');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.existing == null) ...[
            Text(
              '常用预设（点击快速填充）',
              style: TextStyle(color: warm.muted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _presets.map((p) {
                return CladePillBadge(
                  label: p.$1,
                  onTap: () {
                    setState(() {
                      _nameCtrl.text = p.$1;
                      _baseUrlCtrl.text = p.$2;
                      _modelCtrl.text = p.$3;
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          TextFormField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '配置名称 *',
              hintText: '例如：DeepSeek / 我的中转站',
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? '请输入配置名称' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _baseUrlCtrl,
            style: CladeFonts.mono(context, size: 13, color: warm.ink),
            decoration: const InputDecoration(
              labelText: 'Base URL *',
              hintText: 'https://api.openai.com/v1',
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? '请输入 Base URL' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _apiKeyCtrl,
            obscureText: _obscureKey,
            style: CladeFonts.mono(context, size: 13, color: warm.ink),
            decoration: InputDecoration(
              labelText: 'API Key',
              hintText: 'sk-...',
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureKey
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                  color: warm.muted,
                ),
                onPressed: () => setState(() => _obscureKey = !_obscureKey),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  controller: _modelCtrl,
                  style: CladeFonts.mono(context, size: 13, color: warm.ink),
                  decoration: const InputDecoration(
                    labelText: '模型名称 (Model ID) *',
                    hintText: '例如：deepseek-chat / gpt-4o-mini',
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? '请输入模型名称' : null,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: OutlinedButton(
                  onPressed: _loadingModels ? null : _fetchModels,
                  child: _loadingModels
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: warm.primary,
                          ),
                        )
                      : const Text('拉取模型'),
                ),
              ),
            ],
          ),
          if (_fetchedModels.isNotEmpty) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _fetchedModels.contains(_modelCtrl.text)
                  ? _modelCtrl.text
                  : null,
              isExpanded: true,
              dropdownColor: warm.canvas,
              decoration: const InputDecoration(
                labelText: '从拉取到的模型中选择',
                isDense: true,
              ),
              items: _fetchedModels
                  .map(
                    (m) => DropdownMenuItem(
                      value: m,
                      child: Text(
                        m,
                        overflow: TextOverflow.ellipsis,
                        style: CladeFonts.mono(context, size: 12.5, color: warm.ink),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                if (val != null) setState(() => _modelCtrl.text = val);
              },
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              SizedBox(
                width: 132,
                child: Text(
                  'Temperature',
                  style: TextStyle(color: warm.muted, fontSize: 13),
                ),
              ),
              CladeMonoTag(label: _temperature.toStringAsFixed(2)),
              Expanded(
                child: Slider(
                  value: _temperature,
                  min: 0.0,
                  max: 1.5,
                  divisions: 30,
                  onChanged: (v) => setState(() => _temperature = v),
                ),
              ),
            ],
          ),
          Row(
            children: [
              SizedBox(
                width: 132,
                child: Text(
                  '携带上下文条数',
                  style: TextStyle(color: warm.muted, fontSize: 13),
                ),
              ),
              CladeMonoTag(label: '$_contextLimit 条'),
              Expanded(
                child: Slider(
                  value: _contextLimit.toDouble(),
                  min: 6,
                  max: 80,
                  divisions: 37,
                  onChanged: (v) => setState(() => _contextLimit = v.round()),
                ),
              ),
            ],
          ),
          if (_testMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: _testSuccess == true
                    ? warm.success.withValues(alpha: 0.12)
                    : warm.dangerWash,
                borderRadius: BorderRadius.circular(CladeRadius.tooltip),
                border: Border.all(
                  color: (_testSuccess == true ? warm.success : warm.danger)
                      .withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                _testMessage!,
                style: TextStyle(
                  color: _testSuccess == true ? warm.success : warm.danger,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Divider(height: 1, color: warm.hairlineSoft),
          const SizedBox(height: 14),
          Row(
            children: [
              OutlinedButton(
                onPressed: _testing ? null : _testConnection,
                child: Text(_testing ? '测试中…' : '测试连接'),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _save,
                child: const Text('保存配置'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
