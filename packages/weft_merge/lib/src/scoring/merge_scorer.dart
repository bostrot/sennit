import 'package:meta/meta.dart';
import 'package:weft_domain/weft_domain.dart';

import 'similarity.dart';

/// Why the scorer thinks two handles are the same person.
///
/// Surfaced verbatim in the merge UI. A suggestion the user can't understand is
/// a suggestion they won't trust, so every signal carries its own explanation.
enum MergeSignal {
  phoneExact('Same phone number', 0.95),
  emailExact('Same email address', 0.90),

  /// Identical full names on two different networks.
  ///
  /// Weighted above the suggest threshold deliberately: in practice bridges
  /// expose almost nothing else. Phone numbers only survive on some networks
  /// (Signal moved to opaque account ids), emails essentially never, and
  /// avatars are not compared until they have been fetched. Without this,
  /// merge suggestions were mathematically impossible — the strongest
  /// available evidence, a name matching exactly, scored 0.50 against a 0.55
  /// bar. It is still a *suggestion*: nothing merges without a tap.
  nameExact('Identical name', 0.62),

  /// The same first and last name, one of the two also carrying a middle name
  /// — "Joanne Trenkel" on WhatsApp, "Joanne Kristina Trenkel" on Telegram.
  ///
  /// Networks disagree about middle names all the time: a phone book entry
  /// has one, a profile somebody typed on a phone does not. Neither identical
  /// nor close enough by edit distance (the middle name is a third of the
  /// string), so the same person stayed two chats with no suggestion at all.
  /// Counted as exact for the gate below — every part of the shorter name is
  /// in the longer one, in order, first and last included — and merges on its
  /// own under the same rule as [nameExact] (see
  /// [MergeCandidate.qualifiesForAutoMerge]). Weighted just under it, so a
  /// pair with the identical name still ranks first.
  nameMiddleDropped('Same first and last name', 0.58),

  nameSimilar('Very similar name', 0.50),
  avatarSimilar('Nearly identical avatar', 0.40),

  /// One is called by a name the other has too: "Joanne" and "Joanne Trenkel",
  /// "Joanne K." and "Joanne Trenkel". Far too common to propose anything on;
  /// it only orders the list of someone already looking for a match. See
  /// [MergeScorer.resemblances].
  nameShared('Shares a name', 0.20),
  sharedGroups('Shared group memberships', 0.15);

  const MergeSignal(this.explanation, this.weight);

  final String explanation;

  /// Confidence this signal alone confers, in `[0, 1)`.
  final double weight;
}

/// A proposed merge of two handles, with its evidence.
@immutable
class MergeCandidate {
  const MergeCandidate({
    required this.a,
    required this.b,
    required this.score,
    required this.signals,
  });

  final NetworkHandle a;
  final NetworkHandle b;

  /// Combined confidence in `[0, 1]`.
  final double score;

  /// Contributing signals, strongest first.
  final List<MergeSignal> signals;

  /// True when at least one signal is strong enough to stand alone.
  bool get hasIdentitySignal => signals.any(
    (s) => s == MergeSignal.phoneExact || s == MergeSignal.emailExact,
  );

  /// Whether this pair merges without asking: a one-to-one conversation
  /// (handles only ever describe DM peers), the same first and last name —
  /// identical, or one side with a middle name the other leaves out — at
  /// least two words long, and two *different* messengers. Nothing else
  /// auto-merges — a phone or email match still only suggests, because those
  /// can be shared devices and family addresses.
  ///
  /// A network that opts out ([ChatNetwork.allowsAutoMerge], SimpleX) is
  /// only ever suggested: its names are self-chosen per profile, and the
  /// person kept that identity apart on purpose.
  ///
  /// The pair is not the whole check: [IdentityGraph.applyAutoMerges] also
  /// refuses two *contacts* that each already reach someone on the same
  /// network, and an unmerge is remembered so it does not happen again.
  bool get qualifiesForAutoMerge =>
      a.network != b.network &&
      a.network.allowsAutoMerge &&
      b.network.allowsAutoMerge &&
      (signals.contains(MergeSignal.nameExact) ||
          signals.contains(MergeSignal.nameMiddleDropped));

