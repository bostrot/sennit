import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../data/direct_peer.dart' show isNamedByNetwork;

/// Where a bridged conversation's call actually happens.
///
/// Sennit's own calls ride Matrix, and a bridged contact's ghost will never
/// answer an `m.call.invite` — the call has to happen in the network's own
/// app. This resolves the deep link that gets the user there: the contact in
/// WhatsApp, the number in Signal, and failing anything better, the dialler.
class ExternalCallRoute {
  const ExternalCallRoute({required this.uri, required this.label});

  final Uri uri;

  /// Button/tooltip text: "Call in WhatsApp", "Call +49 171 …".
  final String label;
}

/// The best external route for [chat], or null when there is nothing to open.
///
/// Preference order is the chat's own: the active send network first, then the
/// other bridged legs, then a bare phone number for the dialler. A Matrix-native
/// chat returns null — the in-app call button already handles it.
///
/// A number out of an account's name counts only where [ownId]'s own bridge,
/// or this phone, named it.
ExternalCallRoute? externalCallRouteFor(
  AppL10n l10n,
  Chat chat,
  UnifiedContact? contact, {
  required String? ownId,
}) {
  final ordered = <ChatNetwork>[
    if (chat.sendNetwork != null) chat.sendNetwork!,
    ...chat.networks,
  ];

  String? anyPhone;
  for (final network in ordered) {
    final handle = contact?.handleFor(network);
    final phone = handle?.phoneE164;
    anyPhone ??= phone;

    final route = _routeFor(
      l10n,
      network,
      phone: phone,
      remoteId: handle != null && isNamedByNetwork(handle, ownId: ownId)
          ? handle.remoteId
          : null,
    );
    if (route != null) return route;
  }

  if (anyPhone != null) {
    return ExternalCallRoute(
      uri: Uri.parse('tel:$anyPhone'),
      label: l10n.callExternalAnyPhone(anyPhone),
    );
  }
  return null;
}

ExternalCallRoute? _routeFor(
  AppL10n l10n,
  ChatNetwork network, {
  String? phone,
  String? remoteId,
}) {
  switch (network) {
    case ChatNetwork.whatsapp:
      // wa.me opens the conversation with the call button one tap away —
      // WhatsApp exposes no public start-a-call intent.
      final digits = phone?.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits == null || digits.isEmpty) return null;
      return ExternalCallRoute(
        uri: Uri.parse('https://wa.me/$digits'),
        label: l10n.callExternalInNetwork(ChatNetwork.whatsapp.label),
      );
    case ChatNetwork.signal:
      if (phone == null) return null;
      return ExternalCallRoute(
        uri: Uri.parse('https://signal.me/#p/$phone'),
        label: l10n.callExternalInNetwork(ChatNetwork.signal.label),
      );
    case ChatNetwork.telegram:
      // Telegram ids are not phone numbers; a phone is only known when the
      // contact was matched by one.
      if (phone == null) return null;
      return ExternalCallRoute(
        uri: Uri.parse('https://t.me/$phone'),
        label: l10n.callExternalInNetwork(ChatNetwork.telegram.label),
      );
    case ChatNetwork.sms || ChatNetwork.gmessages:
      final number =
          phone ??
          (remoteId == null ? null : phoneFromRemoteId(network, remoteId));
      if (number == null || number.isEmpty) return null;
      return ExternalCallRoute(
        uri: Uri.parse('tel:$number'),
        label: l10n.callExternalAnyPhone(number),
      );
    default:
      return null;
  }
}
