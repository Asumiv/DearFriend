import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../services/desktop_window_service.dart';
import 'clade_backdrop.dart';
import 'clade_ui.dart';

/// Secondary workspace pages keep the desktop caption controls and a readable
/// column even when the window is maximized.
class CladeDetailPage extends StatelessWidget {
  const CladeDetailPage({
    super.key,
    required this.title,
    required this.backdrop,
    required this.child,
    this.maxWidth = 768,
  });

  final String title;
  final CladeBackdropKind backdrop;
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Scaffold(
      backgroundColor: warm.canvas,
      body: SafeArea(
        child: Column(
          children: [
            CladeDetailHeader(title: title),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CladeBackdrop(kind: backdrop),
                  Center(child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxWidth),
                    child: child,
                  )),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CladeDetailHeader extends StatelessWidget {
  const CladeDetailHeader({super.key, required this.title, this.actions = const []});

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return DesktopWindowDragBar(
      height: 52,
      padding: EdgeInsets.only(
        left: DesktopWindowService.isMacOSDesktop ? 76 : 16,
        right: DesktopWindowService.isWindowsDesktop ? 10 : 16,
      ),
      decoration: BoxDecoration(
        color: warm.canvas,
        border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
      ),
      child: Row(children: [
        CladeCircleButton(
          icon: Icons.arrow_back_rounded,
          tooltip: context.l10n.back,
          onTap: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 12),
        Expanded(child: IgnorePointer(child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: CladeFonts.serif(context, size: 19),
        ))),
        ...actions,
        if (DesktopWindowService.isWindowsDesktop)
          const DesktopWindowControls(),
      ]),
    );
  }
}
