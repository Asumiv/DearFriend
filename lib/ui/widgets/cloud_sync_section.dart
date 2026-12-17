import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:qr/qr.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/cloud_sync_models.dart';
import '../../services/sync/onedrive_auth_service.dart';
import '../../services/sync/cloud_sync_engine.dart';
import 'clade_ui.dart';

part 'sync_review_body.dart';

/// Cloud sync configuration & action workspace embedded inside Settings.
class CloudSyncSection extends StatefulWidget {
  const CloudSyncSection({super.key});

  @override
  State<CloudSyncSection> createState() => _CloudSyncSectionState();
}

class _CloudSyncSectionState extends State<CloudSyncSection> {
  final _webDavUrlController = TextEditingController();
  final _webDavDirController = TextEditingController();
  final _webDavUserController = TextEditingController();
  final _webDavPassController = TextEditingController();
  final _clientIdController = TextEditingController();

  WebDavPreset _selectedPreset = WebDavPreset.custom;
  bool _obscureWebDavPass = true;
  bool _showClientIdEditor = false;
  bool _testingConnection = false;
  bool _hydrated = false;

  @override
  void dispose() {
    _webDavUrlController.dispose();
    _webDavDirController.dispose();
    _webDavUserController.dispose();
    _webDavPassController.dispose();
    _clientIdController.dispose();
    super.dispose();
  }

  void _hydrateFromConfig(CloudSyncConfig cfg) {
    if (_hydrated) return;
    _hydrated = true;
    _selectedPreset = cfg.webDavPreset;
    _webDavUrlController.text = cfg.webDavUrl;
    _webDavDirController.text =
        cfg.webDavRemoteDir.isEmpty ? '/DearFriend' : cfg.webDavRemoteDir;
    _webDavUserController.text = cfg.webDavUsername;
    _clientIdController.text = cfg.oneDriveCustomClientId;
    _showClientIdEditor =
        OneDriveAuthService.resolveClientId(cfg.oneDriveCustomClientId).isEmpty;
  }

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  Future<void> _selectPreset(WebDavPreset preset) async {
    setState(() {
      _selectedPreset = preset;
      if (_webDavUrlController.text.trim().isEmpty ||
          WebDavPreset.values.any(
            (p) => p.sampleUrl == _webDavUrlController.text.trim(),
          )) {
        _webDavUrlController.text = preset.sampleUrl;
      }
      if (_webDavDirController.text.trim().isEmpty) {
        _webDavDirController.text = preset.defaultRemoteDir;
      }
    });
  }

