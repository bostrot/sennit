import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show KnownPhone;

import '../data/direct_peer.dart' show isBridgeAccount;
import 'phone_search.dart';

/// One room of a merged chat, and whose it is on its own network.
@immutable
class SingleChat {
  const SingleChat({
    required this.roomId,
    required this.network,
    required this.name,
    required this.address,
    this.avatarUrl,
  });

  final String roomId;
  final ChatNetwork network;

  /// What they call themselves there. Anybody can choose any name, so it is
  /// never shown without [network] and [address].
  final String name;

  /// Their number or id.
  final String address;
  final String? avatarUrl;
}

/// The full address of [handle] when it is an ordinary Matrix account, whose
/// name anybody could have chosen: neither one the bridge on the user's own
/// server made nor a number of this phone's SMS.
String? addressToShow(NetworkHandle handle, {required String? ownId}) =>
    handle.id.startsWith('@') &&
        !isBridgeAccount(
          handle.matrixUserId,
          handle.network,
          ownId: ownId,
          bot: false,
        )
    ? handle.matrixUserId
    : null;

/// The number behind [chat], or else its address: what tells two people of one
/// name apart.
String accountAddress(NetworkHandle chat, {required String? ownId}) {
  if (handlePhone(chat) case final number?) {
    return isolatedNumber(KnownPhone.international(number));
  }
  // l10n-ignore: an account's address, kept left to right.
  return '\u2066${addressToShow(chat, ownId: ownId) ?? chat.remoteId}\u2069';
}

/// The network and the number or id there: what a name anybody can choose is
/// told apart by.
String networkAddress(ChatNetwork network, String address) =>
    // l10n-ignore: a network's name and an address, nothing to translate.
    '${network.label} · $address';

/// Shows a [SingleChat] over the screen in the context, only to look at:
/// nothing is marked as read, and Back returns.
///
/// A port, as in `chat_opener.dart`: `main.dart` puts the conversation screen
/// behind it. Null without that.
final singleChatOpenerProvider =
    Provider<void Function(BuildContext context, SingleChat chat)?>(
      (ref) => null,
    );
