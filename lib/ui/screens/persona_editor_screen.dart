import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';
import '../../services/desktop_window_service.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_ui.dart';
import '../widgets/im_channel_widgets.dart';
import '../widgets/persona_avatar.dart';
import 'care_screen.dart';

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
  late bool _proactiveEnabled;
  late int _proactiveIdleHours;
  bool _greetingInitialized = false;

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
    _greetingCtrl = TextEditingController(text: e?.greeting ?? '');
    _promptCtrl = TextEditingController(text: e?.systemPrompt ?? '');
    _avatarColor = e?.avatarColor ?? kWarmAvatarColors.first;
    _avatarImagePath = e?.avatarImagePath;
    _humanizedPacing = e?.humanizedPacing ?? true;
    _providerId = e?.providerId;
    _proactiveEnabled = e?.proactiveEnabled ?? true;
    _proactiveIdleHours = e?.proactiveIdleHours ?? Persona.defaultProactiveIdleHours;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_greetingInitialized && !_isEditing && _greetingCtrl.text.isEmpty) {
      _greetingCtrl.text = context.l10n.defaultGreeting;
      _greetingInitialized = true;
    }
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

  Persona _previewPersona(AppL10n l10n) {
    final now = DateTime.now();
    return Persona(
      id: widget.existing?.id ?? 'preview',
      name: _nameCtrl.text.trim().isEmpty
          ? l10n.createNewFriend
          : _nameCtrl.text.trim(),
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
    final l10n = context.l10n;
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.image,
        compressionQuality: 0,
        darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.compatible,
        ),
      );
      if (picked == null || !mounted) return;

      final bytes = await picked.readAsBytes();
      if (!mounted) return;

      if (bytes.isNotEmpty) {
        final storedPath = await context.read<AppState>().imageStore.saveAvatarBytes(
              bytes: bytes,
              originalFileName: picked.name,
            );
        if (!mounted) return;
        setState(() => _avatarImagePath = storedPath);
        return;
      }

      if (picked.path != null) {
        setState(() => _avatarImagePath = picked.path);
      }
    } catch (e) {
      if (mounted) {
        showCladeToast(context, l10n.imagePickFailedToast(e), isError: true);
      }
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final state = context.read<AppState>();
    final l10n = context.l10n;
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
      proactiveEnabled: _proactiveEnabled,
      proactiveIdleHours: _proactiveIdleHours,
      conversationSummary: base?.conversationSummary ?? '',
      turnsSinceMemoryExtract: base?.turnsSinceMemoryExtract ?? 0,
      lastProactiveAt: base?.lastProactiveAt,
      createdAt: base?.createdAt ?? now,
      updatedAt: now,
    );

    await state.savePersona(persona, isNew: !_isEditing);
    if (mounted) {
      showCladeToast(
        context,
        _isEditing ? l10n.personaSavedToast : l10n.personaCreatedToast(persona.name),
      );
      Navigator.pop(context);
    }
  }

  Future<void> _triggerProactiveTest() async {
    final existing = widget.existing;
    if (existing == null) return;
    final state = context.read<AppState>();
    final l10n = context.l10n;
    try {
      final outcome = await state.triggerProactiveCheckin(
        existing.id,
        manual: true,
      );
      if (!mounted) return;
      if (outcome.sent) {
        if (outcome.imDeliveredCount > 0) {
          showCladeToast(
            context,
            l10n.proactiveSentWithImToast(
              existing.name,
              outcome.imDeliveredCount,
            ),
          );
        } else if (outcome.imErrors.isNotEmpty) {
          showCladeToast(
            context,
            l10n.proactiveSentImWarnToast(
              existing.name,
              outcome.imErrors.first,
            ),
            isError: true,
            duration: const Duration(seconds: 5),
          );
        } else {
          showCladeToast(context, l10n.proactiveSentToast(existing.name));
        }
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.proactiveFailedToast(e), isError: true);
    }
  }

  Future<void> _confirmDelete() async {
    final existing = widget.existing;
    if (existing == null) return;
    final l10n = context.l10n;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: l10n.deletePersonaTitle(existing.name),
      subtitle: l10n.cannotBeUndone,
      maxWidth: 440,
      bodyBuilder: (ctx) => Text(
        ctx.l10n.deletePersonaBody,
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
          child: Text(ctx.l10n.confirmDelete),
        ),
      ],
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().deletePersona(existing.id);
      if (mounted) {
        showCladeToast(context, l10n.personaDeletedToast(existing.name));
        Navigator.pop(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final state = context.watch<AppState>();
    final providers = state.providers;
    final validProviderId =
        providers.any((p) => p.id == _providerId) ? _providerId : null;
    final boundChannels = _isEditing
        ? state.imChannelsForPersona(widget.existing!.id)
        : const [];

    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            // Clade 52px flat editorial header
            DesktopWindowDragBar(
              height: 52,
              padding: EdgeInsets.only(
                left: DesktopWindowService.isMacOSDesktop ? 76 : 16,
                right: DesktopWindowService.isWindowsDesktop ? 10 : 16,
              ),
              decoration: BoxDecoration(
                color: warm.canvas,
                border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
              ),
              child: Row(
                children: [
                  CladeCircleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: l10n.back,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  IgnorePointer(
                    child: Text(
                      _isEditing
                          ? l10n.editPersonaScreenTitle
                          : l10n.createPersonaScreenTitle,
                      style: CladeFonts.serif(context, size: 19),
                    ),
                  ),
                  const Spacer(),
                  if (_isEditing) ...[
                    CladeCircleButton(
                      icon: Icons.delete_outline_rounded,
                      tooltip: l10n.deletePersonaTooltip,
                      danger: true,
                      onTap: _confirmDelete,
                    ),
                    const SizedBox(width: 10),
                  ],
                  FilledButton(
                    onPressed: _save,
                    child: Text(l10n.save),
                  ),
                  if (DesktopWindowService.isWindowsDesktop)
                    const DesktopWindowControls(),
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
                                        persona: _previewPersona(l10n),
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
                                                  ? l10n.namePlaceholderTitle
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
                                                  label: Text(
                                                    l10n.pickLocalImage,
                                                  ),
                                                ),
                                                if (_avatarImagePath != null)
                                                  TextButton(
                                                    onPressed: () => setState(
                                                      () => _avatarImagePath =
                                                          null,
                                                    ),
                                                    child: Text(
                                                      l10n.restoreSymbolAvatar,
                                                    ),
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
                                    l10n.avatarToneAndSymbol,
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
                                          child: TweenAnimationBuilder<double>(
                                            tween: Tween<double>(
                                              end: selected ? 1.0 : 0.0,
                                            ),
                                            duration: CladeMotion.fast,
                                            curve: CladeMotion.editorial,
                                            builder: (context, t, inner) {
                                              return Container(
                                                width: 26,
                                                height: 26,
                                                padding:
                                                    const EdgeInsets.all(2.5),
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: Color.lerp(
                                                      Colors.transparent,
                                                      warm.ink,
                                                      t,
                                                    )!,
                                                    width: 1.6,
                                                  ),
                                                ),
                                                child: inner,
                                              );
                                            },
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
                                          child: TweenAnimationBuilder<double>(
                                            tween: Tween<double>(
                                              end: selected ? 1.0 : 0.0,
                                            ),
                                            duration: CladeMotion.fast,
                                            curve: CladeMotion.editorial,
                                            builder: (context, t, inner) {
                                              return Container(
                                                width: 34,
                                                height: 34,
                                                decoration: BoxDecoration(
                                                  color: Color.lerp(
                                                    warm.canvas.withValues(
                                                      alpha: 0.45,
                                                    ),
                                                    warm.canvas,
                                                    t,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                    CladeRadius.control,
                                                  ),
                                                  border: Border.all(
                                                    color: Color.lerp(
                                                      warm.hairline,
                                                      warm.primary,
                                                      t,
                                                    )!,
                                                  ),
                                                ),
                                                alignment: Alignment.center,
                                                child: inner,
                                              );
                                            },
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
                              l10n.personaSettingsSection,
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
                                            decoration: InputDecoration(
                                              labelText: l10n.friendNameLabel,
                                              hintText: l10n.friendNameHint,
                                            ),
                                            onChanged: (_) => setState(() {}),
                                            validator: (v) =>
                                                (v == null || v.trim().isEmpty)
                                                    ? l10n.friendNameRequired
                                                    : null,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: TextFormField(
                                            controller: _nicknameCtrl,
                                            decoration: InputDecoration(
                                              labelText: l10n.nicknameLabel,
                                              hintText: l10n.nicknameHint,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _taglineCtrl,
                                      decoration: InputDecoration(
                                        labelText: l10n.taglineLabel,
                                        hintText: l10n.taglineHint,
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _promptCtrl,
                                      minLines: 5,
                                      maxLines: 12,
                                      decoration: InputDecoration(
                                        labelText: l10n.systemPromptLabel,
                                        hintText: l10n.systemPromptHint,
                                        alignLabelWithHint: true,
                                      ),
                                    ),
                                    const SizedBox(height: 14),
                                    TextFormField(
                                      controller: _greetingCtrl,
                                      minLines: 2,
                                      maxLines: 4,
                                      decoration: InputDecoration(
                                        labelText: l10n.greetingLabel,
                                        hintText: l10n.greetingHint,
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
                              l10n.pacingAndRoutingSection,
                              style: CladeFonts.serif(context, size: 19),
                            ),
                            const SizedBox(height: 10),
                            CladeSetCard(
                              children: [
                                CladeSetRow(
                                  title: l10n.humanizedPacingTitle,
                                  subtitle: l10n.humanizedPacingSub,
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
                                    decoration: InputDecoration(
                                      labelText: l10n.boundApiLabel,
                                    ),
                                    items: [
                                      DropdownMenuItem<String?>(
                                        value: null,
                                        child: Text(l10n.followGlobalDefaultApi),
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

                            const SizedBox(height: 22),

                            // 3.5 Proactive Check-ins & Commitment Reminders
                            Text(
                              l10n.personaProactiveSection,
                              style: CladeFonts.serif(context, size: 19),
                            ),
                            const SizedBox(height: 10),
                            CladeSetCard(
                              children: [
                                CladeSetRow(
                                  title: l10n.personaProactiveToggleTitle,
                                  subtitle: l10n.personaProactiveToggleSub,
                                  trailing: CladeSwitch(
                                    value: _proactiveEnabled,
                                    onChanged: (v) =>
                                        setState(() => _proactiveEnabled = v),
                                  ),
                                ),
                                if (_proactiveEnabled)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      18,
                                      12,
                                      18,
                                      16,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          l10n.personaProactiveIdleLabel,
                                          style: TextStyle(
                                            color: warm.muted,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 7,
                                          runSpacing: 7,
                                          children: Persona
                                              .proactiveIdleHourOptions
                                              .map((hours) {
                                            final active =
                                                _proactiveIdleHours == hours;
                                            return MouseRegion(
                                              cursor: SystemMouseCursors.click,
                                              child: GestureDetector(
                                                onTap: () => setState(
                                                  () =>
                                                      _proactiveIdleHours = hours,
                                                ),
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 11,
                                                    vertical: 6,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: active
                                                        ? warm.primaryWash
                                                        : warm.surfaceSoft,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      CladeRadius.control,
                                                    ),
                                                    border: Border.all(
                                                      color: active
                                                          ? warm.primary
                                                          : warm.hairline,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    l10n.proactiveIdleHoursOption(
                                                      hours,
                                                    ),
                                                    style: CladeFonts.mono(
                                                      context,
                                                      size: 12,
                                                      color: active
                                                          ? warm.primary
                                                          : warm.muted,
                                                      weight: active
                                                          ? FontWeight.w600
                                                          : FontWeight.w400,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            );
                                          }).toList(),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (_isEditing)
                                  ListTile(
                                    leading: const Icon(Icons.event_available_outlined),
                                    title: Text(l10n.careTitle),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                                      builder: (_) => CareScreen(personaId: widget.existing!.id),
                                    )),
                                  ),
                                if (_isEditing)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      18,
                                      10,
                                      18,
                                      14,
                                    ),
                                    child: Row(
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: state
                                                  .isSendingProactiveFor(
                                                    widget.existing!.id,
                                                  )
                                              ? null
                                              : _triggerProactiveTest,
                                          icon: state.isSendingProactiveFor(
                                            widget.existing!.id,
                                          )
                                              ? SizedBox(
                                                  width: 13,
                                                  height: 13,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 1.8,
                                                    color: warm.primary,
                                                  ),
                                                )
                                              : const Icon(
                                                  Icons.auto_awesome_outlined,
                                                  size: 15,
                                                ),
                                          label: Text(
                                            l10n.triggerProactiveNowButton,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),

                            const SizedBox(height: 22),

                            // 4. External IM Channels (QQ Official / OneBot v11)
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    l10n.personaImChannelsSection,
                                    style: CladeFonts.serif(context, size: 19),
                                  ),
                                ),
                                if (_isEditing)
                                  OutlinedButton.icon(
                                    onPressed: () => showImChannelEditorModal(
                                      context,
                                      lockedPersonaId: widget.existing!.id,
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                      minimumSize: const Size(0, 32),
                                    ),
                                    icon: const Icon(Icons.add_rounded, size: 15),
                                    label: Text(l10n.personaBindImChannel),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (!_isEditing)
                              CladeSetCard(
                                padding: const EdgeInsets.all(16),
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.hub_outlined,
                                        size: 18,
                                        color: warm.mutedSoft,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          l10n.personaImSaveFirstHint,
                                          style: TextStyle(
                                            color: warm.muted,
                                            fontSize: 13,
                                            height: 1.45,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              )
                            else if (boundChannels.isEmpty)
                              CladeSetCard(
                                children: [
                                  CladeSetRow(
                                    leading: Icon(
                                      Icons.hub_outlined,
                                      size: 18,
                                      color: warm.mutedSoft,
                                    ),
                                    title: l10n.personaImChannelsEmpty,
                                    subtitle: l10n.imChannelsSectionSub,
                                    onTap: () => showImChannelEditorModal(
                                      context,
                                      lockedPersonaId: widget.existing!.id,
                                    ),
                                  ),
                                ],
                              )
                            else
                              CladeSetCard(
                                children: boundChannels.map((channel) {
                                  final st = state.imChannelStatus(channel.id);
                                  final statusCol =
                                      imStatusColor(warm, channel, st);
                                  final statusText =
                                      imStatusLabel(l10n, channel, st);
                                  final label =
                                      channel.displayName.trim().isNotEmpty
                                          ? channel.displayName.trim()
                                          : imChannelTypeShortLabel(
                                              l10n,
                                              channel.type,
                                            );
                                  final detail = st.accountLabel != null &&
                                          st.accountLabel!.isNotEmpty &&
                                          st.isOnline
                                      ? '${imChannelTypeShortLabel(l10n, channel.type)} · $statusText · ${st.accountLabel}'
                                      : '${imChannelTypeShortLabel(l10n, channel.type)} · $statusText';
                                  return CladeSetRow(
                                    leading: Container(
                                      width: 9,
                                      height: 9,
                                      decoration: BoxDecoration(
                                        color: statusCol,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    title: label,
                                    subtitle: detail,
                                    onTap: () => showImChannelEditorModal(
                                      context,
                                      existing: channel,
                                      lockedPersonaId: widget.existing!.id,
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        CladeSwitch(
                                          value: channel.enabled,
                                          onChanged: (v) =>
                                              state.toggleImChannelEnabled(
                                            channel.id,
                                            v,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        CladeCircleButton(
                                          icon: Icons.delete_outline_rounded,
                                          tooltip: l10n.delete,
                                          size: 28,
                                          iconSize: 14,
                                          danger: true,
                                          onTap: () => confirmDeleteImChannel(
                                            context,
                                            channel,
                                          ),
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