  Future<void> _saveWebDav() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    await state.saveWebDavSyncConfig(
      preset: _selectedPreset,
      url: _webDavUrlController.text.trim(),
      remoteDir: _webDavDirController.text.trim(),
      username: _webDavUserController.text.trim(),
      password: _webDavPassController.text.isNotEmpty
          ? _webDavPassController.text
          : null,
    );
    if (!mounted) return;
    _webDavPassController.clear();
    showCladeToast(context, l10n.webDavSavedToast);
  }

  Future<void> _testConnection({bool fromWebDavForm = false}) async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    setState(() => _testingConnection = true);
    try {
      final info = fromWebDavForm
          ? await state.testCloudSyncConnection(
              webDavPreset: _selectedPreset,
              webDavUrl: _webDavUrlController.text.trim(),
              webDavRemoteDir: _webDavDirController.text.trim(),
              webDavUsername: _webDavUserController.text.trim(),
              webDavPassword: _webDavPassController.text,
            )
          : await state.testCloudSyncConnection();
      if (!mounted) return;
      final summary = info.storageSummary.isNotEmpty
          ? '${info.displayName} (${info.storageSummary})'
          : info.displayName;
      showCladeToast(context, l10n.cloudSyncTestSuccessToast(summary));
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.reviewIssue(SyncDiagnostic.from(e)), isError: true);
    } finally {
      if (mounted) {
        setState(() => _testingConnection = false);
      }
    }
  }

  Future<void> _saveClientId() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    await state.saveOneDriveCustomClientId(_clientIdController.text.trim());
    if (!mounted) return;
    setState(() {
      if (state.effectiveOneDriveClientId.isNotEmpty) {
        _showClientIdEditor = false;
      }
    });
    showCladeToast(context, l10n.oneDriveClientIdSavedToast);
  }

  Future<void> _signInOneDriveBrowser() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    final typedClientId = _clientIdController.text.trim();
    if (typedClientId.isEmpty && state.effectiveOneDriveClientId.isEmpty) {
      setState(() => _showClientIdEditor = true);
      showCladeToast(context, l10n.oneDriveClientIdHint, isError: true);
      return;
    }

    try {
      final account = await state.signInOneDriveWithBrowser(
        customClientId:
            typedClientId.isNotEmpty ? typedClientId : null,
      );
      if (!mounted) return;
      showCladeToast(
        context,
        l10n.oneDriveSignedInToast(
          account.email.isNotEmpty ? account.email : account.displayName,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.reviewIssue(SyncDiagnostic.from(e)), isError: true);
    }
  }

  Future<void> _signInOneDriveDeviceCode() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    final typedClientId = _clientIdController.text.trim();
    if (typedClientId.isEmpty && state.effectiveOneDriveClientId.isEmpty) {
      setState(() => _showClientIdEditor = true);
      showCladeToast(context, l10n.oneDriveClientIdHint, isError: true);
      return;
    }

    OneDriveDeviceCodeSession session;
    try {
      session = await state.startOneDriveDeviceCodeSignIn(
        customClientId:
            typedClientId.isNotEmpty ? typedClientId : null,
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.reviewIssue(SyncDiagnostic.from(e)), isError: true);
      return;
    }

    if (!mounted) return;
    final account = await showCladeModal<CloudAccountInfo>(
      context: context,
      title: l10n.oneDriveDeviceCodeModalTitle,
      subtitle: l10n.oneDriveDeviceCodeModalSub,
      maxWidth: 460,
      bodyBuilder: (ctx) => _OneDriveDeviceCodeModalBody(session: session),
    );
    if (!mounted) return;
    if (account != null) {
      showCladeToast(
        context,
        l10n.oneDriveSignedInToast(
          account.email.isNotEmpty ? account.email : account.displayName,
        ),
      );
    }
  }

  Future<void> _signOutOneDrive() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    await state.signOutOneDrive();
    if (!mounted) return;
    showCladeToast(context, l10n.oneDriveSignedOutToast);
  }

  Future<void> _toggleE2ee(bool enable) async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    if (!enable) {
      await state.saveCloudE2eeSettings(enabled: false);
      if (!mounted) return;
      showCladeToast(context, l10n.cloudSyncE2eeDisabledToast);
      return;
    }

    if (state.hasCloudE2eePassphrase) {
      await state.saveCloudE2eeSettings(enabled: true);
      if (!mounted) return;
      showCladeToast(context, l10n.cloudSyncE2eeSavedToast);
      return;
    }

    await _openE2eePassphraseModal(enableOnSave: true);
  }

  Future<void> _openE2eePassphraseModal({bool enableOnSave = true}) async {
    final l10n = context.l10n;
    final saved = await showCladeModal<bool>(
      context: context,
      title: l10n.cloudSyncE2eeModalTitle,
      subtitle: l10n.cloudSyncE2eeModalSub,
      maxWidth: 440,
      bodyBuilder: (ctx) =>
          _E2eePassphraseForm(enableOnSave: enableOnSave),
    );
    if (saved == true && mounted) {
      showCladeToast(context, l10n.cloudSyncE2eeSavedToast);
    }
  }

  Future<void> _syncNow() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    SyncReview? preview;
    try {
      final plan = await state.previewCloudSync();
      preview = plan;
      if (!mounted) return;
      final choices = await showCladeModal<Map<(String,String),SyncSide>>(
        context:context,title:l10n.reviewSync,subtitle:l10n.reviewHelp,maxWidth:680,
        bodyBuilder:(_)=>_ReviewBody(plan));
      if (choices == null || !mounted) return;
      final outcome = await state.applyCloudSyncPreview(plan,choices);
      if (!mounted) return;
      final actionLabel = switch (outcome.action) {
        CloudSyncAction.upToDate => l10n.cloudSyncActionUpToDate,
        CloudSyncAction.pushed => l10n.cloudSyncActionPushed,
        CloudSyncAction.pulled => l10n.cloudSyncActionPulled,
        CloudSyncAction.merged => l10n.cloudSyncActionMerged,
        CloudSyncAction.restoredHistory => l10n.cloudSyncActionRestored,
      };
      showCladeToast(
        context,
        l10n.cloudSyncSuccessToast(
          actionLabel,
          outcome.revision,
          outcome.uploadedImages,
          outcome.downloadedImages,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.reviewIssue(SyncDiagnostic.from(e)), isError: true);
    } finally {
      if (preview != null) state.cancelCloudSyncPreview(preview);
    }
  }

  void _openTimeline() {
    final t = context.l10n, log = context.read<AppState>().cloudSyncTimeline;
    showCladeModal<void>(
      context: context,
      title: t.timelineTitle,
      subtitle: t.timelineNote,
      bodyBuilder: (ctx) => log.isEmpty
          ? CladeEmptyState(icon: Icons.history_rounded, title: t.timelineEmpty)
          : CladeSetCard(children: [
              for (final e in log)
                CladeSetRow(
                  leading: Icon(
                    e.diagnostic == null ? Icons.check_circle_outline : Icons.info_outline,
                    color: e.diagnostic == null ? ctx.warm.teal : ctx.warm.warning,
                    size: 18,
                  ),
                  title: '${t.reviewOp(e.operation)} · v${e.revision}',
                  subtitle: [
                    DateFormat('yyyy-MM-dd HH:mm').format(e.at),
                    e.backend == CloudSyncBackend.oneDrive ? 'OneDrive' : 'WebDAV',
                    if (e.diagnostic != null) t.reviewIssue(e.diagnostic!),
                  ].join(' · '),
                ),
            ]),
    );
  }

  Future<void> _openHistoryModal() async {
    final l10n = context.l10n;
    final restored = await showCladeModal<CloudSyncOutcome>(
      context: context,
      title: l10n.cloudHistoryModalTitle,
      subtitle: l10n.cloudHistoryModalSub,
      maxWidth: 520,
      bodyBuilder: (_) => const _CloudHistoryModalBody(),
    );
    if (restored != null && mounted) {
      showCladeToast(
        context,
        l10n.cloudSyncSuccessToast(
          l10n.cloudSyncActionRestored,
          restored.revision,
          restored.uploadedImages,
          restored.downloadedImages,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final cfg = state.cloudSyncConfig;
    _hydrateFromConfig(cfg);

    final warm = context.warm;
    final l10n = context.l10n;

    return AbsorbPointer(absorbing:state.isCloudSyncing,child:Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CladeSetCard(
          children: [
            // Header + Backend selector
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.cloud_sync_outlined,
                        size: 19,
                        color: warm.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.cloudSyncCardTitle,
                              style: TextStyle(
                                color: warm.ink,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.cloudSyncCardSub,
                              style: TextStyle(
                                color: warm.muted,
                                fontSize: 12.2,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _BackendChoiceChip(
                        label: l10n.cloudSyncBackendNone,
                        icon: Icons.cloud_off_outlined,
                        selected: cfg.backend == CloudSyncBackend.none,
                        onTap: () =>
                            state.setCloudSyncBackend(CloudSyncBackend.none),
                      ),
                      _BackendChoiceChip(
                        label: l10n.cloudSyncBackendOneDrive,
                        icon: Icons.cloud_outlined,
                        selected: cfg.backend == CloudSyncBackend.oneDrive,
                        onTap: () => state
                            .setCloudSyncBackend(CloudSyncBackend.oneDrive),
                      ),
                      _BackendChoiceChip(
                        label: l10n.cloudSyncBackendWebDav,
                        icon: Icons.dns_outlined,
                        selected: cfg.backend == CloudSyncBackend.webDav,
                        onTap: () =>
                            state.setCloudSyncBackend(CloudSyncBackend.webDav),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // OneDrive panel
            if (cfg.backend == CloudSyncBackend.oneDrive)
              _buildOneDrivePanel(context, state, cfg),

            // WebDAV panel
            if (cfg.backend == CloudSyncBackend.webDav)
              _buildWebDavPanel(context, state, cfg),

            // Sync Status & Actions row (shared by both backends)
            if (cfg.isEnabled) _buildStatusAndActionsRow(context, state, cfg),
          ],
        ),

        // E2EE & Auto-sync options card
        if (cfg.isEnabled) ...[
          const SizedBox(height: 12),
          CladeSetCard(
            children: [
              CladeSetRow(
                leading: Icon(
                  cfg.e2eeEnabled
                      ? Icons.lock_outline_rounded
                      : Icons.lock_open_rounded,
                  size: 19,
                  color: cfg.e2eeEnabled ? warm.success : warm.primary,
                ),
                title: l10n.cloudSyncE2eeTitle,
                subtitle: l10n.cloudSyncE2eeSub,
                trailing: CladeSwitch(
                  value: cfg.e2eeEnabled,
                  onChanged: _toggleE2ee,
                ),
              ),
              CladeSetRow(
                leading: Icon(
                  Icons.vpn_key_outlined,
                  size: 18,
                  color: warm.muted,
                ),
                title: l10n.cloudSyncE2eeSetPassphraseButton,
                subtitle: state.hasCloudE2eePassphrase
                    ? l10n.cloudSyncE2eePassphraseSetBadge
                    : null,
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: warm.mutedSoft,
                ),
                onTap: () =>
                    _openE2eePassphraseModal(enableOnSave: cfg.e2eeEnabled),
              ),
              CladeSetRow(
                leading: Icon(
                  Icons.sync_rounded,
                  size: 18,
                  color: warm.primary,
                ),
                title: l10n.cloudSyncAutoStartupTitle,
                subtitle: l10n.cloudSyncAutoStartupSub,
                trailing: CladeSwitch(
                  value: cfg.autoSyncOnStartup,
                  onChanged: (v) =>
                      state.setCloudSyncOptions(autoSyncOnStartup: v),
                ),
              ),
              CladeSetRow(
                leading: Icon(
                  Icons.bolt_outlined,
                  size: 18,
                  color: warm.primary,
                ),
                title: l10n.cloudSyncAutoAfterReplyTitle,
                subtitle: l10n.cloudSyncAutoAfterReplySub,
                trailing: CladeSwitch(
                  value: cfg.autoSyncAfterReply,
                  onChanged: (v) =>
                      state.setCloudSyncOptions(autoSyncAfterReply: v),
                ),
              ),
              CladeSetRow(
                leading: Icon(
                  Icons.photo_library_outlined,
                  size: 18,
                  color: warm.primary,
                ),
                title: l10n.cloudSyncImagesTitle,
                subtitle: l10n.cloudSyncImagesSub,
                trailing: CladeSwitch(
                  value: cfg.syncImages,
                  onChanged: (v) => state.setCloudSyncOptions(syncImages: v),
                ),
              ),
            ],
          ),
        ],
      ],
    ));
  }

  Widget _buildOneDrivePanel(
    BuildContext context,
    AppState state,
    CloudSyncConfig cfg,
  ) {
    final warm = context.warm;
    final l10n = context.l10n;
    final signedIn = cfg.isOneDriveSignedIn;
    final hasClientId = state.effectiveOneDriveClientId.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: signedIn
                      ? warm.success.withValues(alpha: 0.12)
                      : warm.surfaceSoft,
                  borderRadius: BorderRadius.circular(CladeRadius.pill),
                  border: Border.all(
                    color: signedIn
                        ? warm.success.withValues(alpha: 0.35)
                        : warm.hairline,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  signedIn
                      ? Icons.verified_user_outlined
                      : Icons.account_circle_outlined,
                  size: 18,
                  color: signedIn ? warm.success : warm.muted,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      signedIn
                          ? (cfg.oneDriveAccountName.isNotEmpty
                              ? cfg.oneDriveAccountName
                              : l10n.oneDriveAccountTitle)
                          : l10n.oneDriveAccountTitle,
                      style: TextStyle(
                        color: warm.ink,
                        fontSize: 13.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      signedIn
                          ? (cfg.oneDriveAccountEmail.isNotEmpty
                              ? cfg.oneDriveAccountEmail
                              : 'OneDrive/Apps/DearFriend')
                          : l10n.oneDriveNotSignedInSub,
                      style: TextStyle(
                        color: warm.muted,
                        fontSize: 12.2,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (state.isAuthenticatingOneDrive)
            Row(
              children: [
                SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: warm.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.oneDriveSigningInLabel,
                    style: TextStyle(color: warm.body, fontSize: 12.8),
                  ),
                ),
                TextButton(
                  onPressed: state.cancelOneDriveSignIn,
                  child: Text(l10n.oneDriveCancelSignInButton),
                ),
              ],
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!signedIn && _isDesktop)
                  FilledButton.icon(
                    onPressed: _signInOneDriveBrowser,
                    icon: const Icon(Icons.login_rounded, size: 16),
                    label: Text(l10n.oneDriveSignInBrowserButton),
                  ),
                if (!signedIn)
                  _isDesktop
                      ? OutlinedButton.icon(
                          onPressed: _signInOneDriveDeviceCode,
                          icon: const Icon(Icons.qr_code_2_rounded, size: 16),
                          label: Text(l10n.oneDriveSignInDeviceCodeButton),
                        )
                      : FilledButton.icon(
                          onPressed: _signInOneDriveDeviceCode,
                          icon: const Icon(Icons.login_rounded, size: 16),
                          label: Text(l10n.oneDriveSignInDeviceCodeButton),
                        ),
                if (signedIn) ...[
                  OutlinedButton.icon(
                    onPressed: _testingConnection ? null : _testConnection,
                    icon: _testingConnection
                        ? SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: warm.primary,
                            ),
                          )
                        : const Icon(Icons.wifi_tethering_rounded, size: 15),
                    label: Text(l10n.cloudSyncTestButton),
                  ),
                  OutlinedButton.icon(
                    onPressed: _signOutOneDrive,
                    icon: const Icon(Icons.logout_rounded, size: 15),
                    label: Text(l10n.oneDriveSignOutButton),
                  ),
                ],
                TextButton.icon(
                  onPressed: () => setState(
                    () => _showClientIdEditor = !_showClientIdEditor,
                  ),
                  icon: Icon(
                    _showClientIdEditor
                        ? Icons.expand_less_rounded
                        : Icons.tune_rounded,
                    size: 16,
                  ),
                  label: Text(l10n.oneDriveClientIdTitle),
                ),
              ],
            ),

          if (_showClientIdEditor || !hasClientId) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: warm.surfaceSoft,
                borderRadius: BorderRadius.circular(CladeRadius.tile),
                border: Border.all(color: warm.hairline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.oneDriveClientIdGuide,
                    style: TextStyle(
                      color: warm.muted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _clientIdController,
                          decoration: InputDecoration(
                            labelText: l10n.oneDriveClientIdTitle,
                            hintText:
                                OneDriveAuthService.builtInClientId.isNotEmpty
                                    ? l10n.oneDriveClientIdBuiltInHint
                                    : '00000000-0000-0000-0000-000000000000',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saveClientId,
                        child: Text(l10n.oneDriveSaveClientIdButton),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWebDavPanel(
    BuildContext context,
    AppState state,
    CloudSyncConfig cfg,
  ) {
    final warm = context.warm;
    final l10n = context.l10n;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.webDavConfigTitle,
            style: TextStyle(
              color: warm.ink,
              fontSize: 13.8,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in WebDavPreset.values)
                _BackendChoiceChip(
                  label: switch (preset) {
                    WebDavPreset.custom => l10n.webDavPresetCustom,
                    WebDavPreset.jianguoyun => l10n.webDavPresetJianguoyun,
                    WebDavPreset.nextcloud => l10n.webDavPresetNextcloud,
                    WebDavPreset.synology => l10n.webDavPresetSynology,
                    WebDavPreset.alist => l10n.webDavPresetAlist,
                  },
                  selected: _selectedPreset == preset,
                  compact: true,
                  onTap: () => _selectPreset(preset),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _webDavUrlController,
            decoration: InputDecoration(
              labelText: l10n.webDavUrlLabel,
              hintText: _selectedPreset.sampleUrl,
              isDense: true,
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _webDavUrlController,
            builder: (context, value, _) {
              final plainHttp = value.text
                  .trim()
                  .toLowerCase()
                  .startsWith('http://');
              if (!plainHttp) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: warm.warningWash,
                    borderRadius: BorderRadius.circular(CladeRadius.control),
                    border: Border.all(
                      color: warm.warning.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 15,
                        color: warm.warning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.webDavHttpWarning,
                          style: TextStyle(
                            color: warm.body,
                            fontSize: 11.8,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _webDavDirController,
                  decoration: InputDecoration(
                    labelText: l10n.webDavRemoteDirLabel,
                    hintText: '/DearFriend',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 4,
                child: TextField(
                  controller: _webDavUserController,
                  decoration: InputDecoration(
                    labelText: l10n.webDavUsernameLabel,
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _webDavPassController,
            obscureText: _obscureWebDavPass,
            decoration: InputDecoration(
              labelText: l10n.webDavPasswordLabel,
              hintText: state.hasWebDavPassword
                  ? l10n.webDavPasswordSavedHint
                  : null,
              isDense: true,
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureWebDavPass
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureWebDavPass = !_obscureWebDavPass),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _saveWebDav,
                icon: const Icon(Icons.save_outlined, size: 16),
                label: Text(l10n.webDavSaveConfigButton),
              ),
              OutlinedButton.icon(
                onPressed: _testingConnection
                    ? null
                    : () => _testConnection(fromWebDavForm: true),
                icon: _testingConnection
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: warm.primary,
                        ),
                      )
                    : const Icon(Icons.wifi_tethering_rounded, size: 15),
                label: Text(l10n.cloudSyncTestButton),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusAndActionsRow(
    BuildContext context,
    AppState state,
    CloudSyncConfig cfg,
  ) {
    final warm = context.warm;
    final l10n = context.l10n;
    final ready = state.isCloudSyncReady;
    final syncing = state.isCloudSyncing;
    final d = state.cloudSyncDiagnostic;
    final err = d == null ? state.cloudSyncLastError : l10n.reviewIssue(d);

    String statusText;
    Color statusColor;
    if (syncing) {
      statusText = l10n.cloudSyncStatusSyncing;
      statusColor = warm.primary;
    } else if (!ready) {
      statusText = l10n.cloudSyncStatusNotConfigured;
      statusColor = warm.muted;
    } else if (cfg.hasLocalChanges) {
      statusText = l10n.cloudSyncStatusPending;
      statusColor = warm.warning;
    } else {
      statusText = l10n.cloudSyncStatusIdle;
      statusColor = warm.success;
    }

    final lastSyncLine = cfg.lastSyncedAt != null
        ? l10n.cloudSyncLastSyncedText(
            DateFormat('yyyy-MM-dd HH:mm').format(cfg.lastSyncedAt!),
            cfg.lastSyncedRevision,
          )
        : l10n.cloudSyncNeverSynced;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                statusText,
                style: TextStyle(
                  color: warm.ink,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  lastSyncLine,
                  style: TextStyle(color: warm.muted, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (err != null && err.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: warm.dangerWash,
                borderRadius: BorderRadius.circular(CladeRadius.control),
              ),
              child: Text(
                err,
                style: TextStyle(
                  color: warm.danger,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: (!ready || syncing) ? null : _syncNow,
                icon: syncing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_rounded, size: 16),
                label: Text(l10n.reviewSync),
              ),
              OutlinedButton.icon(onPressed:_openTimeline,icon:const Icon(Icons.timeline),label:Text(l10n.timelineTitle)),
              OutlinedButton.icon(
                onPressed: (!ready || syncing) ? null : _openHistoryModal,
                icon: const Icon(Icons.history_rounded, size: 16),
                label: Text(l10n.cloudSyncHistoryButton),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BackendChoiceChip extends StatelessWidget {
  const _BackendChoiceChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Material(
      color: selected ? warm.primaryWash : warm.surfaceSoft,
      borderRadius: BorderRadius.circular(CladeRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(CladeRadius.pill),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 12,
            vertical: compact ? 6 : 8,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(CladeRadius.pill),
            border: Border.all(
              color: selected
                  ? warm.primary.withValues(alpha: 0.55)
                  : warm.hairline,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: compact ? 14 : 15.5,
                  color: selected ? warm.primary : warm.muted,
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: selected ? warm.primary : warm.body,
                  fontSize: compact ? 12 : 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OneDriveDeviceCodeModalBody extends StatefulWidget {
  const _OneDriveDeviceCodeModalBody({required this.session});

  final OneDriveDeviceCodeSession session;

  @override
  State<_OneDriveDeviceCodeModalBody> createState() =>
      _OneDriveDeviceCodeModalBodyState();
}

class _OneDriveDeviceCodeModalBodyState
    extends State<_OneDriveDeviceCodeModalBody> {
  late final AppState _appState;
  late final QrImage _qrImage;
  String? _error;

  @override
  void initState() {
    super.initState();
    _appState = context.read<AppState>();
    _qrImage = QrImage(
      QrCode.fromData(
        data: widget.session.verificationUri,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ),
    );
    unawaited(_beginPolling());
  }

  @override
  void dispose() {
    _appState.cancelOneDriveSignIn();
    super.dispose();
  }

  Future<void> _beginPolling() async {
    try {
      final account = await _appState
          .completeOneDriveDeviceCodeSignIn(widget.session);
      if (!mounted) return;
      Navigator.of(context).pop(account);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = context.l10n.reviewIssue(SyncDiagnostic.from(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final qrImage = _qrImage;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: warm.surfaceSoft,
            borderRadius: BorderRadius.circular(CladeRadius.tile),
            border: Border.all(color: warm.hairline),
          ),
          child: Column(
            children: [
              SelectableText(
                widget.session.userCode,
                style: TextStyle(
                  color: warm.ink,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 3,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.session.verificationUri,
                style: TextStyle(color: warm.muted, fontSize: 12.2),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: widget.session.userCode),
                      );
                      showCladeToast(context, l10n.oneDriveCodeCopiedToast);
                    },
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: Text(l10n.oneDriveCopyCodeButton),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: widget.session.userCode),
                      );
                      unawaited(
                        launchUrl(
                          Uri.parse(widget.session.verificationUri),
                          mode: LaunchMode.externalApplication,
                        ),
                      );
                    },
                    icon: const Icon(Icons.open_in_new_rounded, size: 15),
                    label: Text(l10n.oneDriveOpenVerifyPageButton),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            // Intentional light paper backing for QR scanner reliability.
            color: const Color(0xFFFAF9F5),
            borderRadius: BorderRadius.circular(CladeRadius.tile),
            border: Border.all(color: warm.hairline),
          ),
          child: SizedBox(
            width: 148,
            height: 148,
            child: CustomPaint(painter: _SyncQrPainter(qrImage)),
          ),
        ),
        const SizedBox(height: 12),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: warm.danger, fontSize: 12.5),
            textAlign: TextAlign.center,
          )
        else
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: warm.primary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                l10n.oneDriveSigningInLabel,
                style: TextStyle(color: warm.muted, fontSize: 12.5),
              ),
            ],
          ),
      ],
    );
  }
}

class _SyncQrPainter extends CustomPainter {
  const _SyncQrPainter(this.qrImage);

  final QrImage qrImage;

  @override
  void paint(Canvas canvas, Size size) {
    final count = qrImage.moduleCount;
    if (count <= 0) return;
    final cell = size.width / count;
    // Intentional high-contrast dark ink for QR scanner reliability.
    final paint = Paint()..color = const Color(0xFF181715);
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (qrImage.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.35, cell + 0.35),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SyncQrPainter oldDelegate) =>
      oldDelegate.qrImage != qrImage;
}

class _E2eePassphraseForm extends StatefulWidget {
  const _E2eePassphraseForm({required this.enableOnSave});

  final bool enableOnSave;

  @override
  State<_E2eePassphraseForm> createState() => _E2eePassphraseFormState();
}

class _E2eePassphraseFormState extends State<_E2eePassphraseForm> {
  final _passController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _passController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = context.l10n;
    final p1 = _passController.text.trim();
    final p2 = _confirmController.text.trim();
    if (p1.isEmpty) {
      setState(() => _error = l10n.cloudSyncE2eeEmptyError);
      return;
    }
    if (p1 != p2) {
      setState(() => _error = l10n.cloudSyncE2eeMismatchError);
      return;
    }

    try {
      await context.read<AppState>().saveCloudE2eeSettings(
            enabled: widget.enableOnSave,
            passphrase: p1,
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = context.l10n.reviewIssue(SyncDiagnostic.from(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _passController,
          obscureText: _obscure,
          decoration: InputDecoration(
            labelText: l10n.cloudSyncE2eePassphraseLabel,
            isDense: true,
            suffixIcon: IconButton(
              icon: Icon(
                _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 18,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _confirmController,
          obscureText: _obscure,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: l10n.cloudSyncE2eeConfirmLabel,
            isDense: true,
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: warm.danger, fontSize: 12.2)),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.cancel),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _submit,
              child: Text(l10n.save),
            ),
          ],
        ),
      ],
    );
  }
}

class _CloudHistoryModalBody extends StatefulWidget {
  const _CloudHistoryModalBody();

  @override
  State<_CloudHistoryModalBody> createState() => _CloudHistoryModalBodyState();
}

class _CloudHistoryModalBodyState extends State<_CloudHistoryModalBody> {
  List<CloudHistoryEntry>? _entries;
  String? _error;
  bool _restoring = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final list = await context.read<AppState>().listCloudSyncHistory();
      if (!mounted) return;
      setState(() {
        _entries = list;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = context.l10n.reviewIssue(SyncDiagnostic.from(e)));
    }
  }

  Future<void> _confirmRestore(CloudHistoryEntry entry) async {
    final l10n = context.l10n;
    final ok = await showCladeModal<bool>(
      context: context,
      title: l10n.cloudHistoryConfirmTitle,
      maxWidth: 420,
      bodyBuilder: (ctx) => Text(
        ctx.l10n.cloudHistoryConfirmBody(entry.name),
        style: TextStyle(color: ctx.warm.body, fontSize: 13.5, height: 1.5),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.cloudHistoryRestoreButton),
        ),
      ],
    );
    if (ok != true || !mounted) return;

    setState(() => _restoring = true);
    try {
      final outcome = await context
          .read<AppState>()
          .restoreCloudHistorySnapshot(entry.relativePath);
      if (!mounted) return;
      Navigator.of(context).pop(outcome);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _restoring = false;
        _error = context.l10n.reviewIssue(SyncDiagnostic.from(e));
      });
    }
  }

  static String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;

    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          _error!,
          style: TextStyle(color: warm.danger, fontSize: 13),
        ),
      );
    }
    if (_entries == null || _restoring) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_entries!.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: Text(
            l10n.cloudHistoryEmpty,
            style: TextStyle(color: warm.muted, fontSize: 13),
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 340),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _entries!.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: warm.hairlineSoft),
        itemBuilder: (context, index) {
          final entry = _entries![index];
          final metaParts = <String>[
            if (entry.lastModified != null)
              DateFormat('yyyy-MM-dd HH:mm').format(entry.lastModified!),
            if (entry.sizeBytes > 0) _formatSize(entry.sizeBytes),
            if (entry.encrypted) l10n.cloudHistoryEncryptedBadge,
          ];
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                Icon(
                  entry.encrypted
                      ? Icons.lock_outline_rounded
                      : Icons.archive_outlined,
                  size: 18,
                  color: entry.encrypted ? warm.success : warm.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        style: TextStyle(
                          color: warm.ink,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          metaParts.join(' · '),
                          style: TextStyle(color: warm.muted, fontSize: 11.8),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () => _confirmRestore(entry),
                  child: Text(l10n.cloudHistoryRestoreButton),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
