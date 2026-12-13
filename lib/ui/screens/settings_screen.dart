import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/api_provider.dart';
import '../../data/models/backup_bundle.dart';
import '../../data/repositories/local_store.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<void> _openProviderEditor({ApiProviderConfig? existing}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ProviderEditorDialog(existing: existing),
    );
  }

  Future<void> _exportBackup() async {
    var includeProviders = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('导出本地数据备份'),
              content: SizedBox(
                width: 400,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('将所有朋友人设、聊天记录和长期记忆导出为一个 JSON 文件，方便在桌面端和 Android 之间迁移。'),
                    const SizedBox(height: 12),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: includeProviders,
                      onChanged: (v) =>
                          setDialogState(() => includeProviders = v ?? false),
                      title: const Text('同时导出 API 配置与 Key'),
                      subtitle: const Text('默认不勾选，避免误将密钥分享给他人'),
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
                  child: const Text('选择保存位置'),
                ),
              ],
            );
          },
        );
      },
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '导出成功（${bundle.personas.length} 位朋友 · ${bundle.messages.length} 条消息 · ${bundle.memories.length} 条记忆）',
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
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

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) {
              return AlertDialog(
                title: const Text('确认导入备份'),
                content: SizedBox(
                  width: 420,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '备份包含：${bundle.personas.length} 位朋友、${bundle.messages.length} 条聊天记录、${bundle.memories.length} 条记忆'
                        '${bundle.providers.isNotEmpty ? '、${bundle.providers.length} 个 API 配置' : ''}。',
                      ),
                      const SizedBox(height: 14),
                      RadioGroup<ImportMode>(
                        groupValue: mode,
                        onChanged: (v) {
                          if (v != null) setDialogState(() => mode = v);
                        },
                        child: const Column(
                          children: [
                            RadioListTile<ImportMode>(
                              contentPadding: EdgeInsets.zero,
                              value: ImportMode.merge,
                              title: Text('合并导入（推荐）'),
                              subtitle: Text('保留当前已有记录，按 ID 增量合并备份数据'),
                            ),
                            RadioListTile<ImportMode>(
                              contentPadding: EdgeInsets.zero,
                              value: ImportMode.replace,
                              title: Text('覆盖恢复'),
                              subtitle: Text('清空当前所有朋友与聊天记录，完全替换为备份内容'),
                            ),
                          ],
                        ),
                      ),
                      if (bundle.providers.isNotEmpty)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: importProviders,
                          onChanged: (v) => setDialogState(
                            () => importProviders = v ?? false,
                          ),
                          title: const Text('同时导入备份里的 API 配置'),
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
                    child: const Text('开始导入'),
                  ),
                ],
              );
            },
          );
        },
      );

      if (confirmed != true || !mounted) return;

      final res = await context.read<AppState>().restoreBackup(
            bundle,
            mode: mode,
            importProviders: importProviders,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '导入完成：${res.personasCount} 位朋友，${res.messagesCount} 条消息，${res.memoriesCount} 条记忆',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final state = context.watch<AppState>();

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 48),
            children: [
              // 1. API Providers
              Row(
                children: [
                  Text(
                    'API 接口配置（OpenAI 兼容）',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: () => _openProviderEditor(),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('添加接口'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (state.providers.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Icon(Icons.key_outlined, size: 32, color: warm.textMuted),
                        const SizedBox(height: 8),
                        Text(
                          '尚未添加任何 API 接口',
                          style: TextStyle(
                            color: warm.textPrimary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '支持 OpenAI、DeepSeek、OpenRouter、硅基流动及任意兼容中转站，所有密钥仅保存在本机。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: warm.textMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                )
              else
                ...state.providers.map((provider) {
                  final isDefault = provider.id == state.defaultProviderId;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        leading: RadioGroup<String>(
                          groupValue: state.defaultProviderId,
                          onChanged: (v) {
                            if (v != null) state.setDefaultProvider(v);
                          },
                          child: Radio<String>(value: provider.id),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                provider.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (isDefault) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: warm.accentSoft,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '默认',
                                  style: TextStyle(
                                    color: warm.accent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          '${provider.model} · ${provider.normalizedBaseUrl}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: warm.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '编辑',
                              icon: Icon(
                                Icons.edit_outlined,
                                size: 19,
                                color: warm.textSecondary,
                              ),
                              onPressed: () =>
                                  _openProviderEditor(existing: provider),
                            ),
                            IconButton(
                              tooltip: '删除',
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 19,
                                color: warm.danger,
                              ),
                              onPressed: () => state.deleteProvider(provider.id),
                            ),
                          ],
                        ),
                        onTap: () => state.setDefaultProvider(provider.id),
                      ),
                    ),
                  );
                }),

              const SizedBox(height: 24),

              // 2. Appearance
              Text('外观主题', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_outlined, size: 18),
                        label: Text('跟随系统'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.wb_sunny_outlined, size: 18),
                        label: Text('纸感浅色'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined, size: 18),
                        label: Text('柔和暗黑'),
                      ),
                    ],
                    selected: {state.themeMode},
                    onSelectionChanged: (set) {
                      if (set.isNotEmpty) state.setThemeMode(set.first);
                    },
                  ),
                ),
              ),

              const SizedBox(height: 24),

              // 3. Auto memory extraction
              Text('长期记忆自动整理', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      value: state.autoMemoryEnabled,
                      onChanged: (v) => state.setAutoMemorySettings(
                        enabled: v,
                        interval: state.autoMemoryInterval,
                      ),
                      title: const Text('定时静默提炼长期记忆'),
                      subtitle: Text(
                        '聊天满设定轮数后在后台提炼值得记住的细节并更新前情摘要，不打扰对话。',
                        style: TextStyle(color: warm.textSecondary, fontSize: 12.5),
                      ),
                    ),
                    if (state.autoMemoryEnabled) ...[
                      Divider(height: 1, color: warm.border),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                        child: Row(
                          children: [
                            Text(
                              '触发间隔：每 ${state.autoMemoryInterval} 轮对话',
                              style: TextStyle(color: warm.textSecondary),
                            ),
                            Expanded(
                              child: Slider(
                                value: state.autoMemoryInterval.toDouble(),
                                min: 4,
                                max: 30,
                                divisions: 26,
                                activeColor: warm.accent,
                                onChanged: (val) => state.setAutoMemorySettings(
                                  enabled: true,
                                  interval: val.round(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 24),

              // 4. Local data backup
              Text('纯本地存储与迁移', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.upload_file_outlined, color: warm.accent),
                      title: const Text('导出 JSON 备份'),
                      subtitle: const Text('打包所有人设、聊天记录和长期记忆'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _exportBackup,
                    ),
                    Divider(height: 1, color: warm.border),
                    ListTile(
                      leading:
                          Icon(Icons.download_outlined, color: warm.accent),
                      title: const Text('从 JSON 导入恢复'),
                      subtitle: const Text('支持与现有数据增量合并或整库覆盖'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _importBackup,
                    ),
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

class _ProviderEditorDialog extends StatefulWidget {
  const _ProviderEditorDialog({this.existing});

  final ApiProviderConfig? existing;

  @override
  State<_ProviderEditorDialog> createState() => _ProviderEditorDialogState();
}

class _ProviderEditorDialogState extends State<_ProviderEditorDialog> {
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
    ('DeepSeek', 'https://api.deepseek.com/v1', 'deepseek-flash'),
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
      name: _nameCtrl.text.trim().isEmpty
          ? '自定义 API'
          : _nameCtrl.text.trim(),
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
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return AlertDialog(
      title: Text(widget.existing == null ? '添加 OpenAI 兼容 API' : '编辑 API 配置'),
      content: SizedBox(
        width: 480,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.existing == null) ...[
                  Text(
                    '常用预设（点击快速填充）',
                    style: TextStyle(color: warm.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _presets.map((p) {
                      return ActionChip(
                        label: Text(p.$1, style: const TextStyle(fontSize: 12)),
                        onPressed: () {
                          setState(() {
                            _nameCtrl.text = p.$1;
                            _baseUrlCtrl.text = p.$2;
                            _modelCtrl.text = p.$3;
                          });
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 14),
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
                  decoration: InputDecoration(
                    labelText: 'API Key',
                    hintText: 'sk-...',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 19,
                      ),
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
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
                        decoration: const InputDecoration(
                          labelText: '模型名称 (Model ID) *',
                          hintText: '例如：deepseek-flash / gpt-4o-mini',
                        ),
                        validator: (v) =>
                            (v == null || v.trim().isEmpty) ? '请输入模型名称' : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: OutlinedButton(
                        onPressed: _loadingModels ? null : _fetchModels,
                        child: _loadingModels
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('拉取'),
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
                    decoration: const InputDecoration(
                      labelText: '从拉取到的模型中选择',
                      isDense: true,
                    ),
                    items: _fetchedModels
                        .map(
                          (m) => DropdownMenuItem(
                            value: m,
                            child: Text(m, overflow: TextOverflow.ellipsis),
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
                    Text(
                      '温度 (Temperature): ${_temperature.toStringAsFixed(2)}',
                      style: TextStyle(color: warm.textSecondary, fontSize: 13),
                    ),
                    Expanded(
                      child: Slider(
                        value: _temperature,
                        min: 0.0,
                        max: 1.5,
                        divisions: 30,
                        activeColor: warm.accent,
                        onChanged: (v) => setState(() => _temperature = v),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text(
                      '携带上下文条数: $_contextLimit 条',
                      style: TextStyle(color: warm.textSecondary, fontSize: 13),
                    ),
                    Expanded(
                      child: Slider(
                        value: _contextLimit.toDouble(),
                        min: 6,
                        max: 80,
                        divisions: 37,
                        activeColor: warm.accent,
                        onChanged: (v) =>
                            setState(() => _contextLimit = v.round()),
                      ),
                    ),
                  ],
                ),
                if (_testMessage != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (_testSuccess == true ? warm.success : warm.danger)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _testMessage!,
                      style: TextStyle(
                        color:
                            _testSuccess == true ? warm.success : warm.danger,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _testing ? null : _testConnection,
          child: Text(_testing ? '测试中…' : '测试连接'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
