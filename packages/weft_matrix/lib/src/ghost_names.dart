import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';

/// Compiled once: this runs for every sender of every message.
final RegExp _networkTag = RegExp(
  r'\s*\((WA|WhatsApp|Signal|Telegram|TG|SMS|FB|'
  r'Messenger|IG|Instagram|Discord|Slack|GChat|iMessage|LinkedIn|'
  r'Meta|X|Twitter|MM|Mattermost)\)\s*$',
);

final Map<String, String> _untagged = {};

/// A network-decorated ghost name, undecorated.
///
/// Bridge display-name templates append the network — "Anna (WA)",
/// "Anna (Signal)" — which is redundant in a UI that already labels every
/// chat with its network glyph, and noise in a merged conversation.
String stripNetworkTag(String name) {
  final known = _untagged[name];
  if (known != null) return known;
  final stripped = name.replaceFirst(_networkTag, '').trim();
  final result = stripped.isEmpty ? name : stripped;
  // The same few thousand names, asked about on every rebuild. Dropped
  // wholesale when it grows, so a renamed contact cannot leak for ever.
  if (_untagged.length > 8192) _untagged.clear();
  return _untagged[name] = result;
}

/// The id a bridge ghost stands for on its own network: the phone number of
/// `@whatsapp_4915112345678:hs`, the uuid of `@signal_…`. A Matrix user is
/// their own id.
String ghostRemoteId(String matrixUserId, ChatNetwork network) {
  if (network == ChatNetwork.matrix) return matrixUserId;

  var localpart = matrixUserId.startsWith('@')
      ? matrixUserId.substring(1)
      : matrixUserId;
  final colon = localpart.indexOf(':');
  if (colon >= 0) localpart = localpart.substring(0, colon);
  if (localpart.startsWith('_')) localpart = localpart.substring(1);

  final underscore = localpart.indexOf('_');
  return underscore >= 0 ? localpart.substring(underscore + 1) : localpart;
}

final RegExp _phoneDigits = RegExp(r'^\d{6,15}$');

/// What the user calls [user]: the merged contact they belong to, by the rule
/// of [PeopleLookup], and otherwise their [ghostDisplayName].
String memberName(sdk.User user, ChatNetwork network, PeopleLookup people) =>
    people(user.id)?.name ?? ghostDisplayName(user, network);

/// What to call [user] in a list of names: the member event's name without
/// the bridge's network tag.
///
/// Without a name — a member event that is lazy-loaded and not here yet, or
/// a ghost the bridge never named — a bridged ghost whose id is a phone
/// number is shown as that number, which is how its own network would show
/// a stranger. The SDK's fallback turned `@whatsapp_4915112345678` into
/// "Whatsapp 4915112345678".
String ghostDisplayName(sdk.User user, ChatNetwork network) {
  final name = user.displayName?.trim();
  if (name != null && name.isNotEmpty) {
    return isAccountName(user.id, name)
        ? readableAccountName(name)
        : stripNetworkTag(name);
  }
  if (network != ChatNetwork.matrix) {
    final remote = ghostRemoteId(user.id, network);
    if (_phoneDigits.hasMatch(remote)) return '+$remote';
  }
  return user.calcDisplayname();
}

/// Whether [name] is only the account name of [userId], which homeservers
/// give an account as its name until its owner chooses one.
bool isAccountName(String userId, String name) => userId.startsWith('@$name:');

final RegExp _accountNameParts = RegExp('[._=/+-]+');

/// An account name written like a name: "tom.example" is "Tom Example".
String readableAccountName(String localpart) {
  final words = [
    for (final word in localpart.split(_accountNameParts))
      if (word.isNotEmpty) word[0].toUpperCase() + word.substring(1),
  ];
  return words.isEmpty ? localpart : words.join(' ');
}
