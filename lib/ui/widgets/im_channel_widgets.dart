import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/im_channel_binding.dart';
import '../../data/models/persona.dart';
import 'clade_ui.dart';
import 'persona_avatar.dart';

/// Opens the Clade modal editor for creating or editing an external IM channel
/// binding (QQ Official Bot / OneBot v11).
Future<void> showImChannelEditorModal(
  BuildContext context, {
  ImChannelBinding? existing,
  String? lockedPersonaId,
}) {
  final l10n = context.l10n;
  return showCladeModal<void>(
    context: context,
    title: existing == null
        ? l10n.addImChannelModalTitle
        : l10n.editImChannelModalTitle,
    subtitle: l10n.imChannelModalSub,
    maxWidth: 560,
    bodyBuilder: (_) => _ImChannelEditorForm(
      existing: existing,
      lockedPersonaId: lockedPersonaId,
    ),
  );
}

/// Confirms and deletes an [ImChannelBinding] (cleaning OS Keychain secrets).
Future<void> confirmDeleteImChannel(
  BuildContext context,
  ImChannelBinding binding,
) async {
  final l10n = context.l10n;
  final confirmed = await showCladeModal<bool>(
    context: context,
    title: l10n.imChannelDeleteConfirmTitle,
    maxWidth: 440,
    bodyBuilder: (ctx) => Text(
      ctx.l10n.imChannelDeleteConfirmBody,
      style: TextStyle(color: ctx.warm.body, fontSize: 13.5, height: 1.55),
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
  if (confirmed == true && context.mounted) {
    await context.read<AppState>().deleteImChannel(binding.id);
    if (context.mounted) {
      showCladeToast(context, l10n.imChannelDeletedToast);
    }
  }
}

Color imStatusColor(WarmPalette warm, ImChannelBinding binding, ImChannelRuntimeStatus status) {
  if (!binding.enabled) return warm.mutedSoft;
  return switch (status.state) {
    ImConnectionState.connected => warm.success,
    ImConnectionState.connecting || ImConnectionState.reconnecting => warm.warning,
    ImConnectionState.error => warm.danger,
    ImConnectionState.disconnected => warm.mutedSoft,
  };
}

String imStatusLabel(AppL10n l10n, ImChannelBinding binding, ImChannelRuntimeStatus status) {
  if (!binding.enabled) return l10n.imStatusDisabled;
  return switch (status.state) {
    ImConnectionState.connected => l10n.imStatusConnected,
    ImConnectionState.connecting => l10n.imStatusConnecting,
    ImConnectionState.reconnecting => l10n.imStatusReconnecting,
    ImConnectionState.error => l10n.imStatusError,
    ImConnectionState.disconnected => l10n.imStatusDisconnected,
  };
}

String imChannelTypeShortLabel(AppL10n l10n, ImChannelType type) {
  return switch (type) {
    ImChannelType.qqOfficial => l10n.imChannelQqOfficialShort,
    ImChannelType.oneBotV11 => l10n.imChannelOneBotShort,
  };
}

/// Small live status badge used in persona lists / cards.
class ImOnlinePill extends StatelessWidget {
  const ImOnlinePill({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5.5 : 7,
        vertical: compact ? 1.5 : 2.5,
      ),
      decoration: BoxDecoration(
        color: warm.success.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(CladeRadius.full),
        border: Border.all(color: warm.success.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5.5,
            height: 5.5,
            decoration: BoxDecoration(
              color: warm.success,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            compact ? l10n.imSourceBadgeQq : l10n.imChannelOnlineBadge,
            style: CladeFonts.mono(
              context,
              size: compact ? 9.5 : 10.5,
              color: warm.success,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Editorial Clade card displaying an [ImChannelBinding] and its live status.
class ImChannelBookCard extends StatefulWidget {
  const ImChannelBookCard({
    super.key,
    required this.binding,
    required this.persona,
    required this.status,
    required this.onToggleEnabled,
    required this.onEdit,
    required this.onDelete,
  });

  final ImChannelBinding binding;
  final Persona? persona;
  final ImChannelRuntimeStatus status;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<ImChannelBookCard> createState() => _ImChannelBookCardState();
}

class _ImChannelBookCardState extends State<ImChannelBookCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final b = widget.binding;
    final st = widget.status;
    final statusCol = imStatusColor(warm, b, st);
    final statusText = imStatusLabel(l10n, b, st);
    final title = b.displayName.trim().isNotEmpty
        ? b.displayName.trim()
        : '${widget.persona?.name ?? 'Friend'} · ${imChannelTypeShortLabel(l10n, b.type)}';
    final missingOneBotWhitelist =
        b.type == ImChannelType.oneBotV11 && b.allowedSenderIds.isEmpty;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
        duration: CladeMotion.fast,
        curve: CladeMotion.editorial,
        builder: (context, hoverT, child) {
          final borderColor = st.isOnline && b.enabled
              ? Color.lerp(warm.success.withValues(alpha: 0.55), warm.success, hoverT)!
              : Color.lerp(warm.hairline, warm.mutedSoft, hoverT)!;
          return Container(
            constraints: const BoxConstraints(minHeight: 152),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: b.enabled ? warm.surfaceCard : warm.canvas,
              borderRadius: BorderRadius.circular(CladeRadius.card),
              border: Border.all(color: borderColor),
              boxShadow: hoverT > 0.05
                  ? [
                      BoxShadow(
                        color: warm.hoverShadow.withValues(alpha: hoverT * 0.14),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: child,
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
                    if (widget.persona != null) ...[
                      PersonaAvatar(persona: widget.persona!, size: 28),
                      const SizedBox(width: 9),
                    ],
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: CladeFonts.serif(context, size: 18),
                      ),
                    ),
                    const SizedBox(width: 8),
                    CladeSwitch(
                      value: b.enabled,
                      onChanged: widget.onToggleEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    CladeMonoTag(
                      label: imChannelTypeShortLabel(l10n, b.type),
                      highlight: b.enabled,
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: statusCol.withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(CladeRadius.full),
                        border: Border.all(
                          color: statusCol.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: statusCol,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            st.accountLabel != null &&
                                    st.accountLabel!.isNotEmpty &&
                                    st.isOnline
                                ? '$statusText · ${st.accountLabel}'
                                : statusText,
                            style: CladeFonts.mono(
                              context,
                              size: 10.5,
                              color: statusCol,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (missingOneBotWhitelist)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: warm.warning.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(CladeRadius.pill),
                        ),
                        child: Text(
                          l10n.imWhitelistMissingHint,
                          style: CladeFonts.mono(
                            context,
                            size: 10,
                            color: warm.warning,
                          ),
                        ),
                      ),
                  ],
                ),
                if (st.lastError != null &&
                    st.lastError!.trim().isNotEmpty &&
                    b.enabled) ...[
                  const SizedBox(height: 8),
                  Text(
                    st.lastError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: warm.danger,
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ],
                if (st.lastSeenSenderId != null &&
                    st.lastSeenSenderId!.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.imLastSeenSender(st.lastSeenSenderId!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: CladeFonts.mono(
                            context,
                            size: 10.5,
                            color: warm.muted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      CladeCircleButton(
                        icon: Icons.copy_rounded,
                        tooltip: l10n.imCopySenderTooltip,
                        size: 24,
                        iconSize: 12.5,
                        onTap: () {
                          Clipboard.setData(
                            ClipboardData(text: st.lastSeenSenderId!),
                          );
                          showCladeToast(context, l10n.imSenderCopiedToast);
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    b.type == ImChannelType.qqOfficial
                        ? 'AppID: ${b.appId.trim().isEmpty ? "-" : b.appId.trim()}'
                        : b.normalizedEndpointUrl,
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
    );
  }
}

class _ImChannelEditorForm extends StatefulWidget {
  const _ImChannelEditorForm({
    this.existing,
    this.lockedPersonaId,
  });

  final ImChannelBinding? existing;
  final String? lockedPersonaId;

  @override
  State<_ImChannelEditorForm> createState() => _ImChannelEditorFormState();
}

class _ImChannelEditorFormState extends State<_ImChannelEditorForm> {
  final _formKey = GlobalKey<FormState>();
  final _uuid = const Uuid();

  late ImChannelType _type;
  late String _personaId;
  late bool _enabled;
  late bool _sandbox;
  late bool _allowGroupAt;
  late ImPacingMode _pacingMode;
  late int _minReplyIntervalMs;

  late final TextEditingController _nameCtrl;
  late final TextEditingController _appIdCtrl;
  late final TextEditingController _endpointCtrl;
  late final TextEditingController _secretCtrl;
  late final TextEditingController _whitelistCtrl;

  bool _obscureSecret = true;
  bool _testing = false;
  bool? _testSuccess;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final state = context.read<AppState>();
    final fallbackPersona = widget.lockedPersonaId ??
        state.activePersonaId ??
        (state.personas.isNotEmpty ? state.personas.first.id : '');

    _type = e?.type ?? ImChannelType.qqOfficial;
    _personaId = e?.personaId ?? fallbackPersona;
    _enabled = e?.enabled ?? true;
    _sandbox = e?.sandbox ?? false;
    _allowGroupAt = e?.allowGroupAt ?? false;
    _pacingMode = e?.pacingMode ?? ImPacingMode.followPersona;
    _minReplyIntervalMs =
        e?.minReplyIntervalMs ?? ImChannelBinding.defaultMinReplyIntervalMs;

    _nameCtrl = TextEditingController(text: e?.displayName ?? '');
    _appIdCtrl = TextEditingController(text: e?.appId ?? '');
    _endpointCtrl = TextEditingController(
      text: (e?.endpointUrl.isNotEmpty ?? false)
          ? e!.endpointUrl
          : 'ws://127.0.0.1:3001',
    );
    _secretCtrl = TextEditingController(text: e?.secret ?? '');
    _whitelistCtrl = TextEditingController(text: e?.allowedSenderIdsRaw ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _appIdCtrl.dispose();
    _endpointCtrl.dispose();
    _secretCtrl.dispose();
    _whitelistCtrl.dispose();
    super.dispose();
  }

  ImChannelBinding _buildDraft() {
    final now = DateTime.now();
    final e = widget.existing;
    return ImChannelBinding(
      id: e?.id ?? _uuid.v4(),
      personaId: _personaId,
      type: _type,
      displayName: _nameCtrl.text.trim(),
      enabled: _enabled,
      appId: _appIdCtrl.text.trim(),
      endpointUrl: _endpointCtrl.text.trim(),
      secret: _secretCtrl.text.trim(),
      allowedSenderIdsRaw: _whitelistCtrl.text.trim(),
      sandbox: _sandbox,
      allowGroupAt: _allowGroupAt,
      pacingMode: _pacingMode,
      minReplyIntervalMs: _minReplyIntervalMs,
      createdAt: e?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _testConnection() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _testing = true;
      _testMessage = null;
      _testSuccess = null;
    });

    final state = context.read<AppState>();
    final l10n = context.l10n;
    final result = await state.testImChannelConnection(_buildDraft());
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testSuccess = result.success;
      _testMessage = result.success
          ? (result.latencyMs != null
              ? l10n.imTestSuccessWithLatency(result.message, result.latencyMs!)
              : result.message)
          : l10n.imTestFailedPrefix(result.message);
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_personaId.isEmpty) return;

    final state = context.read<AppState>();
    final l10n = context.l10n;
    await state.saveImChannel(_buildDraft());
    if (mounted) {
      showCladeToast(context, l10n.imChannelSavedToast);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final personas = context.watch<AppState>().personas;
    final validPersonaId = personas.any((p) => p.id == _personaId)
        ? _personaId
        : (personas.isNotEmpty ? personas.first.id : null);
    if (validPersonaId != null && validPersonaId != _personaId) {
      _personaId = validPersonaId;
    }

    final draft = _buildDraft();

    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Channel type selector
          CladeSegmentedControl<ImChannelType>(
            expand: true,
            selected: _type,
            onChanged: (v) => setState(() {
              _type = v;
              _testMessage = null;
              _testSuccess = null;
            }),
            items: [
              (ImChannelType.qqOfficial, l10n.imChannelQqOfficial, Icons.verified_user_outlined),
              (ImChannelType.oneBotV11, l10n.imChannelOneBot, Icons.hub_outlined),
            ],
          ),
          const SizedBox(height: 16),

          // 2. Bound persona + optional display label
          DropdownButtonFormField<String>(
            initialValue: validPersonaId,
            dropdownColor: warm.canvas,
            decoration: InputDecoration(
              labelText: l10n.imChannelPersonaLabel,
            ),
            items: personas
                .map(
                  (p) => DropdownMenuItem<String>(
                    value: p.id,
                    child: Text(p.name),
                  ),
                )
                .toList(),
            onChanged: widget.lockedPersonaId != null
                ? null
                : (v) {
                    if (v != null) setState(() => _personaId = v);
                  },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _nameCtrl,
            decoration: InputDecoration(
              labelText: l10n.imChannelNameLabel,
              hintText: l10n.imChannelNameHint,
            ),
          ),
          const SizedBox(height: 12),

          // 3. Channel-specific credentials
          if (_type == ImChannelType.qqOfficial) ...[
            TextFormField(
              controller: _appIdCtrl,
              decoration: InputDecoration(
                labelText: l10n.imChannelAppIdLabel,
                hintText: l10n.imChannelAppIdHint,
              ),
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? l10n.imChannelAppIdRequired
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _secretCtrl,
              obscureText: _obscureSecret,
              decoration: InputDecoration(
                labelText: l10n.imChannelAppSecretLabel,
                hintText: l10n.imChannelAppSecretHint,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureSecret
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _obscureSecret = !_obscureSecret),
                ),
              ),
              validator: (v) => (v == null || v.trim().isEmpty)
                  ? l10n.imChannelAppSecretRequired
                  : null,
            ),
          ] else ...[
            TextFormField(
              controller: _endpointCtrl,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: l10n.imChannelEndpointLabel,
                hintText: l10n.imChannelEndpointHint,
              ),
              validator: (v) {
                final candidate = _buildDraft().copyWith(
                  endpointUrl: v?.trim() ?? '',
                );
                return candidate.isValidEndpointUrl
                    ? null
                    : l10n.imChannelEndpointInvalid;
              },
            ),
            if (draft.usesInsecureRemoteWs) ...[
              const SizedBox(height: 6),
              Text(
                l10n.imChannelInsecureRemoteWsWarning,
                style: TextStyle(color: warm.warning, fontSize: 12, height: 1.4),
              ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              controller: _secretCtrl,
              obscureText: _obscureSecret,
              decoration: InputDecoration(
                labelText: l10n.imChannelAccessTokenLabel,
                hintText: l10n.imChannelAccessTokenHint,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureSecret
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _obscureSecret = !_obscureSecret),
                ),
              ),
            ),
          ],

          const SizedBox(height: 12),
          TextFormField(
            controller: _whitelistCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: l10n.imChannelWhitelistLabel,
              hintText: _type == ImChannelType.qqOfficial
                  ? l10n.imChannelWhitelistQqHint
                  : l10n.imChannelWhitelistOneBotHint,
            ),
          ),
          if (_type == ImChannelType.oneBotV11 &&
              _whitelistCtrl.text.trim().isEmpty) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: warm.warning.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(CladeRadius.control),
                border: Border.all(color: warm.warning.withValues(alpha: 0.30)),
              ),
              child: Text(
                l10n.imChannelOneBotWhitelistWarning,
                style: TextStyle(color: warm.warning, fontSize: 12, height: 1.4),
              ),
            ),
          ],

          const SizedBox(height: 14),

          // 4. Pacing & Anti-Risk Controls
          CladeSetCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.imChannelPacingModeLabel,
                      style: TextStyle(
                        color: warm.ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    CladeSegmentedControl<ImPacingMode>(
                      expand: true,
                      selected: _pacingMode,
                      onChanged: (v) => setState(() => _pacingMode = v),
                      items: [
                        (ImPacingMode.followPersona, l10n.imChannelPacingFollowTitle, null),
                        (ImPacingMode.singleMessage, l10n.imChannelPacingSingleTitle, null),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _pacingMode == ImPacingMode.followPersona
                          ? l10n.imChannelPacingFollowSub
                          : l10n.imChannelPacingSingleSub,
                      style: TextStyle(
                        color: warm.muted,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                    if (_pacingMode == ImPacingMode.followPersona) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Text(
                            l10n.imChannelMinIntervalLabel,
                            style: TextStyle(color: warm.muted, fontSize: 12.5),
                          ),
                          const Spacer(),
                          Text(
                            l10n.imChannelMinIntervalValue(_minReplyIntervalMs),
                            style: CladeFonts.mono(
                              context,
                              size: 12,
                              color: warm.primary,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        value: _minReplyIntervalMs.toDouble(),
                        min: 1000,
                        max: 5000,
                        divisions: 8,
                        onChanged: (v) =>
                            setState(() => _minReplyIntervalMs = v.round()),
                      ),
                    ],
                  ],
                ),
              ),
              if (_type == ImChannelType.qqOfficial)
                CladeSetRow(
                  title: l10n.imChannelSandboxTitle,
                  subtitle: l10n.imChannelSandboxSub,
                  trailing: CladeSwitch(
                    value: _sandbox,
                    onChanged: (v) => setState(() => _sandbox = v),
                  ),
                ),
              CladeSetRow(
                title: l10n.imChannelAllowGroupAtTitle,
                subtitle: l10n.imChannelAllowGroupAtSub,
                trailing: CladeSwitch(
                  value: _allowGroupAt,
                  onChanged: (v) => setState(() => _allowGroupAt = v),
                ),
              ),
              CladeSetRow(
                title: l10n.imChannelEnabledTitle,
                subtitle: l10n.imChannelEnabledSub,
                trailing: CladeSwitch(
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
              ),
            ],
          ),

          if (_testMessage != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: (_testSuccess == true ? warm.success : warm.danger)
                    .withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(CladeRadius.control),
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
                  height: 1.4,
                ),
              ),
            ),
          ],

          const SizedBox(height: 18),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _testing ? null : _testConnection,
                icon: _testing
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: warm.primary,
                        ),
                      )
                    : const Icon(Icons.wifi_tethering_rounded, size: 16),
                label: Text(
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
                child: Text(l10n.imChannelSaveButton),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