  String get explanation => signals.map((s) => s.explanation).join(' · ');

  @override
  String toString() =>
      'MergeCandidate(${a.id} ~ ${b.id}, ${score.toStringAsFixed(2)}, '
      '[${signals.map((s) => s.name).join(",")}])';
}

/// Tunables for [MergeScorer]. Exposed in settings so a user who gets a bad
/// suggestion can tighten the thresholds rather than turn merging off.
@immutable
class MergeScoringConfig {
  const MergeScoringConfig({
    this.suggestThreshold = 0.55,
    this.nameSimilarityThreshold = 0.92,
    this.avatarHammingThreshold = 6,
    this.autoMergeOnIdentitySignal = false,
    this.defaultCountryCode,
  });

  /// Minimum combined score to surface a suggestion.
  final double suggestThreshold;

  /// Minimum Jaro-Winkler score for [MergeSignal.nameSimilar].
  final double nameSimilarityThreshold;

  /// Maximum avatar Hamming distance for [MergeSignal.avatarSimilar].
  final int avatarHammingThreshold;

  /// When true, [MergeCandidate.qualifiesForAutoMerge] pairs — identical
  /// substantial name, different networks, one-to-one — merge without
  /// asking. Everything else stays a suggestion.
  final bool autoMergeOnIdentitySignal;

  /// Country calling code (no `+`) used to interpret national-format numbers.
  final String? defaultCountryCode;
}

/// Scores whether two [NetworkHandle]s are the same person.
///
/// Signals combine with noisy-OR — `1 - Π(1 - wᵢ)` — rather than a sum. Two
/// weak signals reinforce each other without any combination ever exceeding
/// 1.0, and no amount of weak evidence can fake a strong identity match.
class MergeScorer {
  const MergeScorer({this.config = const MergeScoringConfig()});

  final MergeScoringConfig config;

  /// Scores one pair. Returns null when the pair is ineligible or scores below
  /// [MergeScoringConfig.suggestThreshold].
  MergeCandidate? score(
    NetworkHandle a,
    NetworkHandle b, {
    Set<String> sharedGroupRoomIds = const {},
  }) => _score(
    _Features.of(a, config),
    _Features.of(b, config),
    sharedGroupRoomIds: sharedGroupRoomIds,
  );

  MergeCandidate? _score(
    _Features fa,
    _Features fb, {
    Set<String> sharedGroupRoomIds = const {},
  }) {
    final a = fa.handle;
    final b = fb.handle;
    if (a.id == b.id) return null;

    final signals = _signals(fa, fb);

    if (sharedGroupRoomIds.isNotEmpty) {
      signals.add(MergeSignal.sharedGroups);
    }

    if (signals.isEmpty) return null;

    // At least one signal must be *exact* — a name, a number or an email
    // matching to the letter. Resemblance alone (similar names, similar
    // avatars, shared groups) used to clear the score bar in combination,
    // and the result was an endless drip of look-alike pairs: merge one,
    // the next weak candidate takes its place. Soft signals still raise
    // confidence and still show as evidence; they no longer open the door.
    const exact = {
      MergeSignal.phoneExact,
      MergeSignal.emailExact,
      MergeSignal.nameExact,
      MergeSignal.nameMiddleDropped,
    };
    if (!signals.any(exact.contains)) return null;

    var inverse = 1.0;
    for (final s in signals) {
      inverse *= 1 - s.weight;
    }
    final combined = 1 - inverse;
    if (combined < config.suggestThreshold) return null;

    signals.sort((x, y) => y.weight.compareTo(x.weight));
    return MergeCandidate(a: a, b: b, score: combined, signals: signals);
  }

