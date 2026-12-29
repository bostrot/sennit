import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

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
