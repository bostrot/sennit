import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart' show RoomTrust;

import '../../app/localisation.dart';

/// Says, in the chat it applies to, that something here can read what you send
/// and has not been checked.
///
/// In the conversation rather than in settings because that is where the
/// decision is made: the moment worth interrupting is the one before a message
/// is typed, not a screen the user visits once a year. A card and not a dialog
/// for the same reason: it must not stop anyone sending.
///
/// About other people's devices it says so once and can be put away;
/// [UnverifiedDevicesSign] stays in the bar, and another unverified device
/// brings the card back. About a device of one's own it cannot be put away.
///
/// Renders nothing at all when there is nothing to say.
class UnverifiedDevicesBanner extends StatelessWidget {
  const UnverifiedDevicesBanner({
    super.key,
    required this.trust,
    required this.onVerify,
    required this.onDismiss,
  });

  final RoomTrust trust;

  /// Opens the one verification flow Weft has. Only offered when one of the
  /// unverified devices is the user's own, because that is the only case with
  /// an action behind the warning — another person's new phone is theirs to
  /// verify, and a button that could not fix it would be a button that lies.
  final VoidCallback onVerify;

  /// Puts the card away. Only offered where [onVerify] is not.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    if (!trust.hasWarning) return const SizedBox.shrink();

    // An unverified device *of your own* is a problem you can fix in two taps,
    // and it means Sennit cannot promise your messages are only reaching you:
    // error red, with the button. Someone else's is the ordinary state of
    // every Matrix contact you have not personally verified, and no action in
    // this app resolves it. Painting that one red and unclearable is how a
    // warning stops being read at all, including the one that matters.
    final own = trust.includesOwnDevice;
    final colors = context.colors;
    final ink = own ? colors.onErrorContainer : colors.onSurface;
    final message = own
        ? context.l10n.chatUnverifiedOwnDevice
        : context.l10n.chatUnverifiedOtherDevices(
            trust.unverifiedDevices,
            trust.unverifiedUsers,
          );
    final words = Row(
      children: [
        ExcludeSemantics(
          child: Icon(unverifiedDevicesIcon(trust), size: 20, color: ink),
        ),
        const SizedBox(width: WeftSpace.md),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
            child: ExcludeSemantics(
              child: Text(
                message,
                style: context.text.bodySmall?.copyWith(color: ink),
              ),
            ),
          ),
        ),
      ],
    );
    final button = own
        // "Verify" alone is a verb with no object once it is read out of the
        // card it sits in.
        ? Semantics(
            label: context.l10n.chatVerifyYourDevice,
            button: true,
            excludeSemantics: true,
            onTap: onVerify,
            child: TextButton(
              onPressed: onVerify,
              style: TextButton.styleFrom(foregroundColor: ink),
              child: Text(context.l10n.commonVerify),
            ),
          )
        : IconButton(
            icon: const Icon(Icons.close_rounded, size: 20),
            color: ink,
            tooltip: context.l10n.commonClose,
            onPressed: onDismiss,
          );
    // In large text the button would leave the words a letter a line.
    final under = own && MediaQuery.textScalerOf(context).scale(10) > 13;

    // A live region, because the card *appearing* is the event. It arrives in
    // response to a trust change — someone in the room signed in on a new
    // phone — and a reader who is already in the composer gets no other sign
    // that what they are about to send has grown a new audience.
    //
    // `explicitChildNodes` keeps the button reachable underneath the
    // announcement: the warning has to be read *before* the control, and the
    // control still has to be a control.
    return Semantics(
      liveRegion: true,
      container: true,
      explicitChildNodes: true,
      label: message,
      child: WeftNoticeCard(
        color: own ? colors.errorContainer : null,
        padding: EdgeInsetsDirectional.only(
          start: WeftSpace.lg,
          end: own ? WeftSpace.sm : 0,
        ),
        child: under
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [words, button],
              )
            : Row(
                children: [
                  Expanded(child: words),
                  const SizedBox(width: WeftSpace.sm),
                  button,
                ],
              ),
      ),
    );
  }
}

/// The shield both the card and the sign carry, so the one explains the other.
IconData unverifiedDevicesIcon(RoomTrust trust) => trust.includesOwnDevice
    ? Icons.gpp_maybe_rounded
    : Icons.gpp_maybe_outlined;

/// The small shield in a conversation's bar, there for as long as a device in
/// it is unverified, whatever became of [UnverifiedDevicesBanner].
class UnverifiedDevicesSign extends StatelessWidget {
  const UnverifiedDevicesSign({
    super.key,
    required this.trust,
    required this.open,
    required this.onPressed,
  });

  final RoomTrust trust;

  /// Whether the card is up.
  final bool open;

  /// Verifies one's own device, or shows and hides the card about others'.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final own = trust.includesOwnDevice;
    final label = own
        ? context.l10n.chatVerifyYourDevice
        : context.l10n.chatUnverifiedSign;
    final color = own ? context.colors.error : context.colors.onSurfaceVariant;
    final icon = unverifiedDevicesIcon(trust);
    return MergeSemantics(
      child: Semantics(
        expanded: own ? null : open,
        child: context.isMac
            ? MacToolbarButton(
                icon: icon,
                tooltip: label,
                accent: color,
                onPressed: onPressed,
              )
            : IconButton(
                icon: Icon(icon, size: 22),
                color: color,
                tooltip: label,
                onPressed: onPressed,
              ),
      ),
    );
  }
}