  /// Everything that speaks for [a] and [b] being one person, strongest first
  /// — also what is too weak for [score] to propose a merge on.
  ///
  /// For someone who has already said "this is the same person as…" and is
  /// looking for the other chat: a wrong guess there costs a glance, not a
  /// suggestion nobody asked for.
  List<MergeSignal> resemblances(NetworkHandle a, NetworkHandle b) {
    final fa = _Features.of(a, config);
    final fb = _Features.of(b, config);
    final signals = _signals(fa, fb);
    final named =
        signals.contains(MergeSignal.nameExact) ||
        signals.contains(MergeSignal.nameMiddleDropped) ||
        signals.contains(MergeSignal.nameSimilar);
    if (!named && _sharesName(fa.name, fb.name)) {
      signals.add(MergeSignal.nameShared);
    }
    return signals..sort((x, y) => y.weight.compareTo(x.weight));
  }

  List<MergeSignal> _signals(_Features fa, _Features fb) {
    final a = fa.handle;
    final b = fb.handle;
    final signals = <MergeSignal>[];

    final phoneA = fa.phone;
    if (phoneA != null && phoneA == fb.phone) {
      signals.add(MergeSignal.phoneExact);
    }

    final emailA = fa.email;
    if (emailA != null && emailA == fb.email) {
      signals.add(MergeSignal.emailExact);
    }

    final nameA = fa.name;
    final nameB = fb.name;
    // Names are only evidence *across* networks: two same-network handles
    // with one name are usually two people who share it, not one person
    // twice — a bridge gives each person exactly one handle per network.
    if (a.network != b.network && nameA.isNotEmpty && nameB.isNotEmpty) {
      // A bare first name is far too common to be evidence on its own; only
      // a name with more than one part counts. And a "name" with a digit in
      // it is not a name at all — bridge ghosts wear formatted phone numbers
      // and account ids as display names, two *different* people render as
      // the same number-shaped string, and one such match poisons a contact
      // that every later merge then drags along.
      final substantial = nameA.contains(' ') || nameB.contains(' ');
      final identifierShaped = fa.nameHasDigit || fb.nameHasDigit;
      if (substantial && !identifierShaped) {
        if (nameA == nameB) {
          signals.add(MergeSignal.nameExact);
        } else if (_middleDropped(nameA, nameB)) {
          signals.add(MergeSignal.nameMiddleDropped);
        } else if (jaroWinkler(nameA, nameB) >=
            config.nameSimilarityThreshold) {
          signals.add(MergeSignal.nameSimilar);
        }
      }
    }

    final hashA = a.avatarDHash;
    final hashB = b.avatarDHash;
    if (hashA != null &&
        hashB != null &&
        hammingDistance64(hashA, hashB) <= config.avatarHammingThreshold) {
      signals.add(MergeSignal.avatarSimilar);
    }

    return signals;
  }

