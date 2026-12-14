import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';
import 'persona_avatar.dart';

class CladePaletteAction {
  const CladePaletteAction({
    required this.group,
    required this.title,
    this.subtitle,
    this.icon,
    this.persona,
    this.shortcut,
    required this.onSelect,
  });

  final String group;
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Persona? persona;
  final String? shortcut;
  final VoidCallback onSelect;
}

/// Clade `.palette` top-aligned command palette (`Ctrl+K`) with blurred scrim.
Future<void> showCladeCommandPalette({
  required BuildContext context,
  required List<CladePaletteAction> actions,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss command palette',
    barrierColor: const Color(0x61141413),
    transitionDuration: CladeMotion.fast,
    pageBuilder: (dialogCtx, _, _) {
      return _CommandPaletteDialog(actions: actions);
    },
    transitionBuilder: (ctx, anim, _, child) {
      final t = CladeMotion.editorial.transform(anim.value.clamp(0.0, 1.0));
      return BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: 6 * t,
          sigmaY: 6 * t,
        ),
        child: Opacity(
          opacity: t,
          child: FractionalTranslation(
            translation: Offset(0, -0.04 * (1.0 - t)),
            child: child,
          ),
        ),
      );
    },
  );
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({required this.actions});

  final List<CladePaletteAction> actions;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final screenH = MediaQuery.sizeOf(context).height;
    final q = _query.trim().toLowerCase();

    final filtered = q.isEmpty
        ? widget.actions
        : widget.actions.where((a) {
            return a.title.toLowerCase().contains(q) ||
                (a.subtitle?.toLowerCase().contains(q) ?? false) ||
                a.group.toLowerCase().contains(q);
          }).toList();

    // Preserve group ordering
    final groups = <String, List<CladePaletteAction>>{};
    for (final item in filtered) {
      groups.putIfAbsent(item.group, () => []).add(item);
    }

    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(
          top: (screenH * 0.12).clamp(36.0, 110.0),
          left: 16,
          right: 16,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Material(
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                color: warm.canvas,
                borderRadius: BorderRadius.circular(CladeRadius.modal),
                border: Border.all(color: warm.hairline),
                boxShadow: [
                  BoxShadow(
                    color: warm.modalShadow,
                    blurRadius: 48,
                    offset: const Offset(0, 18),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 52px borderless search input (.pal-in)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SizedBox(
                      height: 52,
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: warm.mutedSoft,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _searchCtrl,
                              autofocus: true,
                              onChanged: (v) => setState(() => _query = v),
                              onSubmitted: (_) {
                                if (filtered.isNotEmpty) {
                                  Navigator.of(context).pop();
                                  filtered.first.onSelect();
                                }
                              },
                              style: TextStyle(color: warm.ink, fontSize: 14.5),
                              decoration: InputDecoration(
                                hintText: context.l10n.palettePlaceholder,
                                hintStyle: TextStyle(
                                  color: warm.mutedSoft,
                                  fontSize: 14,
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                isDense: true,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: warm.surfaceSoft,
                              borderRadius:
                                  BorderRadius.circular(CladeRadius.tag),
                              border: Border.all(color: warm.hairline),
                            ),
                            child: Text(
                              'ESC',
                              style: CladeFonts.mono(
                                context,
                                size: 10.5,
                                color: warm.mutedSoft,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Divider(height: 1, color: warm.hairlineSoft),

                  // Scrollable grouped results (max 360px)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: filtered.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 34),
                            child: Text(
                              context.l10n.paletteEmpty,
                              style: TextStyle(
                                color: warm.mutedSoft,
                                fontSize: 13,
                              ),
                            ),
                          )
                        : ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 10,
                            ),
                            children: groups.entries.expand((entry) {
                              return [
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(10, 6, 10, 6),
                                  child: Text(
                                    entry.key,
                                    style: CladeFonts.mono(
                                      context,
                                      size: 11,
                                      color: warm.mutedSoft,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ),
                                ...entry.value.map(
                                  (action) => _PaletteRow(
                                    action: action,
                                    onTap: () {
                                      Navigator.of(context).pop();
                                      action.onSelect();
                                    },
                                  ),
                                ),
                              ];
                            }).toList(),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PaletteRow extends StatefulWidget {
  const _PaletteRow({required this.action, required this.onTap});

  final CladePaletteAction action;
  final VoidCallback onTap;

  @override
  State<_PaletteRow> createState() => _PaletteRowState();
}

class _PaletteRowState extends State<_PaletteRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final action = widget.action;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, t, inner) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: Color.lerp(Colors.transparent, warm.surfaceSoft, t),
                borderRadius: BorderRadius.circular(CladeRadius.control),
              ),
              child: inner,
            );
          },
          child: Row(
            children: [
              if (action.persona != null)
                PersonaAvatar(persona: action.persona!, size: 24)
              else if (action.icon != null)
                Icon(
                  action.icon,
                  size: 17,
                  color: _hovered ? warm.primary : warm.muted,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      action.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: warm.ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (action.subtitle != null &&
                        action.subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        action.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: warm.mutedSoft, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
              if (action.shortcut != null)
                Text(
                  action.shortcut!,
                  style: CladeFonts.mono(
                    context,
                    size: 11,
                    color: warm.mutedSoft,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
