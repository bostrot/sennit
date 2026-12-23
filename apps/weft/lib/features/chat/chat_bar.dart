import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import 'chat_bar_layout.dart';

/// One verb of a conversation's bar, in whichever button the surface uses.
class ChatBarAction extends StatelessWidget {
  const ChatBarAction({
    super.key,
    required this.mac,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final bool mac;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => mac
      ? MacToolbarButton(icon: icon, tooltip: tooltip, onPressed: onPressed)
      : IconButton(tooltip: tooltip, icon: Icon(icon), onPressed: onPressed);
}

/// The bar over a conversation: a face, a name, a line under it, and what can
/// be done. The phone's app bar, or on a Mac a slice of the window's toolbar.
///
/// It knows nothing about who is on the other side; a chat and the AI
/// companion both fill it in.
class ChatBarShell extends StatelessWidget implements PreferredSizeWidget {
  const ChatBarShell({
    super.key,
    required this.mac,
    this.tight = false,
    this.hasLeading = true,
    required this.avatar,
    required this.name,
    required this.subtitle,
    required this.openHint,
    this.onOpen,
    required this.actions,
  });

  final bool mac;

  /// Drawn closer together, on a phone too narrow for the name otherwise.
  final bool tight;

  /// Whether a back button leads the bar.
  final bool hasLeading;

  /// The face at a size; silent, because the name beside it speaks.
  final Widget Function(double size) avatar;
  final Widget name;
  final ({String text, Color color, bool strong}) subtitle;

  /// What pressing the title does, for a screen reader.
  final String openHint;

  /// Opens who this conversation is with; null where that leads nowhere.
  final VoidCallback? onOpen;
  final List<Widget> actions;

  @override
  Size get preferredSize =>
      Size.fromHeight(mac ? MacMetrics.toolbarHeight : 64);

  @override
  Widget build(BuildContext context) => mac ? _mac(context) : _phone(context);

  Widget _phone(BuildContext context) {
    final avatarBox = tight ? chatBarAvatarBoxTight : chatBarAvatarBox;
    return AppBar(
      toolbarHeight: 64,
      backgroundColor: context.colors.surfaceContainerLowest,
      titleSpacing: tight && hasLeading ? 0 : null,
      // The whole title — face, name and subtitle — opens the contact
      // profile, the way every messenger's header does; only the actions on
      // the trailing edge are something else. One node, marked as the
      // screen's heading, with the profile as what pressing it does: three
      // nodes read in isolation ("Anna", "Merged · WhatsApp, Signal", and an
      // avatar reading "AK") is the same failure the inbox row had.
      title: MergeSemantics(
        child: Semantics(
          header: true,
          button: onOpen != null,
          hint: onOpen == null ? null : openHint,
          child: InkWell(
            borderRadius: WeftRadius.allSm,
            onTap: onOpen,
            child: Row(
              children: [
                SizedBox(
                  width: avatarBox,
                  height: 48,
                  child: Center(child: avatar(38)),
                ),
                const SizedBox(width: chatBarAvatarGap),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      name,
                      Text(
                        subtitle.text,
                        style: context.text.labelSmall?.copyWith(
                          color: subtitle.color,
                          fontWeight: subtitle.strong ? FontWeight.w600 : null,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: actions,
    );
  }

  /// The thread's slice of the window's toolbar.
  ///
  /// The same three facts the phone's bar carries — who, on what, and what can
  /// be done about it — at a quarter of the height. A 48pt avatar and a 22pt
  /// name over a window is a phone screen's proportions; the system puts the
  /// conversation's name at 13pt and gets on with showing the conversation.
  Widget _mac(BuildContext context) => MacGlass(
    kind: MacGlassKind.toolbar,
    border: Border(
      bottom: BorderSide(color: context.palette.divider, width: 0.5),
    ),
    child: MacToolbar(
      // Opened over the whole window — from search, a notification, a
      // link — the bar starts under the traffic lights and has no list
      // beside it to go back to. It keeps clear of the one and offers the
      // other; in the shell's thread pane it is neither.
      leadingInset: macToolbarInsetFor(context),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (macRouteCoversWindow(context)) ...[
            MacToolbarButton(
              icon: Icons.arrow_back_ios_new_rounded,
              tooltip: context.l10n.commonBack,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(width: WeftSpace.xs),
          ],
          Semantics(
            button: true,
            label: openHint,
            child: MouseRegion(
              cursor: SystemMouseCursors.basic,
              child: GestureDetector(
                onTap: onOpen,
                child: ExcludeSemantics(child: avatar(26)),
              ),
            ),
          ),
        ],
      ),
      // The name opens the profile as well as the face beside it: the
      // whole title is one target on every other surface, and a click on
      // the name that did nothing would be the odd one out. The avatar
      // stays the screen reader's button, so this one adds no node.
      titleWidget: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: MergeSemantics(
          child: Semantics(
            header: true,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                name,
                if (subtitle.text.isNotEmpty)
                  Text(
                    subtitle.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.labelSmall?.copyWith(
                      color: subtitle.color,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [MacToolbarGroup(children: actions)],
    ),
  );
}
