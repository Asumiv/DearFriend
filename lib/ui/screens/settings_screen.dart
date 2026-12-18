import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/local_storage_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/api_provider.dart';
import '../../data/models/backup_bundle.dart';
import '../../data/models/persona.dart';
import '../../data/repositories/local_store.dart';
import '../../services/desktop_window_service.dart';
import '../../services/token_estimator.dart';
import '../widgets/about_section.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_detail_page.dart';
import '../widgets/clade_ui.dart';
import '../widgets/cloud_sync_section.dart';
import '../widgets/im_channel_widgets.dart';
import '../widgets/local_storage_section.dart';
import '../widgets/provider_routing_section.dart';

/// Standalone route wrapper around [SettingsView].
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            CladeDetailHeader(
              title: l10n.paletteSettingsTitle,
            ),
            const Expanded(child: SettingsView()),
          ],
        ),
      ),
    );
  }
}

enum _SettingsSection {
  providers,
  imChannels,
  general,
  chatMemory,
  localStorage,
  backup,
  about,
}

/// Embeddable Clade `.settings-shell` settings workspace.
class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  final _scrollController = ScrollController();
  final _viewportKey = GlobalKey();
  final _sectionKeys = {
    _SettingsSection.providers: GlobalKey(),
    _SettingsSection.imChannels: GlobalKey(),
    _SettingsSection.general: GlobalKey(),
    _SettingsSection.chatMemory: GlobalKey(),
    _SettingsSection.localStorage: GlobalKey(),
    _SettingsSection.backup: GlobalKey(),
    _SettingsSection.about: GlobalKey(),
  };

  final ValueNotifier<_SettingsSection> _activeSection =
      ValueNotifier<_SettingsSection>(_SettingsSection.providers);
  final ValueNotifier<int?> _debounceDraftMs = ValueNotifier<int?>(null);
  final ValueNotifier<int?> _autoMemoryDraftInterval = ValueNotifier<int?>(null);
  bool _isWideLayout = false;
  double _lastScrollSamplePx = -1000;
  int _programmaticScrollSeq = 0;
  bool _isProgrammaticScroll = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _activeSection.dispose();
    _debounceDraftMs.dispose();
    _autoMemoryDraftInterval.dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (_isProgrammaticScroll || !_isWideLayout || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final pixels = position.pixels;

    if (pixels <= 8) {
      _lastScrollSamplePx = pixels;
      if (_activeSection.value != _SettingsSection.providers) {
        _activeSection.value = _SettingsSection.providers;
      }
      return;
    }

    if (position.maxScrollExtent > 0 && pixels >= position.maxScrollExtent - 8) {
      _lastScrollSamplePx = pixels;
      if (_activeSection.value != _SettingsSection.about) {
        _activeSection.value = _SettingsSection.about;
      }
      return;
    }

    // Throttle expensive RenderBox.localToGlobal lookups while scrolling smoothly.
    if ((pixels - _lastScrollSamplePx).abs() < 18) return;
    _lastScrollSamplePx = pixels;

    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) return;
    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;

    var current = _SettingsSection.providers;
    for (final section in _SettingsSection.values) {
      final box =
          _sectionKeys[section]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final relativeTop = box.localToGlobal(Offset.zero).dy - viewportTop;
      if (relativeTop <= 120) {
        current = section;
      } else {
        break;
      }
    }

    if (current != _activeSection.value) {
      _activeSection.value = current;
    }
  }

  Future<void> _jumpToSection(_SettingsSection section) async {
    final seq = ++_programmaticScrollSeq;
    _activeSection.value = section;
    _isProgrammaticScroll = true;

    try {
      if (section == _SettingsSection.providers &&
          _scrollController.hasClients) {
        await _scrollController.animateTo(
          0,
          duration: CladeMotion.page,
          curve: CladeMotion.editorial,
        );
      } else {
        final ctx = _sectionKeys[section]?.currentContext;
        if (ctx != null) {
          await Scrollable.ensureVisible(
            ctx,
            duration: CladeMotion.page,
            curve: CladeMotion.editorial,
            alignment: 0.04,
          );
        }
      }
    } finally {
      if (mounted && seq == _programmaticScrollSeq) {
        _isProgrammaticScroll = false;
        _lastScrollSamplePx =
            _scrollController.hasClients ? _scrollController.position.pixels : 0;
      }
    }
  }

  Future<void> _openProviderEditor({ApiProviderConfig? existing}) async {
    final l10n = context.l10n;
    await showCladeModal<void>(
      context: context,
      title: existing == null
          ? l10n.addProviderModalTitle
          : l10n.editProviderModalTitle,
      subtitle: l10n.providerModalSub,
      maxWidth: 540,
      bodyBuilder: (_) => _ProviderEditorForm(existing: existing),
    );
  }

  Future<void> _exportBackup() async {
    final l10n = context.l10n;
    var includeProviders = false;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: l10n.exportModalTitle,
      subtitle: l10n.exportModalSub,
      maxWidth: 460,
      bodyBuilder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final warm = ctx.warm;
            final t = ctx.l10n;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.exportModalDesc,
                  style: TextStyle(color: warm.body, fontSize: 13.5, height: 1.55),
                ),
                const SizedBox(height: 6),
                Text(
                  t.localStorageBackupExclusions,
                  style: TextStyle(color: warm.muted, fontSize: 12.5, height: 1.45),
                ),
                const SizedBox(height: 14),
                CladeSetCard(
                  children: [
                    CladeSetRow(
                      title: t.includeProvidersTitle,
                      subtitle: t.includeProvidersSub,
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
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.chooseSaveLocation),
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
        dialogTitle: l10n.exportDialogTitle,
        fileName: fileName,
        mimeType: 'application/json',
        bytes: bytes,
        darwinOptions: const DarwinOptions(saveExtensions: ['json']),
        windowsOptions: const WindowsOptions(saveExtensions: ['json']),
      );

      if (!mounted) return;
      if (savedUri != null) {
        showCladeToast(
          context,
          l10n.exportSuccessToast(
            bundle.personas.length,
            bundle.messages.length,
            bundle.memories.length,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.exportFailToast(e), isError: true);
    }
  }

  Future<void> _importBackup() async {
    final l10n = context.l10n;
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
        title: l10n.importModalTitle,
        subtitle: l10n.importModalSummary(
          bundle.personas.length,
          bundle.messages.length,
          bundle.memories.length,
          bundle.providers.length,
        ),
        maxWidth: 480,
        bodyBuilder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) {
              final t = ctx.l10n;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CladeSetCard(
                    children: [
                      _ImportModeTile(
                        selected: mode == ImportMode.merge,
                        title: t.importMergeTitle,
                        subtitle: t.importMergeSub,
                        onTap: () =>
                            setDialogState(() => mode = ImportMode.merge),
                      ),
                      _ImportModeTile(
                        selected: mode == ImportMode.replace,
                        title: t.importReplaceTitle,
                        subtitle: t.importReplaceSub,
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
                          title: t.importIncludeProviders,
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
            child: Text(ctx.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.startImport),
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
        l10n.importSuccessToast(
          res.personasCount,
          res.messagesCount,
          res.memoriesCount,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.importFailToast(e), isError: true);
    }
  }

  Widget _buildSectionBlock({
    required List<Widget> children,
    double bottomSpacing = 32,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomSpacing),
      child: RepaintBoundary(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final state = context.watch<AppState>();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= 860;
    _isWideLayout = isWide;
    final isCompact = screenWidth < 600;
    final showDesktopWindowSection = DesktopWindowService.isSystemTraySupported;

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.gears),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Clade left .settings-nav sidebar on wide screens (isolated from
            // scroll body rebuilds via ValueListenableBuilder + RepaintBoundary)
            if (isWide)
              RepaintBoundary(
                child: Container(
                  width: 224,
                  padding: const EdgeInsets.fromLTRB(20, 28, 16, 24),
                  decoration: BoxDecoration(
                    border: Border(right: BorderSide(color: warm.hairlineSoft)),
                  ),
                  child: ValueListenableBuilder<_SettingsSection>(
                    valueListenable: _activeSection,
                    builder: (context, activeSection, _) {
                      return SingleChildScrollView(
                        primary: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(left: 10, bottom: 12),
                              child: Text(
                                l10n.settingsDirectory,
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
                              label: l10n.settingsNavProviders,
                              badge: '${state.providers.length}',
                              active: activeSection == _SettingsSection.providers,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.providers),
                            ),
                            _SettingsNavItem(
                              icon: Icons.hub_outlined,
                              label: l10n.settingsNavImChannels,
                              badge: state.imChannels.isEmpty
                                  ? '0'
                                  : '${state.onlineImChannelsCount}/${state.imChannels.length}',
                              active:
                                  activeSection == _SettingsSection.imChannels,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.imChannels),
                            ),
                            _SettingsNavItem(
                              icon: Icons.tune_rounded,
                              label: l10n.settingsNavGeneral,
                              active: activeSection == _SettingsSection.general,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.general),
                            ),
                            _SettingsNavItem(
                              icon: Icons.forum_outlined,
                              label: l10n.settingsNavChatMemory,
                              active:
                                  activeSection == _SettingsSection.chatMemory,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.chatMemory),
                            ),
                            _SettingsNavItem(
                              icon: Icons.storage_rounded,
                              label: l10n.localStorageTitle,
                              active: activeSection == _SettingsSection.localStorage,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.localStorage),
                            ),
                            _SettingsNavItem(
                              icon: Icons.inventory_2_outlined,
                              label: l10n.settingsNavBackup,
                              active: activeSection == _SettingsSection.backup,
                              onTap: () =>
                                  _jumpToSection(_SettingsSection.backup),
                            ),
                            _SettingsNavItem(
                              icon: Icons.info_outline_rounded,
                              label: l10n.settingsNavAbout,
                              active: activeSection == _SettingsSection.about,
                              onTap: () => _jumpToSection(_SettingsSection.about),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),

            // Right .settings-main scrolling canvas isolated in its own GPU layer
            // with per-section RepaintBoundary texture caching so scrolling
            // translates cached layers instead of rasterizing cards each frame.
            Expanded(
              key: _viewportKey,
              child: RepaintBoundary(
                child: SingleChildScrollView(
                  key: const ValueKey('settings-content-scroll'),
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(
                    isCompact ? 16 : 28,
                    isCompact ? 20 : 28,
                    isCompact ? 16 : 28,
                    isCompact ? 48 : 72,
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildSectionBlock(
                            bottomSpacing: 28,
                            children: [
                              Text(
                                l10n.settingsHeadline,
                                style: CladeFonts.serif(
                                  context,
                                  size: 30,
                                  letterSpacing: -0.35,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                l10n.settingsSubtitle,
                                style: TextStyle(
                                  color: warm.muted,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),

                          // 1. API Providers (.book-grid / selectable tiles)
                          _buildSectionBlock(
                            children: [
                              _SectionHeader(
                                key: _sectionKeys[_SettingsSection.providers],
                                title: l10n.apiSectionTitle,
                                subtitle: l10n.apiSectionSub,
                                trailing: FilledButton.icon(
                                  onPressed: () => _openProviderEditor(),
                                  icon: const Icon(Icons.add_rounded, size: 17),
                                  label: Text(l10n.addProvider),
                                ),
                              ),
                              const SizedBox(height: 12),
                      if (state.providers.isEmpty)
                        CladeEmptyState(
                          icon: Icons.key_outlined,
                          title: l10n.noProvidersTitle,
                          subtitle: l10n.noProvidersSub,
                          action: FilledButton.icon(
                            onPressed: () => _openProviderEditor(),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: Text(l10n.addFirstProvider),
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
                                    label: l10n.addProviderCardTitle,
                                    subtitle: l10n.addProviderCardSub,
                                    minHeight: 138,
                                    onTap: () => _openProviderEditor(),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                      ],
                    ),

                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          title: l10n.apiRoutesTitle,
                          subtitle: l10n.apiRoutesIntro,
                        ),
                        const SizedBox(height: 12),
                        const ProviderRoutingSection(),
                      ],
                    ),

                    // 1.5 External IM Channels (QQ Official / OneBot v11)
                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.imChannels],
                        title: l10n.imChannelsSectionTitle,
                        subtitle: l10n.imChannelsSectionSub,
                        trailing: FilledButton.icon(
                          onPressed: state.personas.isEmpty
                              ? null
                              : () => showImChannelEditorModal(context),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: Text(l10n.addImChannel),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (state.imChannels.isEmpty)
                        CladeEmptyState(
                          icon: Icons.hub_outlined,
                          title: l10n.noImChannelsTitle,
                          subtitle: l10n.noImChannelsSub,
                          action: FilledButton.icon(
                            onPressed: state.personas.isEmpty
                                ? null
                                : () => showImChannelEditorModal(context),
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: Text(l10n.addFirstImChannel),
                          ),
                        )
                      else
                        LayoutBuilder(
                          builder: (ctx, constraints) {
                            final cols = constraints.maxWidth >= 560 ? 2 : 1;
                            final cardWidth =
                                (constraints.maxWidth - (cols - 1) * 14) / cols;
                            final personaById = <String, Persona>{
                              for (final p in state.personas) p.id: p,
                            };
                            return Wrap(
                              spacing: 14,
                              runSpacing: 14,
                              children: [
                                ...state.imChannels.map((channel) {
                                  return SizedBox(
                                    width: cardWidth,
                                    child: ImChannelBookCard(
                                      binding: channel,
                                      persona: personaById[channel.personaId],
                                      status: state.imChannelStatus(channel.id),
                                      onToggleEnabled: (v) =>
                                          state.toggleImChannelEnabled(
                                        channel.id,
                                        v,
                                      ),
                                      onEdit: () => showImChannelEditorModal(
                                        context,
                                        existing: channel,
                                      ),
                                      onDelete: () => confirmDeleteImChannel(
                                        context,
                                        channel,
                                      ),
                                    ),
                                  );
                                }),
                                SizedBox(
                                  width: cardWidth,
                                  child: CladeDashedCardButton(
                                    icon: Icons.add_rounded,
                                    label: l10n.addImChannelCardTitle,
                                    subtitle: l10n.addImChannelCardSub,
                                    minHeight: 152,
                                    onTap: () =>
                                        showImChannelEditorModal(context),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),

                      ],
                    ),

                    // 3. General (Appearance + Language + Desktop Window)
                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.general],
                        title: l10n.generalSectionTitle,
                        subtitle: l10n.generalSectionSub,
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          _LabeledSettingBlock(
                            isCompact: isCompact,
                            title: l10n.appearanceTitle,
                            subtitle: l10n.appearanceSub,
                            child: CladeSegmentedControl<ThemeMode>(
                              expand: true,
                              selected: state.themeMode,
                              onChanged: state.setThemeMode,
                              items: [
                                (
                                  ThemeMode.system,
                                  l10n.themeSystem,
                                  Icons.brightness_auto_outlined,
                                ),
                                (
                                  ThemeMode.light,
                                  l10n.themeLight,
                                  Icons.wb_sunny_outlined,
                                ),
                                (
                                  ThemeMode.dark,
                                  l10n.themeDark,
                                  Icons.dark_mode_outlined,
                                ),
                              ],
                            ),
                          ),
                          _LabeledSettingBlock(
                            isCompact: isCompact,
                            title: l10n.languageTitle,
                            subtitle: l10n.languageSub,
                            child: CladeSegmentedControl<AppLanguage>(
                              expand: true,
                              selected: state.language,
                              onChanged: state.setLanguage,
                              items: const [
                                (AppLanguage.zhHans, '简体中文', null),
                                (AppLanguage.zhHant, '繁體中文', null),
                                (AppLanguage.en, 'English', null),
                              ],
                            ),
                          ),
                          if (showDesktopWindowSection)
                            CladeSetRow(
                              title: l10n.minimizeToTrayTitle,
                              subtitle: l10n.minimizeToTraySub,
                              trailing: CladeSwitch(
                                value: state.minimizeToTrayOnClose,
                                onChanged: state.setMinimizeToTrayOnClose,
                              ),
                            ),
                        ],
                      ),

                      ],
                    ),

                    // 4. Chat & Memory (Debounce + Proactive + Auto Memory)
                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.chatMemory],
                        title: l10n.chatMemorySectionTitle,
                        subtitle: l10n.chatMemorySectionSub,
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          _LabeledSettingBlock(
                            isCompact: isCompact,
                            title: l10n.messageTimeTitle,
                            subtitle: l10n.messageTimeHint,
                            child: Semantics(
                              label: l10n.messageTimeTitle,
                              child: DropdownButtonFormField<MessageTimeMode>(
                                key: const ValueKey('chat-message-time-setting'),
                                initialValue: state.messageTimeMode,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                items: [
                                  for (final mode in MessageTimeMode.values)
                                    DropdownMenuItem(
                                      value: mode,
                                      child: Text(l10n.messageTimeOption(mode)),
                                    ),
                                ],
                                onChanged: (mode) {
                                  if (mode != null) state.setMessageTimeMode(mode);
                                },
                              ),
                            ),
                          ),
                          CladeSetRow(
                            title: l10n.debounceToggleTitle,
                            subtitle: l10n.debounceToggleSub,
                            trailing: CladeSwitch(
                              value: state.messageDebounceEnabled,
                              onChanged: (v) => state.setMessageDebounceSettings(
                                enabled: v,
                                delayMs: state.messageDebounceMs,
                              ),
                            ),
                          ),
                          if (state.messageDebounceEnabled)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 12, 18, 14),
                              child: ValueListenableBuilder<int?>(
                                valueListenable: _debounceDraftMs,
                                builder: (context, draftMs, _) {
                                  final effectiveMs =
                                      (draftMs ?? state.messageDebounceMs)
                                          .clamp(
                                            AppState.minMessageDebounceMs,
                                            AppState.maxMessageDebounceMs,
                                          );
                                  final slider = Slider(
                                    value: effectiveMs.toDouble(),
                                    min: AppState.minMessageDebounceMs
                                        .toDouble(),
                                    max: AppState.maxMessageDebounceMs
                                        .toDouble(),
                                    divisions: 11,
                                    onChanged: (val) =>
                                        _debounceDraftMs.value =
                                            (val / 500).round() * 500,
                                    onChangeEnd: (val) {
                                      final snapped =
                                          (val / 500).round() * 500;
                                      _debounceDraftMs.value = null;
                                      state.setMessageDebounceSettings(
                                        enabled: true,
                                        delayMs: snapped,
                                      );
                                    },
                                  );
                                  if (isCompact) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              l10n.debounceDelayLabel,
                                              style: TextStyle(
                                                color: warm.ink,
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            const Spacer(),
                                            CladeMonoTag(
                                              label: l10n.debounceDelayValue(
                                                effectiveMs,
                                              ),
                                              highlight: true,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        slider,
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Text(
                                        l10n.debounceDelayLabel,
                                        style: TextStyle(
                                          color: warm.ink,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      CladeMonoTag(
                                        label: l10n.debounceDelayValue(
                                          effectiveMs,
                                        ),
                                        highlight: true,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(child: slider),
                                    ],
                                  );
                                },
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          CladeSetRow(
                            title: l10n.proactiveMasterTitle,
                            subtitle: l10n.proactiveMasterSub,
                            trailing: CladeSwitch(
                              value: state.proactiveCheckinEnabled,
                              onChanged: (v) =>
                                  state.setProactiveSettings(enabled: v),
                            ),
                          ),
                          if (state.proactiveCheckinEnabled) ...[
                            CladeSetRow(
                              title: l10n.quietHoursTitle,
                              subtitle: l10n.quietHoursSub,
                              trailing: CladeSwitch(
                                value: state.quietHoursEnabled,
                                onChanged: (v) => state.setProactiveSettings(
                                  quietHoursEnabled: v,
                                ),
                              ),
                            ),
                            if (state.quietHoursEnabled)
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(18, 10, 18, 14),
                                child: Wrap(
                                  spacing: 12,
                                  runSpacing: 10,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    CladeHourDropdown(
                                      label: l10n.quietHoursStartLabel,
                                      value: state.quietHoursStart,
                                      onChanged: (h) =>
                                          state.setProactiveSettings(
                                        quietHoursStart: h,
                                      ),
                                    ),
                                    Text(
                                      '—',
                                      style: CladeFonts.mono(
                                        context,
                                        size: 12.5,
                                        color: warm.mutedSoft,
                                      ),
                                    ),
                                    CladeHourDropdown(
                                      label: l10n.quietHoursEndLabel,
                                      value: state.quietHoursEnd,
                                      onChanged: (h) =>
                                          state.setProactiveSettings(
                                        quietHoursEnd: h,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            CladeSetRow(
                              title: l10n.proactiveDeliverImTitle,
                              subtitle: l10n.proactiveDeliverImSub,
                              trailing: CladeSwitch(
                                value: state.proactiveDeliverToIm,
                                onChanged: (v) =>
                                    state.setProactiveSettings(deliverToIm: v),
                              ),
                            ),
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 10, 18, 12),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.info_outline_rounded,
                                    size: 14,
                                    color: warm.mutedSoft,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      l10n.proactivePerPersonaHint,
                                      style: TextStyle(
                                        color: warm.muted,
                                        fontSize: 12,
                                        height: 1.4,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),

                      const SizedBox(height: 12),

                      // Auto Memory Extraction & Context Compression card
                      CladeSetCard(
                        children: [
                          CladeSetRow(
                            title: l10n.autoMemoryToggleTitle,
                            subtitle: l10n.autoMemoryToggleSub,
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
                              child: ValueListenableBuilder<int?>(
                                valueListenable: _autoMemoryDraftInterval,
                                builder: (context, draftInterval, _) {
                                  final effectiveInterval =
                                      (draftInterval ?? state.autoMemoryInterval)
                                          .clamp(2, 30);
                                  final slider = Slider(
                                    value: effectiveInterval.toDouble(),
                                    min: 2,
                                    max: 30,
                                    divisions: 28,
                                    onChanged: (val) =>
                                        _autoMemoryDraftInterval.value =
                                            val.round(),
                                    onChangeEnd: (val) {
                                      final rounded = val.round();
                                      _autoMemoryDraftInterval.value = null;
                                      state.setAutoMemorySettings(
                                        enabled: true,
                                        interval: rounded,
                                      );
                                    },
                                  );
                                  if (isCompact) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              l10n.triggerInterval,
                                              style: TextStyle(
                                                color: warm.ink,
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            const Spacer(),
                                            CladeMonoTag(
                                              label: l10n.everyNTurns(
                                                effectiveInterval,
                                              ),
                                              highlight: true,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        slider,
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Text(
                                        l10n.triggerInterval,
                                        style: TextStyle(
                                          color: warm.ink,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      CladeMonoTag(
                                        label: l10n.everyNTurns(
                                          effectiveInterval,
                                        ),
                                        highlight: true,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(child: slider),
                                    ],
                                  );
                                },
                              ),
                            ),
                          CladeSetRow(
                            title: l10n.autoCompressTitle,
                            subtitle: l10n.autoCompressSub,
                            trailing: CladeSwitch(
                              value: state.autoCompressEnabled,
                              onChanged: state.setAutoCompressEnabled,
                            ),
                          ),
                          if (state.providers.length > 1)
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 12, 18, 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.compressProviderTitle,
                                    style: TextStyle(
                                      color: warm.ink,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    l10n.compressProviderSub,
                                    style: TextStyle(
                                      color: warm.muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  DropdownButtonFormField<String?>(
                                    initialValue: state.compressProviderId,
                                    isExpanded: true,
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      contentPadding: EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                    ),
                                    items: [
                                      DropdownMenuItem<String?>(
                                        value: null,
                                        child: Text(
                                          l10n.followPersonaModel,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      ...state.providers.map(
                                        (p) => DropdownMenuItem<String?>(
                                          value: p.id,
                                          child: Text(
                                            '${p.name} (${p.model})',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ),
                                    ],
                                    onChanged: state.setCompressProviderId,
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),

                      ],
                    ),

                    // 5. Local storage
                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.localStorage],
                          title: l10n.localStorageTitle,
                          subtitle: l10n.localStorageSubtitle,
                        ),
                        const SizedBox(height: 12),
                        LocalStorageSection(
                          inspect: state.inspectLocalStorage,
                          previewCache: state.previewLocalCacheCleanup,
                          clearCache: state.clearLocalCache,
                          onExportBackup: _exportBackup,
                        ),
                      ],
                    ),

                    // 6. Cloud Sync & Local Backup
                    _buildSectionBlock(
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.backup],
                        title: l10n.backupTitle,
                        subtitle: l10n.backupSub,
                      ),
                      const SizedBox(height: 12),
                      const CloudSyncSection(),
                      const SizedBox(height: 12),
                      CladeSetCard(
                        children: [
                          CladeSetRow(
                            leading: Icon(
                              Icons.upload_file_outlined,
                              size: 19,
                              color: warm.primary,
                            ),
                            title: l10n.exportBackupTitle,
                            subtitle: l10n.exportBackupSub,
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
                            title: l10n.importBackupTitle,
                            subtitle: l10n.importBackupSub,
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

                    // 7. About
                    _buildSectionBlock(
                      bottomSpacing: 0,
                      children: [
                        _SectionHeader(
                          key: _sectionKeys[_SettingsSection.about],
                          title: l10n.aboutTitle,
                          subtitle: l10n.aboutSub,
                        ),
                        const SizedBox(height: 12),
                        AboutSection(isCompact: isCompact),
                      ],
                    ),
                        ],
                      ),
                    ),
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

class _LabeledSettingBlock extends StatelessWidget {
  const _LabeledSettingBlock({
    required this.isCompact,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final bool isCompact;
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final horizontalPadding = isCompact ? 12.0 : 18.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 14, horizontalPadding, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              color: warm.ink,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              color: warm.muted,
              fontSize: 12,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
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
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, hoverT, _) {
              final bg = widget.active
                  ? warm.surfaceCard
                  : warm.surfaceSoft.withValues(alpha: hoverT);
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                decoration: BoxDecoration(
                  color: bg,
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
                          fontWeight: widget.active
                              ? FontWeight.w500
                              : FontWeight.w400,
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
              );
            },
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
    final l10n = context.l10n;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onSelect,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, t, inner) {
            final borderColor = widget.isDefault
                ? warm.primary
                : Color.lerp(warm.hairline, warm.mutedSoft, t)!;
            return Container(
              constraints: const BoxConstraints(minHeight: 138),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: widget.isDefault ? warm.surfaceCard : warm.canvas,
                borderRadius: BorderRadius.circular(CladeRadius.card),
                border: Border.all(color: borderColor),
                boxShadow: t > 0.01
                    ? [
                        BoxShadow(
                          color: warm.hoverShadow.withValues(
                            alpha: warm.hoverShadow.a * t,
                          ),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: inner,
            );
          },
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
                        CladePillBadge(label: l10n.defaultBadge, accent: true),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      CladeMonoTag(
                        label: widget.provider.protocol.displayShortName,
                      ),
                      CladeMonoTag(
                        label: widget.provider.model,
                        highlight: widget.isDefault,
                      ),
                      CladeMonoTag(
                        label:
                            '${l10n.contextLimitValue(widget.provider.contextMessageLimit)} · ${widget.provider.contextTokenLimit <= 0 ? l10n.contextUnlimited : TokenEstimator.formatCompact(widget.provider.contextTokenLimit)}',
                      ),
                    ],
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
                    tooltip: l10n.edit,
                    size: 28,
                    iconSize: 14,
                    onTap: widget.onEdit,
                  ),
                  const SizedBox(width: 6),
                  CladeCircleButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: l10n.delete,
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

  late final String _providerId;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;

  late ApiProtocol _protocol;
  late double _temperature;
  late int _maxTokens;
  late int _contextLimit;
  late int _contextTokenLimit;

  static const _contextLimitPresets = [30, 80, 150, 300, 0];
  static const _tokenLimitPresets = [16384, 32000, 64000, 128000, 0];

  bool _obscureKey = true;
  bool _loadingModels = false;
  bool _testing = false;
  String? _testMessage;
  bool? _testSuccess;
  List<String> _fetchedModels = [];

  static const _presets = [
    (
      'OpenAI',
      ApiProtocol.openAi,
      'https://api.openai.com/v1',
      'gpt-4o-mini',
    ),
    (
      'Anthropic',
      ApiProtocol.anthropic,
      'https://api.anthropic.com/v1',
      'claude-sonnet-4-5',
    ),
    (
      'Gemini',
      ApiProtocol.gemini,
      'https://generativelanguage.googleapis.com/v1beta',
      'gemini-2.5-flash',
    ),
    (
      'DeepSeek',
      ApiProtocol.openAi,
      'https://api.deepseek.com/v1',
      'deepseek-flash',
    ),
    (
      'OpenRouter',
      ApiProtocol.openAi,
      'https://openrouter.ai/api/v1',
      'anthropic/claude-sonnet-4',
    ),
    (
      'SiliconFlow',
      ApiProtocol.openAi,
      'https://api.siliconflow.cn/v1',
      'Qwen/Qwen2.5-72B-Instruct',
    ),
  ];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _providerId = e?.id ?? _uuid.v4();
    _protocol = e?.protocol ?? ApiProtocol.openAi;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _baseUrlCtrl = TextEditingController(
      text: e?.baseUrl ?? _protocol.defaultBaseUrl,
    );
    _apiKeyCtrl = TextEditingController(text: e?.apiKey ?? '');
    _modelCtrl = TextEditingController(text: e?.model ?? '');
    _temperature = (e?.temperature ?? 0.85).clamp(0.0, _protocol.maxTemperature);
    _maxTokens = e?.maxTokens ?? 2048;
    _contextLimit =
        e?.contextMessageLimit ?? ApiProviderConfig.defaultContextMessageLimit;
    _contextTokenLimit =
        e?.contextTokenLimit ?? ApiProviderConfig.defaultContextTokenLimit;
  }

  void _selectProtocol(ApiProtocol next) {
    if (_protocol == next) return;
    final currentUrl = _baseUrlCtrl.text.trim();
    final isDefaultUrl = currentUrl.isEmpty ||
        ApiProtocol.values.any((p) => p.defaultBaseUrl == currentUrl);
    setState(() {
      _protocol = next;
      if (isDefaultUrl) {
        _baseUrlCtrl.text = next.defaultBaseUrl;
      }
      if (_temperature > next.maxTemperature) {
        _temperature = next.maxTemperature;
      }
      _fetchedModels = [];
      _testMessage = null;
      _testSuccess = null;
    });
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
      id: _providerId,
      name: _nameCtrl.text.trim().isEmpty ? 'Custom API' : _nameCtrl.text.trim(),
      baseUrl: _baseUrlCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      protocol: _protocol,
      temperature: _temperature,
      maxTokens: _maxTokens,
      contextMessageLimit: _contextLimit,
      contextTokenLimit: _contextTokenLimit,
      createdAt: widget.existing?.createdAt ?? DateTime.now(),
    );
  }

  Future<bool> _allowEndpoint(ApiProviderConfig draft) async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    final security = draft.endpointSecurity;
    if (security == ApiEndpointSecurity.https ||
        security == ApiEndpointSecurity.loopbackHttp) {
      return true;
    }
    if (security != ApiEndpointSecurity.lanHttp) {
      setState(() {
        _testSuccess = false;
        _testMessage = l10n.apiEndpointError(security);
      });
      return false;
    }
    if (await state.hasLanHttpConsent(draft)) return mounted;
    if (!mounted) return false;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: l10n.lanHttpTitle,
      maxWidth: 460,
      bodyBuilder: (_) => Text(l10n.lanHttpWarning(draft.normalizedBaseUrl)),
      actionsBuilder: (dialogContext) => [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.allowLanHttp),
        ),
      ],
    );
    if (confirmed != true || !mounted) return false;
    final saved = await state.confirmLanHttp(draft);
    if (!saved && mounted) {
      setState(() {
        _testSuccess = false;
        _testMessage = l10n.apiEndpointError(security);
      });
    }
    return saved && mounted;
  }

  Future<void> _fetchModels() async {
    final draft = _draft();
    if (!await _allowEndpoint(draft) || !mounted) return;
    final l10n = context.l10n;
    setState(() {
      _loadingModels = true;
      _testMessage = null;
    });
    try {
      final models = await context.read<AppState>().fetchModels(draft);
      if (!mounted) return;
      setState(() {
        _fetchedModels = models;
        if (_modelCtrl.text.trim().isEmpty && models.isNotEmpty) {
          _modelCtrl.text = models.first;
        }
        _testSuccess = true;
        _testMessage = l10n.fetchedModelsToast(models.length);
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
    final draft = _draft();
    if (!await _allowEndpoint(draft) || !mounted) return;
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final res = await context.read<AppState>().testConnection(draft);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testSuccess = res.success;
      _testMessage = res.message;
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final draft = _draft();
    if (!await _allowEndpoint(draft) || !mounted) return;
    final l10n = context.l10n;
    await context.read<AppState>().saveProvider(draft);
    if (mounted) {
      showCladeToast(context, l10n.providerSavedToast);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.existing == null) ...[
            Text(
              l10n.presetsHint,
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
                      _protocol = p.$2;
                      _nameCtrl.text = p.$1;
                      _baseUrlCtrl.text = p.$3;
                      _modelCtrl.text = p.$4;
                      if (_temperature > _protocol.maxTemperature) {
                        _temperature = _protocol.maxTemperature;
                      }
                      _fetchedModels = [];
                      _testMessage = null;
                      _testSuccess = null;
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          Text(
            l10n.apiProtocolLabel,
            style: TextStyle(color: warm.muted, fontSize: 12.5),
          ),
          const SizedBox(height: 6),
          CladeSegmentedControl<ApiProtocol>(
            expand: true,
            selected: _protocol,
            onChanged: _selectProtocol,
            items: [
              (ApiProtocol.openAi, l10n.apiProtocolOpenAi, null),
              (ApiProtocol.anthropic, l10n.apiProtocolAnthropic, null),
              (ApiProtocol.gemini, l10n.apiProtocolGemini, null),
            ],
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _nameCtrl,
            decoration: InputDecoration(
              labelText: l10n.providerNameLabel,
              hintText: l10n.providerNameHint,
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? l10n.providerNameRequired : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _baseUrlCtrl,
            style: CladeFonts.mono(context, size: 13, color: warm.ink),
            decoration: InputDecoration(
              labelText: 'Base URL *',
              hintText: _protocol.defaultBaseUrl,
            ),
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? l10n.baseUrlRequired : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _apiKeyCtrl,
            obscureText: _obscureKey,
            style: CladeFonts.mono(context, size: 13, color: warm.ink),
            decoration: InputDecoration(
              labelText: 'API Key',
              hintText: _protocol.apiKeyHint,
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
                  decoration: InputDecoration(
                    labelText: l10n.modelIdLabel,
                    hintText: l10n.modelIdHintFor(_protocol),
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? l10n.modelIdRequired : null,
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
                      : Text(l10n.fetchModels),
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
              decoration: InputDecoration(
                labelText: l10n.pickFetchedModel,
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
                  value: _temperature.clamp(0.0, _protocol.maxTemperature),
                  min: 0.0,
                  max: _protocol.maxTemperature,
                  divisions: (_protocol.maxTemperature * 20).round(),
                  onChanged: (v) => setState(() => _temperature = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.contextLimitLabel,
                  style: TextStyle(color: warm.muted, fontSize: 13),
                ),
              ),
              CladeMonoTag(
                label: l10n.contextLimitValue(_contextLimit),
                highlight: _contextLimit == 0 || _contextLimit >= 150,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _contextLimitPresets.map((preset) {
              final selected = _contextLimit == preset;
              return _PresetChip(
                label: l10n.contextLimitValue(preset),
                selected: selected,
                onTap: () => setState(() => _contextLimit = preset),
              );
            }).toList(),
          ),
          if (_contextLimit > 0)
            Slider(
              value: _contextLimit.clamp(10, 300).toDouble(),
              min: 10,
              max: 300,
              divisions: 29,
              onChanged: (v) => setState(() => _contextLimit = v.round()),
            )
          else
            const SizedBox(height: 12),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.contextTokenLimitLabel,
                  style: TextStyle(color: warm.muted, fontSize: 13),
                ),
              ),
              CladeMonoTag(
                label: _contextTokenLimit <= 0
                    ? l10n.contextUnlimited
                    : '${TokenEstimator.formatCompact(_contextTokenLimit)} tokens',
                highlight: _contextTokenLimit >= 64000 || _contextTokenLimit == 0,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            l10n.contextTokenLimitHint,
            style: TextStyle(color: warm.mutedSoft, fontSize: 11.5),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _tokenLimitPresets.map((preset) {
              final selected = _contextTokenLimit == preset;
              return _PresetChip(
                label: preset <= 0
                    ? l10n.contextUnlimited
                    : TokenEstimator.formatCompact(preset),
                selected: selected,
                onTap: () => setState(() => _contextTokenLimit = preset),
              );
            }).toList(),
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
                child: Text(
                  _testing ? l10n.testingConnection : l10n.testConnection,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l10n.cancel),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _save,
                child: Text(l10n.saveConfig),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: selected ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, t, _) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Color.lerp(warm.surfaceSoft, warm.primaryWash, t),
                borderRadius: BorderRadius.circular(CladeRadius.control),
                border: Border.all(
                  color: Color.lerp(warm.hairline, warm.primary, t)!,
                ),
              ),
              child: Text(
                label,
                style: CladeFonts.mono(
                  context,
                  size: 11.5,
                  color: Color.lerp(warm.muted, warm.primary, t),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