  /// Scores every cross-network pair in [handles], strongest first.
  ///
  /// Pairs already merged into the same contact are skipped, as are pairs the
  /// user has explicitly rejected — [rejectedPairs] holds [pairKey] values.
  List<MergeCandidate> scoreAll(
    List<NetworkHandle> handles, {
    Set<String> rejectedPairs = const {},
    Map<String, Set<String>> sharedGroupsByPair = const {},
  }) {
    // Normalised once per handle rather than once per pair: the folding is
    // regular-expression work, and done inside the pair loop it was most of a
    // pass — over half a second on the UI thread for a few hundred contacts.
    final features = [for (final h in handles) _Features.of(h, config)];

    // Only pairs that share a number, an address or a name can be proposed —
    // [score] refuses any pair without one of those exact signals — so those
    // are the only pairs scored, found by bucketing rather than by trying all
    // n² of them. Visited in the same (i, j) order as before.
    final buckets = <String, List<int>>{};
    void bucket(String key, int i) => (buckets[key] ??= []).add(i);
    for (var i = 0; i < features.length; i++) {
      final f = features[i];
      if (f.phone case final phone?) bucket('p:$phone', i);
      if (f.email case final email?) bucket('e:$email', i);
      if (f.name.isNotEmpty) bucket('n:${f.name}', i);
      // First and last name, so a pair that differs only by a middle name
      // meets in one bucket too.
      if (_firstAndLast(f.name) case final core?) bucket('c:$core', i);
    }
    final pairs = <int>{};
    for (final members in buckets.values) {
      for (var x = 0; x < members.length; x++) {
        for (var y = x + 1; y < members.length; y++) {
          pairs.add(members[x] * handles.length + members[y]);
        }
      }
    }

    final out = <MergeCandidate>[];
    for (final pair in pairs.toList()..sort()) {
      final a = handles[pair ~/ handles.length];
      final b = handles[pair % handles.length];

      final key = pairKey(a.id, b.id);
      if (rejectedPairs.contains(key)) continue;

      // Already the same contact — nothing to propose.
      if (a.unifiedContactId != null &&
          a.unifiedContactId == b.unifiedContactId) {
        continue;
      }

      final candidate = _score(
        features[pair ~/ handles.length],
        features[pair % handles.length],
        sharedGroupRoomIds: sharedGroupsByPair[key] ?? const {},
      );
      if (candidate != null) out.add(candidate);
    }
    out.sort((x, y) => y.score.compareTo(x.score));
    return out;
  }
}

/// Whether two normalised names have a word of three letters or more in common.
/// A digit makes it a number or an account id, not a name.
bool _sharesName(String a, String b) {
  final own = {
    for (final word in a.split(' '))
      if (word.length > 2 && !_Features._digit.hasMatch(word)) word,
  };
  return own.isNotEmpty && b.split(' ').any(own.contains);
}

/// "first last" of a normalised name with at least two parts, else null.
String? _firstAndLast(String name) {
  final parts = name.split(' ');
  if (parts.length < 2) return null;
  return '${parts.first} ${parts.last}';
}

/// Whether one normalised name is the other with middle names left out:
/// the same first and last part, and every part of the shorter one found in
/// the longer one in order. "joanne trenkel" and "joanne kristina trenkel" are;
/// "anna maria" and "anna marie" are not, nor is a bare first name.
bool _middleDropped(String a, String b) {
  final pa = a.split(' ');
  final pb = b.split(' ');
  if (pa.length < 2 || pb.length < 2 || pa.length == pb.length) return false;
  final (short, long) = pa.length < pb.length ? (pa, pb) : (pb, pa);
  if (short.first != long.first || short.last != long.last) return false;
  var j = 0;
  for (final part in short) {
    while (j < long.length && long[j] != part) {
      j++;
    }
    if (j == long.length) return false;
    j++;
  }
  return true;
}

/// What [MergeScorer] compares of one handle, normalised once.
class _Features {
  _Features._(this.handle, this.phone, this.email, this.name)
    : nameHasDigit = _digit.hasMatch(name);

  factory _Features.of(NetworkHandle h, MergeScoringConfig config) =>
      _Features._(
        h,
        normalizePhone(
          // Not out of the account name: whoever chose that could choose any.
          h.phoneE164,
          defaultCountryCode: config.defaultCountryCode,
        ),
        normalizeEmail(h.email),
        h.displayName == null ? '' : normalizeName(h.displayName!),
      );

  static final RegExp _digit = RegExp(r'\d');

  final NetworkHandle handle;
  final String? phone;
  final String? email;
  final String name;
  final bool nameHasDigit;
}

/// Order-independent key for a handle pair, so a decision recorded as (a, b)
/// is still found when the pair is later considered as (b, a).
String pairKey(String handleIdA, String handleIdB) {
  return handleIdA.compareTo(handleIdB) <= 0
      ? '$handleIdA|$handleIdB'
      : '$handleIdB|$handleIdA';
}
