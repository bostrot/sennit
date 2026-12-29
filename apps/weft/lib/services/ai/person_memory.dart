import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';

import 'ai_binding.dart';
import 'writing_style.dart';

/// What the user has noted for the AI features, and what Sennit learned on its
/// own, in two layers.
///
/// * **Group memory** — detailed, one per group: what is going on, plans,
///   the tone used there, the in-jokes. Filed under the chat's rooms,
///   `room:<id>` (see [chatMemoryKeys]).
/// * **Person memory** — one per person, used in every chat they are in:
///   what they like to be called, relationship, birthday, du or Sie,
///   language, and — for the person a direct chat is with — that chat's
///   plans and topics too. Filed under the person's network handles,
///   `handle:<id>`, or `dm:<room>` / `user:<mxid>` for a person Sennit has
///   no handle for (see [personMemoryKeys]).
///
/// A direct chat has no memory of its own beside its person's: what older
/// versions kept for it is moved into theirs ([foldChatInto]). Only the
/// user's own writing style in it stays under its rooms.
///
/// Each layer has the user's own note, which the model never touches, and the
/// [learned] facts it keeps up to date by itself (see [applyLearning]) — each
/// with when it was learned, and pinned once the user edits it, after which
/// the model leaves it alone too. The last automatic update can be undone
/// ([undo]). [suggestions] are facts an older version offered for a yes or a
/// no; nothing adds to them any more, and those still waiting are shown until
/// answered.
///
/// One book for both, keyed by those prefixes, because the operations are the
/// same and so is where it is kept. A person is whatever set of handles Sennit
/// has merged into one contact, so a note written while Anna's WhatsApp and
/// Signal were two chats is found under both once they are merged, and stays
/// on each if they are split again. [noteFor] joins what the keys hold, and
/// [withNote] writes the one note back to every key — which is how two notes
/// for one person become one the first time it is edited.
///
/// Stored as one blob in the keychain (`SecretStore.personMemory`), never in
/// the database beside the messages, and never in a log: the `toString` says
/// how many, not what.
@immutable
class MemoryBook {
  const MemoryBook({
    this.notes = const {},
    this.learned = const {},
    this.suggestions = const {},
    this.dismissed = const {},
    this.undo,
    this.merged = false,
    this.backup,
  });

  static const MemoryBook empty = MemoryBook();

  /// The note under each key, Markdown as the user typed it.
  final Map<String, String> notes;

  /// What the model learned under each key, oldest first.
  final Map<String, List<LearnedFact>> learned;

  /// Facts the model proposed and the user has not answered yet.
  final Map<String, List<String>> suggestions;

  /// Facts the user said no to — dismissed, deleted, or undone — so the model
  /// is not let learn them again. Bounded per key by
  /// [kPersonMemoryDismissedLimit].
  final Map<String, List<String>> dismissed;

  /// The last automatic update, for undoing it; null when there is none, or
  /// it was undone.
  final MemoryUndo? undo;

  /// Whether every direct chat's memory has been moved into its person's —
  /// see [mergeDirectChats]. Done once.
  final bool merged;

  /// The book as it was before [mergeDirectChats], as JSON, kept until the
  /// move has been saved and read back once; null after that.
  final Map<String, Object?>? backup;

  /// The note for a person filed under [keys]: the distinct notes the keys
  /// hold, in key order, joined by a blank line. Empty when there is none.
  String noteFor(Iterable<String> keys) {
    final seen = <String>{};
    final parts = <String>[];
    for (final key in keys) {
      final note = notes[key]?.trim() ?? '';
      if (note.isNotEmpty && seen.add(note)) parts.add(note);
    }
    return parts.join('\n\n');
  }

  /// The facts waiting for an answer for [keys], without duplicates.
  List<String> suggestionsFor(Iterable<String> keys) =>
      _union(suggestions, keys);

  /// The facts learned for [keys], oldest first, without duplicates.
  ///
  /// Given the [rooms] a chat is made of now, those that stand there: one
  /// that was rewritten from what another room said is back once that room is
  /// out of the chat, see [LearnedFact.over]. With [only], just the ones
  /// learned from these rooms and no other ([LearnedFact.usableIn]) — what a
  /// suggestion nobody asked for may be written from — and, without [pins],
  /// not even what the user pinned elsewhere. Without [rooms], every fact that
  /// nothing replaced.
  List<LearnedFact> learnedFor(
    Iterable<String> keys, {
    Set<String>? rooms,
    bool only = false,
    bool pins = true,
  }) => [
    for (final fact in _all(keys))
      if (rooms == null
          ? fact.pinned || fact.over.isEmpty
          : !fact.hiddenIn(rooms) &&
                (!only ||
                    (pins ? fact.usableIn(rooms) : fact.learnedIn(rooms))))
        fact,
  ];

  /// Every fact under [keys], those no longer standing somewhere included:
  /// what the operations that write a layer back work on. The same words
  /// under two keys are one fact, learned from the rooms of both.
  List<LearnedFact> _all(Iterable<String> keys) {
    final at = <String, int>{};
    final facts = <LearnedFact>[];
    for (final key in keys) {
      for (final fact in learned[key] ?? const <LearnedFact>[]) {
        final id =
            '${fact.over.isEmpty || fact.pinned}${fact.style} '
            '${factKey(fact.text)}';
        final i = at[id];
        if (i == null) {
          at[id] = facts.length;
          facts.add(fact);
        } else {
          facts[i] = facts[i].copyWith(
            pinned: facts[i].pinned || fact.byUser,
            confirmed: facts[i].confirmed || fact.byUser,
            from: _withRooms(facts[i].from, fact.from),
          );
        }
      }
    }
    return facts;
  }

  /// Everything known about [keys], as a prompt is told it: the user's note,
  /// then the learned facts it does not already say, as a list. The style
  /// profile is not among them — the reply prompts are told it on its own,
  /// see [styleFor] — unless [withStyle].
  ///
  /// [rooms], [only] and [pins] as in [learnedFor]; the user's note is always
  /// in it.
  String memoryFor(
    Iterable<String> keys, {
    bool withStyle = false,
    Set<String>? rooms,
    bool only = false,
    bool pins = true,
  }) {
    final keyList = keys.toList();
    final note = noteFor(keyList);
    final facts = [
      for (final fact in learnedFor(
        keyList,
        rooms: rooms,
        only: only,
        pins: pins,
      ))
        if ((withStyle || !fact.style) && !_noteSays(note, fact.text))
          '- ${fact.text}',
    ];
    return [
      if (note.isNotEmpty) note,
      if (facts.isNotEmpty) facts.join('\n'),
    ].join('\n\n');
  }

  /// The style profile learned for [keys]: under a chat's, how the user
  /// writes there; under a person's, how they write; under [kOwnStyleKey],
  /// how the user usually writes. Null when there is none.
  ///
  /// One person can have several, each learned in another chat: the user's
  /// own choice first, then the one from [rooms], then the newest. [only] and
  /// [pins] as in [learnedFor].
  LearnedFact? styleFor(
    Iterable<String> keys, {
    Set<String>? rooms,
    bool only = false,
    bool pins = true,
  }) {
    int rank(LearnedFact f) => f.pinned
        ? 2
        : rooms != null && f.usableIn(rooms)
        ? 1
        : 0;
    LearnedFact? best;
    for (final f in learnedFor(keys, rooms: rooms, only: only, pins: pins)) {
      if (!f.style) continue;
      if (best == null ||
          rank(f) > rank(best) ||
          (rank(f) == rank(best) && f.at.isAfter(best.at))) {
        best = f;
      }
    }
    return best;
  }

  /// Whether the last automatic update touched any of [keys].
  bool undoTouches(Iterable<String> keys) =>
      undo != null && keys.any(undo!.before.containsKey);

  List<String> _dismissedFor(Iterable<String> keys) => _union(dismissed, keys);

  static List<String> _union(
    Map<String, List<String>> map,
    Iterable<String> keys,
  ) {
    final seen = <String>{};
    return [
      for (final key in keys)
        for (final fact in map[key] ?? const <String>[])
          if (seen.add(factKey(fact))) fact,
    ];
  }

  /// [note] as the note for every one of [keys]. An empty note removes it.
  MemoryBook withNote(Iterable<String> keys, String note) {
    final text = note.trim();
    return _copy(
      notes: {...notes, for (final key in keys) key: text}
        ..removeWhere((_, v) => v.isEmpty),
    );
  }

  /// Adds what the model [proposed] to the facts waiting for [keys] — minus
  /// anything already in the note, already waiting, or once dismissed. See
  /// [mergeFactSuggestions].
  MemoryBook withProposals(Iterable<String> keys, List<String> proposed) {
    final keyList = keys.toList();
    if (keyList.isEmpty) return this;
    final merged = mergeFactSuggestions(
      note: noteFor(keyList),
      pending: suggestionsFor(keyList),
      dismissed: _dismissedFor(keyList),
      proposed: proposed,
    );
    return _copy(suggestions: _setAll(suggestions, keyList, merged));
  }

  /// [fact] written into the note as a bullet, and no longer waiting.
  MemoryBook accept(Iterable<String> keys, String fact) {
    final keyList = keys.toList();
    final note = noteFor(keyList);
    final line = '- ${fact.trim()}';
    final next = withNote(keyList, note.isEmpty ? line : '$note\n$line');
    return next._copy(
      suggestions: _setAll(next.suggestions, keyList, [
        for (final s in next.suggestionsFor(keyList))
          if (factKey(s) != factKey(fact)) s,
      ]),
    );
  }

  /// [fact] written into the person memory under [personKeys] instead of the
  /// chat's, and no longer waiting under [chatKeys] — "Add to profile".
  MemoryBook promote(
    Iterable<String> chatKeys,
    Iterable<String> personKeys,
    String fact,
  ) {
    final chatList = chatKeys.toList();
    final personList = personKeys.toList();
    final note = noteFor(personList);
    final line = '- ${fact.trim()}';
    final next = withNote(personList, note.isEmpty ? line : '$note\n$line');
    return next._copy(
      suggestions: _setAll(next.suggestions, chatList, [
        for (final s in next.suggestionsFor(chatList))
          if (factKey(s) != factKey(fact)) s,
      ]),
    );
  }

  /// [fact] no longer waiting, and remembered as unwanted.
  MemoryBook dismiss(Iterable<String> keys, String fact) {
    final keyList = keys.toList();
    final no = [..._dismissedFor(keyList), fact];
    return _copy(
      suggestions: _setAll(suggestions, keyList, [
        for (final s in suggestionsFor(keyList))
          if (factKey(s) != factKey(fact)) s,
      ]),
      dismissed: _setAll(
        dismissed,
        keyList,
        no.length > kPersonMemoryDismissedLimit
            ? no.sublist(no.length - kPersonMemoryDismissedLimit)
            : no,
      ),
    );
  }

  /// Everything about the person filed under [keys] gone: note, waiting facts
  /// and dismissals — and the [backup], which may hold them too.
  MemoryBook forget(Iterable<String> keys) {
    final keySet = keys.toSet();
    bool drop(String key, Object? _) => keySet.contains(key);
    final before = {...?undo?.before}..removeWhere(drop);
    return MemoryBook(
      notes: {...notes}..removeWhere(drop),
      learned: {...learned}..removeWhere(drop),
      suggestions: {...suggestions}..removeWhere(drop),
      dismissed: {...dismissed}..removeWhere(drop),
      undo: before.isEmpty ? null : undo!._only(before),
      merged: merged,
      // It holds what was just forgotten, too.
    );
  }

  /// The facts under [keys] that no AI is told because nobody knows which
  /// rooms they were learned from.
  List<LearnedFact> unplacedFor(Iterable<String> keys) => [
    for (final f in learnedFor(keys))
      if (!f.tellable) f,
  ];

  /// This book with only what an AI may be told: without the facts and styles
  /// that are not [LearnedFact.tellable]. To read from, not to save.
  MemoryBook get tellable => _copy(
    learned: {
      for (final MapEntry(:key, :value) in learned.entries)
        key: [
          for (final f in value)
            if (f.tellable) f,
        ],
    },
  );

  /// What was learned in a room that was [replaced] by another, by its id,
  /// counted as learned in the new one too, and what is filed under the old
  /// room moved to it. This book itself when there is nothing of the kind.
  MemoryBook withRoomsReplaced(Map<String, String> replaced) {
    if (replaced.isEmpty) return this;
    var changed = false;
    List<List<String>> also(List<List<String>> sets) {
      final more = [
        for (final set in sets)
          if (set.any(replaced.containsKey))
            {for (final room in set) replaced[room] ?? room}.toList()..sort(),
      ];
      final next = _withRooms(sets, more);
      if (LearnedFact._sameRooms(next, sets)) return sets;
      changed = true;
      return next;
    }

    Map<String, T> moved<T>(Map<String, T> map, T Function(T a, T b) join) {
      final next = {...map};
      for (final MapEntry(key: old, value: room) in replaced.entries) {
        for (final prefix in const ['room:', 'dm:']) {
          final was = next.remove('$prefix$old');
          if (was == null) continue;
          changed = true;
          final now = next['$prefix$room'];
          next['$prefix$room'] = now == null ? was : join(was, now);
        }
      }
      return next;
    }

    List<String> joined(List<String> a, List<String> b) =>
        List.unmodifiable({...a, ...b});
    final facts = {
      for (final MapEntry(:key, :value) in learned.entries)
        key: List<LearnedFact>.unmodifiable([
          for (final f in value)
            f.copyWith(from: also(f.from), over: also(f.over)),
        ]),
    };
    final next = _copy(
      notes: moved(notes, (a, b) => a == b ? a : '$a\n\n$b'),
      learned: moved(facts, (a, b) => List.unmodifiable([...a, ...b])),
      suggestions: moved(suggestions, joined),
      dismissed: moved(dismissed, joined),
    );
    return changed ? next : this;
  }

  /// This book as another device sent it, with the rooms [here] still knows.
  ///
  /// An app from before rooms were kept drops them from every fact when it
  /// saves the memory: nothing would be used any more, and what something else
  /// had taken the place of would be back beside it. Such an app also saves
  /// over the last update made [here] when it did not know of it yet; that is
  /// made again. It drops the mark of a pin the same way
  /// ([LearnedFact.confirmed]). This book itself when nothing is missing.
  MemoryBook withRoomsOf(MemoryBook here) {
    var changed = false;
    final last = undo;
    final made = here.undo;
    final missed = made != null && last != null && last.at.isBefore(made.at)
        ? made
        : null;
    List<LearnedFact> filled(List<LearnedFact> facts, List<LearnedFact> known) {
      final left = [
        for (final f in known)
          if (f.over.isEmpty) f,
        for (final f in known)
          if (f.over.isNotEmpty) f,
      ];
      return List.unmodifiable([
        for (final f in facts)
          if (!f.unplaced)
            f
          else
            () {
              final i = left.indexWhere((k) => _says(k, f));
              if (i < 0) return f;
              final k = left.removeAt(i);
              final confirmed = f.byUser || (f.pinned && k.byUser);
              if (k.from.isEmpty &&
                  k.over.isEmpty &&
                  confirmed == f.confirmed) {
                return f;
              }
              changed = true;
              return f.copyWith(
                confirmed: confirmed,
                from: k.from,
                over: f.over.isEmpty ? k.over : f.over,
              );
            }(),
      ]);
    }

    Map<String, List<LearnedFact>> all(Map<String, List<LearnedFact>> map) => {
      for (final MapEntry(:key, :value) in map.entries)
        key: filled(value, [
          ...?here.learned[key],
          // What the last update replaced, for undoing it there.
          for (final f in here.undo?.before[key] ?? const <LearnedFact>[])
            if (!(here.learned[key] ?? const []).any((k) => _says(k, f))) f,
        ]),
    };

    final facts = all(learned);
    for (final MapEntry(:key, value: was)
        in missed?.before.entries ??
            const <MapEntry<String, List<LearnedFact>>>[]) {
      final now = here.learned[key] ?? const <LearnedFact>[];
      final got = facts[key] ?? const <LearnedFact>[];
      bool among(List<LearnedFact> facts, LearnedFact f) =>
          facts.any((k) => _says(k, f));
      final no = {for (final d in dismissed[key] ?? const []) factKey(d)};
      final again = [
        for (final f in got)
          if (f.pinned || !among(was, f) || among(now, f)) f,
        for (final f in now)
          if (!among(was, f) && !among(got, f) && !no.contains(factKey(f.text)))
            f,
      ];
      if (listEquals(again, got)) continue;
      changed = true;
      facts[key] = List.unmodifiable(again);
    }
    facts.removeWhere((_, v) => v.isEmpty);
    final next = _copy(
      learned: facts,
      undo: last == null
          ? null
          : MemoryUndo(
              at: last.at,
              before: all(last.before),
              added: last.added,
            ),
    );
    return changed ? next : this;
  }

  static bool _says(LearnedFact a, LearnedFact b) =>
      a.style == b.style && factKey(a.text) == factKey(b.text);

  /// Two versions of the stored memory put together, when it changed on two
  /// devices at once: what either added is kept, and what either rewrote,
  /// dropped or deleted since [base] stays gone. Where both changed the same
  /// note, [mine] is kept — [theirs] on the first contact, when there is no
  /// [base]. Null when nothing is left.
  static String? merge({String? base, String? mine, String? theirs}) {
    final was = MemoryBook.decode(base);
    final a = MemoryBook.decode(mine).withRoomsOf(was);
    final b = MemoryBook.decode(theirs).withRoomsOf(a).withRoomsOf(was);
    // An empty book is never stored: one that reads as empty is unreadable,
    // which is not the same as everything forgotten.
    if (theirs != null && b.isEmpty) return mine;
    if (mine != null && a.isEmpty) return theirs;

    // One entry of each kind: gone if one side took it out, else whichever
    // side changed it.
    T? pick<T>(T? was, T? mine, T? theirs, bool Function(T a, T b) same) {
      if (was != null && (mine == null || theirs == null)) return null;
      if (mine == null || theirs == null) return mine ?? theirs;
      return was != null && same(mine, was) ? theirs : mine;
    }

    List<LearnedFact> facts(
      List<LearnedFact> was,
      List<LearnedFact> mine,
      List<LearnedFact> theirs,
    ) {
      final left = [...theirs];
      final before = [...was];
      LearnedFact? take(List<LearnedFact> from, LearnedFact like) {
        var i = from.indexWhere(
          (f) => _says(f, like) && f.over.isEmpty == like.over.isEmpty,
        );
        if (i < 0) i = from.indexWhere((f) => _says(f, like));
        return i < 0 ? null : from.removeAt(i);
      }

      bool same(LearnedFact a, LearnedFact b) => a == b;
      return [
        for (final f in mine)
          if ((take(left, f), take(before, f)) case (final other, final old))
            if (pick(old, f, other, same) case final kept?)
              other == null
                  ? kept
                  : kept.copyWith(
                      confirmed: kept.pinned && (f.byUser || other.byUser),
                      from: _withRooms(f.from, other.from),
                      over: _withRooms(f.over, other.over),
                    ),
        for (final f in left)
          if (take(before, f) == null) f,
      ]..sort((a, b) => a.at.compareTo(b.at));
    }

    List<String> texts(
      List<String>? was,
      List<String>? mine,
      List<String>? b,
    ) => [
      for (final t in {...?mine, ...?b})
        if (was == null ||
            !was.contains(t) ||
            ((mine?.contains(t) ?? false) && (b?.contains(t) ?? false)))
          t,
    ];

    Map<String, T> each<T>(
      Map<String, T> was,
      Map<String, T> mine,
      Map<String, T> theirs,
      T? Function(T? was, T? mine, T? theirs) one,
    ) => {
      for (final key in {...mine.keys, ...theirs.keys})
        key: ?one(was[key], mine[key], theirs[key]),
    };

    final merged = MemoryBook(
      notes: each(was.notes, a.notes, b.notes, (w, m, t) {
        if (w == null) return t ?? m;
        return m == w ? t : m ?? (t == w ? null : t);
      }),
      learned: each(was.learned, a.learned, b.learned, (w, m, t) {
        final kept = facts(w ?? const [], m ?? const [], t ?? const []);
        return kept.isEmpty ? null : kept;
      }),
      suggestions: each(was.suggestions, a.suggestions, b.suggestions, (
        w,
        m,
        t,
      ) {
        final kept = texts(w, m, t);
        return kept.isEmpty ? null : kept;
      }),
      dismissed: each(was.dismissed, a.dismissed, b.dismissed, (w, m, t) {
        final kept = texts(w, m, t);
        return kept.isEmpty ? null : kept;
      }),
      // Undoing one side's update would take the other's with it.
      merged: a.merged || b.merged,
      backup: a.backup ?? b.backup,
    );
    return merged.isEmpty ? null : merged.encode();
  }

  /// [other]'s notes and learned facts added under the keys this book has
  /// none for — the restore rule every table in a backup follows: what is
  /// here wins.
  MemoryBook mergedWith(MemoryBook other) => _copy(
    notes: {...other.notes, ...notes},
    learned: {...other.learned, ...learned},
  );

  /// What a backup carries, which has one text per key: the notes, and all
  /// learned facts as one entry under [kArchivedFactsKey], read back by
  /// [MemoryBook.fromArchive]. Not as part of the notes: those are the user's
  /// words, used in every chat of that person, and a fact is only used where
  /// it was learned.
  Map<String, String> get toArchive => {
    ...notes,
    if (learned.isNotEmpty) kArchivedFactsKey: jsonEncode(_factsJson(learned)),
  };

  /// The book [toArchive] wrote. An older archive holds the learned facts as
  /// a list at the end of each note. They come back as facts nobody knows the
  /// chat of, see [_splitOldNote]: as notes they would pass for the user's
  /// words, which are used in every chat.
  factory MemoryBook.fromArchive(Map<String, String> archived) {
    final notes = {...archived}..remove(kArchivedFactsKey);
    if (archived[kArchivedFactsKey] case final kept?) {
      Object? facts;
      try {
        facts = jsonDecode(kept);
      } on FormatException {
        // Unreadable: the notes are still worth restoring.
      }
      return MemoryBook(notes: notes, learned: _factsFromJson(facts));
    }
    final split = {
      for (final MapEntry(:key, :value) in notes.entries)
        key: _splitOldNote(value),
    };
    return MemoryBook(
      notes: {
        for (final MapEntry(:key, value: (:note, facts: _)) in split.entries)
          if (note.isNotEmpty) key: note,
      },
      learned: {
        for (final MapEntry(:key, value: (note: _, :facts)) in split.entries)
          if (facts.isNotEmpty) key: facts,
      },
    );
  }

  /// A note as archives before [kArchivedFactsKey] hold it, taken apart: the
  /// learned facts were its last paragraph, each a "- " line of its own.
  ///
  /// A list right below other text is the user's, and so is one with a line
  /// too long to have been learned. A list that stands alone could be either,
  /// and is taken for learned: pinning a line of one's own again is less bad
  /// than one person's words in the chat with another.
  static ({String note, List<LearnedFact> facts}) _splitOldNote(String text) {
    final at = text.lastIndexOf('\n\n');
    final lines = text.substring(at < 0 ? 0 : at + 2).trimRight().split('\n');
    if (!lines.every(
      (l) => RegExp(r'^- \S').hasMatch(l) && l.length <= kStyleMaxChars + 2,
    )) {
      return (note: text, facts: const []);
    }
    return (
      note: at < 0 ? '' : text.substring(0, at).trimRight(),
      facts: [
        for (final line in lines)
          LearnedFact(
            line.substring(2).trim(),
            at: kLearnedSometime,
            style: line.length > kPersonFactMaxChars + 2,
            checked: true,
          ),
      ],
    );
  }

  bool get isEmpty =>
      notes.isEmpty &&
      learned.isEmpty &&
      suggestions.isEmpty &&
      dismissed.isEmpty;

  /// [fact] under [keys] changed to [text] by the user, and pinned: the model
  /// never changes or drops it again. An empty [text] deletes it.
  MemoryBook editLearned(
    Iterable<String> keys,
    LearnedFact fact,
    String text, {
    required DateTime now,
  }) {
    final words = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (words.isEmpty) return deleteLearned(keys, fact);
    if (words == fact.text) return pinLearned(keys, fact, pinned: true);
    final keyList = keys.toList();
    return _copy(
      learned: _setAllFacts(learned, keyList, [
        for (final f in _all(keyList))
          if (_same(f, fact))
            LearnedFact(
              words,
              at: now,
              pinned: true,
              confirmed: true,
              edited: true,
              style: f.style,
              from: f.from,
              until: f.until,
              after: f.after,
              past: f.past,
              checked: true,
            )
          else
            f,
      ]),
    );
  }

  /// [fact] pinned — kept as it is whatever the model learns, and used in
  /// every chat with that person ([LearnedFact.byUser]) — or let go.
  MemoryBook pinLearned(
    Iterable<String> keys,
    LearnedFact fact, {
    required bool pinned,
  }) {
    final keyList = keys.toList();
    return _copy(
      learned: _setAllFacts(learned, keyList, [
        for (final f in _all(keyList))
          _same(f, fact) ? f.copyWith(pinned: pinned, confirmed: pinned) : f,
      ]),
    );
  }

  /// [fact] gone from [keys], and remembered as unwanted so it is not learned
  /// straight back.
  MemoryBook deleteLearned(Iterable<String> keys, LearnedFact fact) {
    final keyList = keys.toList();
    return _copy(
      learned: _setAllFacts(learned, keyList, [
        for (final f in _all(keyList))
          if (factKey(f.text) != factKey(fact.text)) f,
      ]),
      dismissed: _withDismissed(dismissed, keyList, [fact.text]),
    );
  }

  /// [update] applied to the learned facts of the chat filed under [chatKeys]
  /// and of its [people], as the automatic update it is: the user's notes and
  /// every pinned fact left as they are, what the update replaced kept for
  /// [undoAutomatic].
  ///
  /// [numbered] is what the ids in [update] point at, as [numberedFacts] gave
  /// them to the prompt. A new fact is filed under the person it is
  /// [MemoryAddition.about] when that names one of [people], else under the
  /// chat; it is left out when the note there already says it, the user once
  /// deleted it, or a learned fact says it already — and when it says more
  /// than a learned one, it takes that one's place. Each layer then keeps its
  /// newest [kChatLearnedLimit] or [kPersonLearnedLimit] facts, pinned ones
  /// always.
  ///
  /// A style in [MemoryUpdate.styles] replaces the layer's style profile —
  /// "me" the one under [ownStyleKeys] (the chat's rooms; [chatKeys] when not
  /// given), "default" the user's usual one under [kOwnStyleKey], a name that
  /// person's — unless it is pinned, or the user once deleted that very
  /// text. A style profile is never numbered, dropped or cut by the limits:
  /// there is one per layer.
  ///
  /// A fact the model marks temporary is kept until the day it gives, see
  /// [factExpiry], and one already over when it is learned — the
  /// conversation was about last week — goes in as what it became, or not
  /// at all; see [LearnedFact.expiredAt].
  ///
  /// [rooms] are the ones the chat is made of, and [read] those of them the
  /// conversation was in: every fact and style keeps the rooms it was learned
  /// from ([LearnedFact.from]). Only what was learned from this chat's rooms
  /// is rewritten, dropped or taken as known by the update. Something learned
  /// before a second room was read with it stays, for the day the two are
  /// taken apart ([LearnedFact.over]). Without [rooms], nothing is known
  /// about where the facts come from.
  ///
  /// The model also writes from what it was shown of the memory, so where that
  /// came from counts as read too, see [_shownRooms].
  ///
  /// A fact nobody knows the rooms of ([LearnedFact.unplaced]) is not touched:
  /// the model was not shown it. Only one that says the same, word for word,
  /// takes its place, and it does not count towards the limits.
  ({MemoryBook book, int added, int updated, int dropped}) applyLearning(
    MemoryUpdate update, {
    required List<String> chatKeys,
    required List<MemoryPerson> people,
    required List<NumberedFact> numbered,
    required DateTime now,
    List<String>? ownStyleKeys,
    Set<String>? rooms,
    Set<String>? read,
  }) {
    final source = [
      if (rooms != null)
        {
          ...?read,
          if (read == null)
            ...rooms
          else
            ..._shownRooms(
              read,
              rooms,
              numbered: numbered,
              keys: [
                chatKeys,
                ?ownStyleKeys,
                for (final person in people) person.keys,
              ],
            ),
        }.toList()..sort(),
    ];
    // What this chat may build on, and what it sees at all.
    bool stands(LearnedFact f) =>
        rooms == null ? f.pinned || f.over.isEmpty : !f.hiddenIn(rooms);
    bool known(LearnedFact f) =>
        stands(f) && (rooms == null || f.usableIn(rooms));
    // Learned here already, wherever else it may be used by the user's pin.
    bool here(LearnedFact f) =>
        stands(f) && (rooms == null || f.learnedIn(rooms));
    bool replaceable(LearnedFact f) =>
        !f.pinned && known(f) && (rooms == null || !f.unplaced);
    // [f] rewritten with what was just read.
    List<List<String>> widened(LearnedFact f) => rooms == null
        ? f.from
        : _withRooms(const [], [
            for (final from in f.from)
              {...from, ...source.single}.toList()..sort(),
          ]);
    // [facts] with what is at [i] replaced by [by], or dropped for null. The
    // old one is kept where the new one, or this chat, does not reach.
    void replace(List<LearnedFact> facts, int i, LearnedFact? by) {
      final was = facts[i];
      final reach = by == null ? widened(was) : by.from;
      final kept =
          was.from.isEmpty ||
              reach.isEmpty ||
              was.from.every((from) => reach.any(from.toSet().containsAll))
          ? null
          : was.copyWith(over: _withRooms(was.over, reach));
      facts.replaceRange(i, i + 1, [?kept, ?by]);
    }

    // Every layer the update may touch, as lists to change in place.
    final layers = <String, ({List<String> keys, List<LearnedFact> facts})>{};
    ({List<String> keys, List<LearnedFact> facts}) layer(List<String> keys) =>
        layers.putIfAbsent(
          keys.join('\u0000'),
          () => (keys: keys, facts: _all(keys).toList()),
        );
    var added = 0;
    var updated = 0;
    var dropped = 0;
    final addedTexts = <String, List<String>>{};
    void remember(List<String> keys, String text) =>
        (addedTexts[keys.join('\u0000')] ??= []).add(text);

    for (final change in update.updates) {
      if (change.id < 1 || change.id > numbered.length) continue;
      final target = numbered[change.id - 1];
      final facts = layer(target.keys).facts;
      final i = facts.indexWhere(
        (f) =>
            !f.style &&
            replaceable(f) &&
            factKey(f.text) == factKey(target.text),
      );
      if (i < 0) continue;
      final text = _cleanFact(change.fact);
      if (text == null) continue;
      final was = facts[i];
      final timed = change.until != null;
      if (factKey(text) == factKey(was.text) && !timed) continue;
      final from = widened(was);
      final fact = timed
          ? _newFact(
              text,
              until: change.until,
              after: change.after,
              now: now,
              from: from,
            )
          : LearnedFact(
              text,
              at: now,
              until: was.until,
              after: was.after,
              past: was.past,
              checked: true,
              from: from,
            );
      if (fact == null) {
        replace(facts, i, null);
        dropped++;
        continue;
      }
      if (fact == was) continue;
      replace(facts, i, fact);
      remember(target.keys, text);
      updated++;
    }
    for (final id in update.drops) {
      if (id < 1 || id > numbered.length) continue;
      final target = numbered[id - 1];
      final facts = layer(target.keys).facts;
      final i = facts.indexWhere(
        (f) =>
            !f.style &&
            replaceable(f) &&
            factKey(f.text) == factKey(target.text),
      );
      if (i < 0) continue;
      replace(facts, i, null);
      dropped++;
    }
    for (final addition in update.adds) {
      final cleaned = _cleanFact(addition.fact);
      if (cleaned == null) continue;
      final fact = _newFact(
        cleaned,
        until: addition.until,
        after: addition.after,
        now: now,
        from: source,
      );
      // Over already, and nothing worth keeping about it.
      if (fact == null) continue;
      final text = fact.text;
      final person = _personNamed(people, addition.about);
      final keys = person?.keys ?? chatKeys;
      if (keys.isEmpty) continue;
      final key = factKey(text);
      if (_dismissedFor(keys).any((d) => factKey(d) == key)) continue;
      if (_noteSays(noteFor(keys), text)) continue;
      // Said in the chat's memory already counts for a person's fact too.
      if (person != null && _noteSays(noteFor(chatKeys), text)) continue;
      final facts = layer(keys).facts;
      if (facts.any(
        (f) => !f.style && here(f) && factKey(f.text).contains(key),
      )) {
        continue;
      }
      // Learned in another chat, and now here too.
      if (_alsoFrom(facts, fact)) {
        updated++;
        continue;
      }
      // More than an unpinned fact said: it takes that one's place.
      final i = facts.indexWhere(
        (f) => !f.style && replaceable(f) && key.contains(factKey(f.text)),
      );
      if (i >= 0) {
        replace(facts, i, fact);
        updated++;
      } else {
        facts.add(fact);
        added++;
      }
      remember(keys, text);
    }
    for (final MapEntry(key: who, value: raw) in update.styles.entries) {
      final text = cleanStyle(raw);
      if (text == null) continue;
      final List<String> keys = switch (who.trim().toLowerCase()) {
        'me' => ownStyleKeys ?? chatKeys,
        'default' => const [kOwnStyleKey],
        _ => _personNamed(people, who)?.keys ?? const [],
      };
      if (keys.isEmpty) continue;
      final key = factKey(text);
      if (_dismissedFor(keys).any((d) => factKey(d) == key)) continue;
      final facts = layer(keys).facts;
      if (facts.any(
        (f) => f.style && known(f) && (f.pinned || factKey(f.text) == key),
      )) {
        continue;
      }
      final style = LearnedFact(text, at: now, style: true, from: source);
      if (_alsoFrom(facts, style)) {
        updated++;
        continue;
      }
      // Another chat's stays beside this one's.
      final i = facts.indexWhere((f) => f.style && replaceable(f));
      if (i >= 0) {
        replace(
          facts,
          i,
          // The model wrote it on from the one before.
          rooms == null ? style : style.copyWith(from: widened(facts[i])),
        );
        updated++;
      } else {
        facts.add(style);
        added++;
      }
      remember(keys, text);
    }
    if (added + updated + dropped == 0) {
      return (book: this, added: 0, updated: 0, dropped: 0);
    }

    var next = learned;
    final before = <String, List<LearnedFact>>{};
    final addedByKey = <String, List<String>>{};
    for (final MapEntry(key: id, value: (:keys, :facts)) in layers.entries) {
      for (final key in keys) {
        before[key] = learned[key] ?? const [];
        if (addedTexts[id] case final texts?) addedByKey[key] = texts;
      }
      final limit = id == chatKeys.join('\u0000')
          ? kChatLearnedLimit
          : kPersonLearnedLimit;
      next = _setAllFacts(
        next,
        keys,
        _keepNewest(facts, limit, keepUnplaced: rooms != null),
      );
    }
    return (
      book: _copy(
        learned: next,
        undo: MemoryUndo(at: now, before: before, added: addedByKey),
      ),
      added: added,
      updated: updated,
      dropped: dropped,
    );
  }

  /// The rooms among [rooms] that the model could write from without having
  /// [read] them: those of the facts it was shown — the [numbered] ones, and
  /// the pinned ones and the styles under [keys]. Of several times a fact was
  /// learned, the one that asks for the fewest more. All of them for one that
  /// does not say, and for the user's note, which may be about any of them.
  Set<String> _shownRooms(
    Set<String> read,
    Set<String> rooms, {
    required List<NumberedFact> numbered,
    required List<List<String>> keys,
  }) {
    if (read.containsAll(rooms)) return const {};
    final shown = <LearnedFact?>[
      for (final n in numbered)
        _all(n.keys)
            .where((f) => !f.style && factKey(f.text) == factKey(n.text))
            .where((f) => f.usableIn(rooms))
            .firstOrNull,
      for (final k in keys) ...[
        if (noteFor(k).isNotEmpty) null,
        for (final f in learnedFor(k, rooms: rooms, only: true, pins: false))
          if (f.pinned || f.style) f,
      ],
      for (final f in learnedFor(const [kOwnStyleKey]))
        if (f.learnedIn(rooms)) f,
    ];
    final more = <String>{};
    for (final f in shown) {
      final sets = [
        for (final from in f?.from ?? const <List<String>>[])
          if (rooms.containsAll(from)) from.toSet().difference(read),
      ]..sort((a, b) => a.length.compareTo(b.length));
      if (sets.isEmpty) return rooms;
      more.addAll(sets.first);
    }
    return more;
  }

  /// [fact] noted as learned from its rooms too, where [facts] hold the same
  /// words from elsewhere. False when they do not.
  static bool _alsoFrom(List<LearnedFact> facts, LearnedFact fact) {
    if (fact.from.isEmpty) return false;
    final i = facts.indexWhere(
      (f) =>
          f.over.isEmpty &&
          f.style == fact.style &&
          factKey(f.text) == factKey(fact.text),
    );
    if (i < 0) return false;
    final was = facts[i];
    facts[i] = was.edited || was.pinned
        ? was.copyWith(from: _withRooms(was.from, fact.from))
        : was.from.isEmpty
        ? fact
        : LearnedFact(
            was.text,
            at: was.at,
            style: was.style,
            until: was.until,
            // Said in one of the two places only, it is not the other's.
            after: was.after == fact.after ? was.after : null,
            past: was.past,
            checked: was.checked,
            from: _withRooms(was.from, fact.from),
          );
    return true;
  }

  /// Every temporary fact whose day has passed at [now] gone, or turned into
  /// what it became — see [LearnedFact.expiredAt] — and how many changed.
  /// Runs on the device, with no model: what a fact becomes was asked for
  /// when it was learned.
  ({MemoryBook book, int changed}) expire(DateTime now) {
    var changed = 0;
    final next = <String, List<LearnedFact>>{};
    for (final MapEntry(:key, :value) in learned.entries) {
      final kept = <LearnedFact>[];
      for (final fact in value) {
        final aged = fact.expiredAt(now);
        if (!identical(aged, fact)) changed++;
        if (aged != null) kept.add(aged);
      }
      if (kept.isNotEmpty) next[key] = List.unmodifiable(kept);
    }
    if (changed == 0) return (book: this, changed: 0);
    return (book: _copy(learned: next), changed: changed);
  }

  /// The learned facts never sorted into lasting or temporary — learned
  /// before that was asked — that the model may sort: not pinned, not a
  /// style, and not one it may not be told ([LearnedFact.tellable]). Each
  /// once, oldest first.
  List<LearnedFact> get unchecked {
    final seen = <String>{};
    return [
      for (final facts in learned.values)
        for (final f in facts)
          if (!f.checked &&
              !f.pinned &&
              !f.style &&
              f.tellable &&
              seen.add(factKey(f.text)))
            f,
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// [sorted] — what the model said of facts [unchecked] gave it, by
  /// [factKey] — written in: a lasting fact marked as sorted, a temporary
  /// one given its day (and, once that is past, made what it became), one
  /// not worth keeping gone. Every fact in [asked] is marked sorted, answered
  /// or not, so one the model passes over is not asked about forever.
  MemoryBook classify(
    Map<String, FactClass> sorted, {
    required Iterable<LearnedFact> asked,
    required DateTime now,
  }) {
    final askedKeys = {for (final f in asked) factKey(f.text)};
    final next = <String, List<LearnedFact>>{};
    for (final MapEntry(:key, :value) in learned.entries) {
      final kept = <LearnedFact>[];
      for (final fact in value) {
        final id = factKey(fact.text);
        if (fact.checked ||
            fact.pinned ||
            fact.style ||
            !fact.tellable ||
            !askedKeys.contains(id)) {
          kept.add(fact);
          continue;
        }
        final LearnedFact? aged = switch (sorted[id]) {
          FactClass(drop: true) => null,
          FactClass(:final until?, :final after) =>
            fact
                .classified(
                  // Dated from when it was learned: "tomorrow" then.
                  until: factExpiry(until, now: fact.at),
                  after: after == null ? null : _cleanFact(after),
                )
                .expiredAt(now),
          _ => fact.classified(),
        };
        if (aged != null) kept.add(aged);
      }
      if (kept.isNotEmpty) next[key] = List.unmodifiable(kept);
    }
    return _copy(learned: next);
  }

  /// What was kept about the direct chat under [chatKeys] — its rooms —
  /// moved into the memory of the person it is with, under [personKeys], so
  /// that there is one: the notes joined, lines the person's already says
  /// left out; learned facts, waiting facts and dismissals added to theirs.
  /// Only the user's style in that chat stays under [chatKeys], where it is
  /// "how you write here" beside the person's "how they write".
  ///
  /// This book itself when there is nothing to move, so it can run every
  /// time a direct chat's memory is opened or learned into.
  MemoryBook foldChatInto(List<String> chatKeys, List<String> personKeys) {
    if (chatKeys.isEmpty || personKeys.isEmpty) return this;
    final chatSet = chatKeys.toSet();
    if (personKeys.every(chatSet.contains)) return this;
    final chatNote = noteFor(chatKeys);
    final chatFacts = [
      for (final f in _all(chatKeys))
        if (!f.style) f,
    ];
    final chatWaiting = suggestionsFor(chatKeys);
    if (chatNote.isEmpty && chatFacts.isEmpty && chatWaiting.isEmpty) {
      return this;
    }

    final personNote = noteFor(personKeys);
    final extra = [
      for (final line in chatNote.split('\n'))
        if (line.trim().isEmpty ||
            RegExp(r'^\s*#{1,6}\s').hasMatch(line) ||
            !_noteSays(personNote, line))
          line,
    ].join('\n');
    final extraNote = trimPersonMemory(extra, maxChars: 1 << 20);
    final note = [
      if (personNote.isNotEmpty) personNote,
      if (extraNote.isNotEmpty) extraNote,
    ].join('\n\n');

    final personFacts = _all(personKeys);
    for (final fact in chatFacts) {
      final i = personFacts.indexWhere((f) => !f.style && _same(f, fact));
      if (i < 0) {
        personFacts.add(fact);
      } else if ((fact.pinned && !personFacts[i].pinned) ||
          (fact.byUser && !personFacts[i].byUser)) {
        personFacts[i] = fact;
      }
    }
    final chatStyles = [
      for (final f in _all(chatKeys))
        if (f.style) f,
    ];

    final waiting = <String>[...suggestionsFor(personKeys)];
    for (final s in chatWaiting) {
      if (!waiting.any((w) => factKey(w) == factKey(s))) waiting.add(s);
    }
    final no = _withDismissed(dismissed, personKeys, _dismissedFor(chatKeys));

    bool chatKey(String key, Object? _) => chatSet.contains(key);
    return MemoryBook(
      notes: {...notes, for (final key in personKeys) key: note}
        ..removeWhere((k, v) => v.isEmpty || chatKey(k, v)),
      learned: _setAllFacts(
        _setAllFacts({...learned}..removeWhere(chatKey), chatKeys, chatStyles),
        personKeys,
        personFacts,
      ),
      suggestions: _setAll(
        {...suggestions}..removeWhere(chatKey),
        personKeys,
        waiting,
      ),
      dismissed: no,
      // What it would put back is filed where it no longer is.
      undo: undoTouches(chatKeys) ? null : undo,
      merged: merged,
      backup: backup,
    );
  }

  /// Every direct chat in [chats] — its rooms' keys and its person's — moved
  /// into one memory, [foldChatInto], once: [merged] from then on, with the
  /// book as it was in [backup] when there was anything to move. A book
  /// already [merged] drops its [backup] instead: the move was saved, since
  /// this is the book read back.
  MemoryBook mergeDirectChats(
    Iterable<({List<String> chatKeys, List<String> personKeys})> chats,
  ) {
    if (merged) return backup == null ? this : _copy(backup: const {});
    var next = this;
    for (final (:chatKeys, :personKeys) in chats) {
      next = next.foldChatInto(chatKeys, personKeys);
    }
    return next._copy(
      merged: true,
      backup: identical(next, this) ? null : (toJson()..remove('backup')),
    );
  }

  /// The last automatic update taken back: the learned facts it changed as
  /// they were before, minus what the user pinned since, and what it added
  /// remembered as unwanted. This book itself when there is nothing to undo.
  MemoryBook undoAutomatic() {
    final last = undo;
    if (last == null) return this;
    final next = {...learned};
    var no = dismissed;
    for (final MapEntry(:key, value: was) in last.before.entries) {
      final since = [
        for (final f in learned[key] ?? const <LearnedFact>[])
          if (f.pinned &&
              f.at.isAfter(last.at) &&
              !was.any((w) => factKey(w.text) == factKey(f.text)))
            f,
      ];
      final restored = [...was, ...since];
      if (restored.isEmpty) {
        next.remove(key);
      } else {
        next[key] = List.unmodifiable(restored);
      }
      if (last.added[key] case final texts?) {
        no = _withDismissed(no, [key], texts);
      }
    }
    return MemoryBook(
      notes: notes,
      learned: next,
      suggestions: suggestions,
      dismissed: no,
      merged: merged,
      backup: backup,
    );
  }

  /// The learned facts of the chat under [chatKeys] and of its [people] that
  /// the model may change, numbered from 1 in the order returned — pinned ones
  /// are not among them, nor, given the chat's [rooms], what was learned
  /// anywhere else: rewritten here it would pass for this chat's. At most [maxChars] of them in all, the chat's first.
  List<NumberedFact> numberedFacts(
    List<String> chatKeys,
    List<MemoryPerson> people, {
    int maxChars = 6000,
    Set<String>? rooms,
  }) {
    final result = <NumberedFact>[];
    var used = 0;
    final chatId = chatKeys.join('\u0000');
    // In a direct chat the chat's memory is the person's: named after them.
    final direct = people.where((p) => p.keys.join('\u0000') == chatId);
    for (final (keys, about) in [
      (chatKeys, direct.firstOrNull?.name),
      for (final p in people)
        if (p.keys.join('\u0000') != chatId) (p.keys, p.name),
    ]) {
      for (final fact in learnedFor(keys, rooms: rooms, only: rooms != null)) {
        // Rewritten, it would lose that it is the user's wording.
        if (fact.pinned || fact.style) continue;
        if (rooms != null && fact.unplaced) continue;
        used += fact.text.length + 12;
        if (used > maxChars) return result;
        result.add((
          keys: keys,
          about: about,
          text: fact.text,
          until: fact.past ? null : fact.until,
        ));
      }
    }
    return result;
  }

  static bool _same(LearnedFact a, LearnedFact b) =>
      factKey(a.text) == factKey(b.text) &&
      (a.pinned || a.over.isEmpty) == (b.pinned || b.over.isEmpty);

  static MemoryPerson? _personNamed(List<MemoryPerson> people, String? name) {
    final wanted = name?.trim().toLowerCase() ?? '';
    if (wanted.isEmpty || wanted == 'chat') return null;
    return people
            .where((p) => p.name.trim().toLowerCase() == wanted)
            .firstOrNull ??
        // "Anna" for a chat titled "Anna Schmidt".
        people
            .where(
              (p) =>
                  p.name.trim().toLowerCase().split(RegExp(r'\s+')).first ==
                  wanted.split(RegExp(r'\s+')).first,
            )
            .firstOrNull;
  }

  /// A fact just learned: lasting, or temporary until the day the model gave
  /// and what it becomes then — already that when the day is past, and null
  /// when that is nothing.
  static LearnedFact? _newFact(
    String text, {
    required String? until,
    required String? after,
    required DateTime now,
    List<List<String>> from = const [],
  }) {
    final end = factExpiry(until, now: now);
    final note = after == null ? null : _cleanFact(after);
    return LearnedFact(
      text,
      at: now,
      until: end,
      after: end == null ? null : note,
      checked: true,
      from: from,
    ).expiredAt(now);
  }

  static String? _cleanFact(String raw) {
    final text = raw
        .replaceAll(RegExp(r'^\s*[-*•]\s*'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (factKey(text).isEmpty || text.length > kPersonFactMaxChars) {
      return null;
    }
    return text;
  }

  /// [facts] cut to the newest [limit], every pinned one kept, in the order
  /// they were. Those kept for when a chat is taken apart and the styles are
  /// counted for themselves, so neither pushes out a fact in use. With
  /// [keepUnplaced], those nobody knows the rooms of are neither counted nor
  /// cut: there will be no more of them, and they may be all there is.
  static List<LearnedFact> _keepNewest(
    List<LearnedFact> facts,
    int limit, {
    required bool keepUnplaced,
  }) {
    bool stays(LearnedFact f) => f.pinned || (keepUnplaced && f.unplaced);
    final keep = Set<LearnedFact>.identity();
    void newest(bool Function(LearnedFact f) which, int most) {
      final some = [
        for (final f in facts)
          if (!stays(f) && which(f)) f,
      ]..sort((a, b) => b.at.compareTo(a.at));
      keep.addAll(some.take(math.max(0, most)));
    }

    final fixed = facts.where(
      (f) => f.pinned || (f.style && f.over.isEmpty && !stays(f)),
    );
    newest((f) => !f.style && f.over.isEmpty, limit - fixed.length);
    newest((f) => !f.style && f.over.isNotEmpty, limit);
    newest((f) => f.style, kLearnedStyleLimit);
    return [
      for (final f in facts)
        if (stays(f) || keep.contains(f)) f,
    ];
  }

  static Map<String, List<LearnedFact>> _setAllFacts(
    Map<String, List<LearnedFact>> map,
    List<String> keys,
    List<LearnedFact> value,
  ) =>
      {...map, for (final key in keys) key: List.unmodifiable(value)}
        ..removeWhere((_, v) => v.isEmpty);

  static Map<String, List<String>> _withDismissed(
    Map<String, List<String>> map,
    List<String> keys,
    List<String> facts,
  ) {
    final no = [..._union(map, keys), ...facts];
    return _setAll(
      map,
      keys,
      no.length > kPersonMemoryDismissedLimit
          ? no.sublist(no.length - kPersonMemoryDismissedLimit)
          : no,
    );
  }

  static Map<String, List<String>> _setAll(
    Map<String, List<String>> map,
    List<String> keys,
    List<String> value,
  ) =>
      {...map, for (final key in keys) key: List.unmodifiable(value)}
        ..removeWhere((_, v) => v.isEmpty);

  /// A copy with what is given changed; an empty [backup] removes it.
  MemoryBook _copy({
    Map<String, String>? notes,
    Map<String, List<LearnedFact>>? learned,
    Map<String, List<String>>? suggestions,
    Map<String, List<String>>? dismissed,
    MemoryUndo? undo,
    bool? merged,
    Map<String, Object?>? backup,
  }) => MemoryBook(
    notes: notes ?? this.notes,
    learned: learned ?? this.learned,
    suggestions: suggestions ?? this.suggestions,
    dismissed: dismissed ?? this.dismissed,
    undo: undo ?? this.undo,
    merged: merged ?? this.merged,
    backup: backup == null
        ? this.backup
        : backup.isEmpty
        ? null
        : backup,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'notes': notes,
    if (learned.isNotEmpty) 'learned': _factsJson(learned),
    if (suggestions.isNotEmpty) 'suggestions': suggestions,
    if (dismissed.isNotEmpty) 'dismissed': dismissed,
    if (undo != null) 'undo': undo!.toJson(),
    if (merged) 'merged': true,
    if (backup != null) 'backup': backup,
  };

  static Map<String, Object?> _factsJson(Map<String, List<LearnedFact>> map) =>
      {
        for (final MapEntry(:key, :value) in map.entries)
          key: [for (final f in value) f.toJson()],
      };

  static Map<String, List<LearnedFact>> _factsFromJson(Object? raw) => {
    if (raw is Map)
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String && value is List)
          key: List<LearnedFact>.unmodifiable(
            value.map(LearnedFact.fromJson).whereType<LearnedFact>(),
          ),
  }..removeWhere((_, v) => v.isEmpty);

  /// Never throws: anything unreadable is dropped, the rest kept.
  static MemoryBook fromJson(Object? json) {
    if (json is! Map) return empty;
    Map<String, String> strings(Object? raw) => {
      if (raw is Map)
        for (final MapEntry(:key, :value) in raw.entries)
          if (key is String && value is String && value.trim().isNotEmpty)
            key: value,
    };
    Map<String, List<String>> lists(Object? raw) => {
      if (raw is Map)
        for (final MapEntry(:key, :value) in raw.entries)
          if (key is String && value is List)
            key: List.unmodifiable(value.whereType<String>()),
    }..removeWhere((_, v) => v.isEmpty);
    return MemoryBook(
      notes: strings(json['notes']),
      learned: _factsFromJson(json['learned']),
      suggestions: lists(json['suggestions']),
      dismissed: lists(json['dismissed']),
      undo: MemoryUndo.fromJson(json['undo']),
      merged: json['merged'] == true,
      backup: json['backup'] is Map
          ? Map<String, Object?>.from(json['backup'] as Map)
          : null,
    );
  }

  /// The blob in the keychain, or [empty] for none or for one that is not
  /// JSON.
  static MemoryBook decode(String? blob) {
    if (blob == null || blob.isEmpty) return empty;
    try {
      return fromJson(jsonDecode(blob));
    } on FormatException {
      return empty;
    }
  }

  String encode() => jsonEncode(toJson());

  @override
  String toString() =>
      'MemoryBook(${notes.length} notes, ${learned.length} learned, '
      '${suggestions.length} with suggestions)';
}

/// The entry of a backup that holds the learned facts of the whole book, see
/// [MemoryBook.toArchive]. No memory is filed under it.
const String kArchivedFactsKey = 'learned-facts';

/// When a fact was learned whose day nobody kept.
final DateTime kLearnedSometime = DateTime.fromMillisecondsSinceEpoch(0);

/// [sets] of rooms with [more] added: each once, and none that asks for more
/// rooms than another one there.
List<List<String>> _withRooms(
  List<List<String>> sets,
  Iterable<List<String>> more,
) {
  var result = [...sets];
  for (final add in more) {
    if (result.any(add.toSet().containsAll)) continue;
    result = [
      for (final set in result)
        if (!set.toSet().containsAll(add)) set,
      add,
    ];
  }
  return List.unmodifiable(result);
}

/// Whether a line of [note] says [fact] already, compared through [factKey].
bool _noteSays(String note, String fact) {
  final key = factKey(fact);
  if (key.isEmpty) return false;
  return note.split('\n').any((line) => factKey(line).contains(key));
}

/// A fact the model learned on its own, or one the user changed since.
///
/// Lasting, or temporary: a fact with an [until] — an appointment, a trip, a
/// deadline — goes at that time, see [expiredAt], leaving [after] behind
/// when the model gave one: the same thing in the past tense, kept for
/// [kPastNoteKeep] and then gone too.
@immutable
class LearnedFact {
  const LearnedFact(
    this.text, {
    required this.at,
    this.pinned = false,
    this.confirmed = false,
    this.edited = false,
    this.style = false,
    this.until,
    this.after,
    this.past = false,
    this.checked = false,
    this.from = const [],
    this.over = const [],
  });

  /// One short sentence.
  final String text;

  /// When the model learned it, or last changed it — or when the user did.
  final DateTime at;

  /// The user edited or pinned it: the model never changes or drops it.
  final bool pinned;

  /// Whether they pinned or edited it knowing that it is used in other chats
  /// too: marked since the memory page says so. A pin from before, or made in
  /// an older app, only kept the model from changing it.
  final bool confirmed;

  /// Whether the user made it theirs, wherever it was learned.
  bool get byUser => pinned && confirmed;

  /// The user wrote this version of it.
  final bool edited;

  /// A style profile — how someone writes — rather than a fact; see
  /// [MemoryBook.styleFor]. Up to [kStyleMaxChars] long.
  final bool style;

  /// When a temporary fact stops being true; null for a lasting one.
  final DateTime? until;

  /// What a temporary fact becomes once [until] has passed, in the past
  /// tense; null when it is not worth keeping then.
  final String? after;

  /// This is what a temporary fact became: its [until] is when it goes for
  /// good.
  final bool past;

  /// Whether it was sorted into lasting or temporary — every fact learned
  /// since that was asked; older ones are sorted once, see
  /// [MemoryBook.unchecked].
  final bool checked;

  /// The rooms it was learned from: every entry is one time it was learned,
  /// with the rooms that were read then. Empty for a fact from before this
  /// was kept.
  final List<List<String>> from;

  /// Where something else took its place: in a chat with all the rooms of an
  /// entry. Taken apart, the chat has this fact again.
  final List<List<String>> over;

  /// Whether a chat made of [rooms] may use it unasked: everything it was
  /// learned from is in that chat, or the user made it theirs.
  bool usableIn(Set<String> rooms) => byUser || learnedIn(rooms);

  /// Whether nobody knows which rooms it was learned from: it is from before
  /// that was kept, or went through a version that does not.
  bool get unplaced => from.isEmpty;

  /// Whether an AI may be told it at all. One nobody knows the rooms of may
  /// have been learned in a group, or in the chat with somebody else: it is
  /// kept and shown, and told to nobody until it is learned again in a known
  /// chat, or the user makes it theirs.
  bool get tellable => byUser || !unplaced;

  /// Whether all it was learned from, at one time, is among [rooms].
  bool learnedIn(Set<String> rooms) => from.any(rooms.containsAll);

  /// Whether something else took its place in a chat made of [rooms].
  bool hiddenIn(Set<String> rooms) => !pinned && over.any(rooms.containsAll);

  /// Whether it goes at some point.
  bool get temporary => until != null;

  /// This fact as it stands at [now]: itself while [until] is ahead, then
  /// [after] in its place — or nothing. Pinning does not keep it: a pin keeps
  /// it from the model, not from the calendar.
  LearnedFact? expiredAt(DateTime now) {
    final end = until;
    if (end == null || now.isBefore(end)) return this;
    final note = after;
    if (past || note == null || note.trim().isEmpty) return null;
    return LearnedFact(
      note,
      at: end,
      until: end.add(kPastNoteKeep),
      past: true,
      checked: true,
      from: from,
      over: over,
    ).expiredAt(now);
  }

  LearnedFact copyWith({
    bool? pinned,
    bool? confirmed,
    List<List<String>>? from,
    List<List<String>>? over,
  }) => LearnedFact(
    text,
    at: at,
    pinned: pinned ?? this.pinned,
    confirmed: confirmed ?? this.confirmed,
    edited: edited,
    style: style,
    until: until,
    after: after,
    past: past,
    checked: checked,
    from: from ?? this.from,
    over: over ?? this.over,
  );

  /// This fact as sorted by the model: lasting, or temporary until [until].
  LearnedFact classified({DateTime? until, String? after}) => LearnedFact(
    text,
    at: at,
    pinned: pinned,
    confirmed: confirmed,
    edited: edited,
    style: style,
    until: until,
    after: until == null ? null : after,
    checked: true,
    from: from,
    over: over,
  );

  Map<String, Object?> toJson() => {
    't': text,
    'at': at.millisecondsSinceEpoch,
    if (pinned) 'pin': true,
    if (confirmed) 'ok': true,
    if (edited) 'edit': true,
    if (style) 'style': true,
    if (until != null) 'until': until!.millisecondsSinceEpoch,
    if (after != null) 'after': after,
    if (past) 'past': true,
    if (checked) 'c': true,
    if (from.isNotEmpty) _fromKey: from,
    if (over.isNotEmpty) _overKey: over,
  };

  /// Not `from` and `over`: builds that were never released wrote rooms there
  /// that they had only worked out, and could be wrong about.
  static const String _fromKey = 'rooms';
  static const String _overKey = 'overRooms';

  static List<List<String>> _roomsFromJson(Object? raw) => [
    if (raw is List)
      for (final set in raw)
        // One that is not all there would say less than it did.
        if (set is List && set.isNotEmpty && set.every((r) => r is String))
          List<String>.unmodifiable(set),
  ];

  static LearnedFact? fromJson(Object? json) {
    if (json is! Map) return null;
    final text = json['t'];
    final at = json['at'];
    if (text is! String || text.trim().isEmpty || at is! int) return null;
    final until = json['until'];
    final after = json['after'];
    return LearnedFact(
      text,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      pinned: json['pin'] == true,
      confirmed: json['ok'] == true,
      edited: json['edit'] == true,
      style: json['style'] == true,
      until: until is int ? DateTime.fromMillisecondsSinceEpoch(until) : null,
      after: after is String && after.trim().isNotEmpty ? after : null,
      past: json['past'] == true,
      checked: json['c'] == true,
      from: _roomsFromJson(json[_fromKey]),
      over: _roomsFromJson(json[_overKey]),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LearnedFact &&
      other.text == text &&
      other.at == at &&
      other.pinned == pinned &&
      other.confirmed == confirmed &&
      other.edited == edited &&
      other.style == style &&
      other.until == until &&
      other.after == after &&
      other.past == past &&
      other.checked == checked &&
      _sameRooms(other.from, from) &&
      _sameRooms(other.over, over);

  static bool _sameRooms(List<List<String>> a, List<List<String>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!listEquals(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    text,
    at,
    pinned,
    confirmed,
    edited,
    style,
    until,
    after,
    past,
    checked,
  );

  @override
  String toString() =>
      'LearnedFact(${text.length} chars, $at'
      '${until == null ? '' : ', until $until'})';
}

/// How long a temporary fact is kept when the conversation gives no date for
/// it.
const Duration kTemporaryFactDefault = Duration(days: 7);

/// How long the past-tense note a temporary fact leaves behind is kept.
const Duration kPastNoteKeep = Duration(days: 30);

/// The furthest ahead a temporary fact is kept.
const Duration kTemporaryFactMax = Duration(days: 366);

/// When a fact the model dated [until] goes, at [now]: the midnight after
/// the day it names, or [kTemporaryFactDefault] from now for a temporary fact
/// with no date it could give ("?"). Null for a lasting fact — no [until].
DateTime? factExpiry(String? until, {required DateTime now}) {
  if (until == null) return null;
  final latest = now.add(kTemporaryFactMax);
  final m = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(until);
  if (m == null) return now.add(kTemporaryFactDefault);
  final (y, mo, d) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  final day = DateTime(y, mo, d);
  if (day.month != mo || day.day != d) return now.add(kTemporaryFactDefault);
  final end = DateTime(y, mo, d + 1);
  return end.isAfter(latest) ? latest : end;
}

/// What the last automatic update replaced, for putting it back.
@immutable
class MemoryUndo {
  const MemoryUndo({
    required this.at,
    required this.before,
    this.added = const {},
  });

  /// When the update was made.
  final DateTime at;

  /// The learned facts under every key it touched, as they were — an empty
  /// list for a key that had none.
  final Map<String, List<LearnedFact>> before;

  /// What it added or rewrote, per key: remembered as unwanted once undone,
  /// so the next update does not learn it straight back.
  final Map<String, List<String>> added;

  MemoryUndo _only(Map<String, List<LearnedFact>> before) => MemoryUndo(
    at: at,
    before: before,
    added: {...added}..removeWhere((k, _) => !before.containsKey(k)),
  );

  Map<String, Object?> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'before': {
      for (final MapEntry(:key, :value) in before.entries)
        key: [for (final f in value) f.toJson()],
    },
    'added': added,
  };

  static MemoryUndo? fromJson(Object? json) {
    if (json is! Map || json['at'] is! int || json['before'] is! Map) {
      return null;
    }
    return MemoryUndo(
      at: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
      before: {
        for (final MapEntry(:key, :value) in (json['before'] as Map).entries)
          if (key is String && value is List)
            key: List<LearnedFact>.unmodifiable(
              value.map(LearnedFact.fromJson).whereType<LearnedFact>(),
            ),
      },
      added: {
        if (json['added'] case final Map raw)
          for (final MapEntry(:key, :value) in raw.entries)
            if (key is String && value is List)
              key: List<String>.unmodifiable(value.whereType<String>()),
      },
    );
  }
}

/// A learned fact as the learning prompt numbers it: where it is filed, who it
/// is about (null for the chat), and what it says.
typedef NumberedFact = ({
  List<String> keys,
  String? about,
  String text,
  DateTime? until,
});

/// The most learned facts one chat keeps; past it the oldest go first.
const int kChatLearnedLimit = 24;

/// The same for one person, whose memory is meant to stay a few lines.
const int kPersonLearnedLimit = 10;

/// The most learned style profiles one person keeps, each from another chat.
const int kLearnedStyleLimit = 6;

/// The keys [MemoryBook] files [chat]'s own memory under: one per room the
/// chat is made of, so a merged chat finds what was written while its rooms
/// were separate chats, and each keeps it if they are split again.
List<String> chatMemoryKeys(Chat chat) => [
  for (final s in chat.sources) 'room:${s.roomId}',
];

/// The keys [MemoryBook] files the person [chat] is with under, or none for a
/// group — a group's people are found one by one, by [personKeysForSender].
///
/// [handles] are the handles of the chat's contact, every network the person
/// is merged across; their ids are the keys, because a handle id outlives the
/// contact id a merge or an unmerge mints. A direct chat with no handle — a
/// plain Matrix DM the identity graph has not met — is filed under its rooms,
/// with a prefix of its own so the person's memory is not the chat's.
List<String> personMemoryKeys({
  required Chat chat,
  required List<NetworkHandle> handles,
}) {
  if (chat.isGroup) return const [];
  if (handles.isNotEmpty) {
    return [for (final h in handles) 'handle:${h.id}'];
  }
  return [for (final s in chat.sources) 'dm:${s.roomId}'];
}

/// The keys a group member who wrote as [senderId] is filed under: their
/// contact's handles when Sennit knows the ghost, else the Matrix id itself.
///
/// [handlesOf] answers "every handle of the contact this Matrix user belongs
/// to", empty for a sender the identity graph has not met.
List<String> personKeysForSender(
  String senderId,
  List<NetworkHandle> Function(String matrixUserId) handlesOf,
) {
  final handles = handlesOf(senderId);
  if (handles.isNotEmpty) return [for (final h in handles) 'handle:${h.id}'];
  return ['user:$senderId'];
}

/// A person whose memory may go into a prompt: the name the model is told,
/// and the keys their note is filed under.
typedef MemoryPerson = ({String name, List<String> keys});

/// What the AI features are told about a conversation: the chat's own note
/// and the short notes of the people in it, most relevant first.
///
/// A direct chat has one memory, the person's, in [chat] under [about], and
/// no [people]: what used to be the chat's and what was the person's are
/// one, see [MemoryBook.foldChatInto].
@immutable
class AiMemory {
  const AiMemory({
    this.chat = '',
    this.about,
    this.people = const [],
    this.style = AiStyle.none,
    this.here,
    this.learnedHere,
  });

  /// The chat memory, untrimmed.
  final String chat;

  /// Who [chat] is about in a direct chat; null for a group.
  final String? about;

  /// `(name, note)` per person, untrimmed, in the order they matter — for a
  /// group, the most recent speaker first.
  final List<({String name, String note})> people;

  /// How the user writes here, and how the people do: for the features that
  /// write a message the user sends, see [stylePromptBlock].
  final AiStyle style;

  /// The part of it that was learned from the rooms this chat is made of now,
  /// or that the user wrote or pinned about it; see `aiMemoryFrom`.
  final AiMemory? here;

  /// As [here], without what the user pinned or edited in another chat.
  final AiMemory? learnedHere;

  /// What a reply may be written from that is suggested without the user
  /// asking for one: [here], and nothing where that is not known.
  AiMemory get ofThisChatOnly => here ?? const AiMemory();

  /// What a reply may be written from that is sent without anybody reading it
  /// first: the user's notes and [learnedHere].
  AiMemory get forAutomaticReply => learnedHere ?? const AiMemory();

  bool get isEmpty =>
      chat.trim().isEmpty &&
      people.every((p) => p.note.trim().isEmpty) &&
      style.isEmpty;

  @override
  String toString() =>
      'AiMemory(chat: ${chat.length} chars, ${people.length} people, $style)';
}

/// The most of one person's note a prompt carries, for a hosted model.
const int kPersonMemoryHostedChars = 400;

/// The same for a self-hosted one.
const int kPersonMemoryLocalChars = 160;

/// The person memory a user is nudged to stay under in the editor: a few
/// lines. Not enforced — the prompt trims to [kPersonMemoryHostedChars] — but
/// past it the "condense" action is offered.
const int kPersonMemorySoftLimit = 300;

/// The most of everything [memoryPromptBlock] sends, for a hosted model — about
/// three hundred tokens.
const int kAiMemoryHostedChars = 1200;

/// The same for a self-hosted one — about a hundred tokens. A phone-sized
/// model reads every token of the prompt before it writes one, and a long
/// note costs seconds there that it costs nothing on an API.
const int kAiMemoryLocalChars = 400;

/// How many dismissed facts are remembered per person; older ones may be
/// offered again, which after fifty refusals is a fair thing to forget.
const int kPersonMemoryDismissedLimit = 50;

/// The shape two facts are compared in: case, punctuation and a leading
/// bullet do not make "Has two kids." new beside "- has two kids".
String factKey(String fact) => fact
    .toLowerCase()
    .replaceAll(RegExp(r'^\s*[-*•]\s*'), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// What is left of [proposed] to offer: each fact once, at most
/// [kPersonMemoryMaxSuggestions] waiting in all, and none the [note] already
/// says, that is already [pending], or that the user once [dismissed].
///
/// "Already says" is a line of the note containing the fact, compared through
/// [factKey] — so "Has two kids" is not offered under a note that reads
/// "- has two kids: Mia and Ben". Crude, and the direction it errs in is
/// offering something nearly said, which costs a tap.
List<String> mergeFactSuggestions({
  required String note,
  required List<String> pending,
  required List<String> dismissed,
  required List<String> proposed,
}) {
  final noteLines = [
    for (final line in note.split('\n'))
      if (factKey(line).isNotEmpty) factKey(line),
  ];
  final known = {
    for (final f in [...pending, ...dismissed]) factKey(f),
  };
  final result = [...pending];
  for (final raw in proposed) {
    if (result.length >= kPersonMemoryMaxSuggestions) break;
    final fact = raw.trim();
    final key = factKey(fact);
    if (key.isEmpty || !known.add(key)) continue;
    if (noteLines.any((line) => line.contains(key))) continue;
    result.add(fact);
  }
  return result;
}

/// How many facts may wait for an answer per person.
const int kPersonMemoryMaxSuggestions = 8;

/// [note] made ready for a prompt: comments, headings with nothing under them
/// and runs of blank lines gone, then cut at a whole line to [maxChars].
///
/// The headings are what the editor suggests as a starting point, and a model
/// sent "## Birthday" with nothing after it reads it as something to fill in.
/// Cut from the end because the user writes what matters first, the way the
/// editor's hint lays it out; a first line longer than the whole budget is
/// cut at a word and marked.
String trimPersonMemory(String note, {required int maxChars}) {
  final text = note.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
  final lines = [for (final l in text.split('\n')) l.trimRight()];
  bool isHeading(String l) => RegExp(r'^\s*#{1,6}\s').hasMatch(l);
  final kept = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (isHeading(line)) {
      // Kept only when something that is not another heading follows before
      // the next one.
      final next = lines
          .skip(i + 1)
          .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      if (next.isEmpty || isHeading(next)) continue;
    }
    if (line.trim().isEmpty && (kept.isEmpty || kept.last.isEmpty)) continue;
    kept.add(line.trim().isEmpty ? '' : line);
  }
  while (kept.isNotEmpty && kept.last.isEmpty) {
    kept.removeLast();
  }

  final out = StringBuffer();
  for (final line in kept) {
    final extra = (out.isEmpty ? 0 : 1) + line.length;
    if (out.length + extra <= maxChars) {
      if (out.isNotEmpty) out.write('\n');
      out.write(line);
      continue;
    }
    if (out.isEmpty) {
      final cut = line.substring(0, maxChars - 1).lastIndexOf(' ');
      out.write('${line.substring(0, cut > 0 ? cut : maxChars - 1)}…');
    }
    break;
  }
  // A heading left last by the cut has nothing under it any more.
  final result = out.toString().split('\n');
  while (result.isNotEmpty &&
      (result.last.trim().isEmpty || isHeading(result.last))) {
    result.removeLast();
  }
  return result.join('\n');
}

/// The whole budget [memoryPromptBlock] has for [baseUrl] when it is given no
/// [LlmBudget] — the figures from before the window was known.
int aiMemoryBudget(String baseUrl) =>
    isHostedLlm(baseUrl) ? kAiMemoryHostedChars : kAiMemoryLocalChars;

/// The paragraph the system message of a quick message, an auto-reply or the
/// reply chips ends with, or nothing when there is nothing to send.
///
/// One wording for every feature, for the reason `calendarPromptBlock` is
/// shared, and each [feature]'s share of the memory budget — see
/// [LlmBudget.memoryCharsFor]. The people come first and get at most half of
/// [LlmBudget.memoryChars] between them, each cut to
/// [LlmBudget.personMemoryChars] — without a [budget], [aiMemoryBudget] and
/// [kPersonMemoryHostedChars] (or the local figure). In a group the list is in order of who spoke last, and
/// whoever does not fit is left out rather than everyone cut to nothing. The
/// chat memory gets what is left, which is at least the other half.
///
/// "Never quote" is there because a model handed a list of facts likes to
/// show it read them — "Happy birthday, and say hi to Mia and Ben, your two
/// kids!" — and a note is there to set the tone, not to be recited.
///
/// A [feature] that writes a message the user sends — the chips, a quick
/// message, an auto-reply — also gets [AiMemory.style] through
/// [stylePromptBlock], in a budget of its own ([LlmBudget.styleCharsFor]).
String memoryPromptBlock(
  AiMemory? memory, {
  required String baseUrl,
  LlmBudget? budget,
  AiFeature? feature,
}) {
  if (memory == null || memory.isEmpty) return '';
  final style = feature != null && writesAsUser(feature)
      ? stylePromptBlock(
          memory.style,
          maxChars:
              budget?.styleCharsFor(feature) ??
              LlmBudget.resolve(baseUrl).styleCharsFor(feature),
        )
      : '';
  return '${_notesBlock(memory, baseUrl: baseUrl, budget: budget, feature: feature)}'
      '$style';
}

String _notesBlock(
  AiMemory memory, {
  required String baseUrl,
  LlmBudget? budget,
  AiFeature? feature,
}) {
  final hosted = isHostedLlm(baseUrl);
  final chars = budget == null
      ? aiMemoryBudget(baseUrl)
      : feature == null
      ? budget.memoryChars
      : budget.memoryCharsFor(feature);
  final personCap =
      budget?.personMemoryChars ??
      (hosted ? kPersonMemoryHostedChars : kPersonMemoryLocalChars);

  final people = <String>[];
  var used = 0;
  for (final person in memory.people) {
    final note = trimPersonMemory(person.note, maxChars: personCap);
    if (note.isEmpty) continue;
    final entry = 'About ${person.name}:\n$note';
    if (used + entry.length > chars ~/ 2) {
      if (people.isEmpty) continue;
      break;
    }
    people.add(entry);
    used += entry.length + 2;
  }
  final chatHeading = memory.about == null
      ? 'About this group:\n'
      : 'About ${memory.about}:\n';
  final chat = trimPersonMemory(
    memory.chat,
    maxChars: chars - used - chatHeading.length,
  );
  if (people.isEmpty && chat.isEmpty) return '';

  return '\n\nWhat the user has noted and what was learned from their chats '
      '(private; use it for the names to call people, the tone — formal or '
      'informal, emojis or not — and what matters to them, but never for the '
      'language: that is the chat\'s; never quote it and never mention that '
      'there are notes):\n'
      '${[...people, if (chat.isNotEmpty) '$chatHeading$chat'].join('\n\n')}';
}

/// Why asking for facts got no list, passed to `onError` of
/// [requestMemoryUpdate].
enum PersonFactsError {
  /// The server answered with an error status; see [PersonFactsFailure.status].
  http,

  /// The model stopped at the budget before it wrote an answer — a thinking
  /// model still thinking.
  cutOff,

  /// The model answered, but not with the JSON it was asked for.
  unreadable,
}

/// A [PersonFactsError] as `onError` receives it.
class PersonFactsFailure implements Exception {
  const PersonFactsFailure(this.error, {this.status});

  final PersonFactsError error;

  /// The HTTP status, for [PersonFactsError.http].
  final int? status;

  @override
  String toString() =>
      'PersonFactsFailure(${error.name}${status == null ? '' : ' $status'})';
}

/// A fact the model wants added, and who it is about: a person's name, or
/// null for the chat.
@immutable
class MemoryAddition {
  const MemoryAddition(this.fact, {this.about, this.until, this.after});

  final String fact;
  final String? about;

  /// For a temporary fact, the day it stops being true as the model wrote it
  /// — "2026-11-27", or "?" when it could not say; null for a lasting one.
  /// See [factExpiry].
  final String? until;

  /// What a temporary fact becomes once over, in the past tense; null when
  /// it is not worth keeping then.
  final String? after;
}

/// A numbered fact the model wants rewritten, and when it stops being true
/// now, as for [MemoryAddition].
typedef MemoryChange = ({int id, String fact, String? until, String? after});

/// What the model wants changed in what is remembered about a chat: facts to
/// add, numbered facts to rewrite, numbered facts to drop, and style profiles
/// to write. The numbers are [MemoryBook.numberedFacts]'s, from 1.
@immutable
class MemoryUpdate {
  const MemoryUpdate({
    this.adds = const [],
    this.updates = const [],
    this.drops = const [],
    this.styles = const {},
  });

  final List<MemoryAddition> adds;
  final List<MemoryChange> updates;
  final List<int> drops;

  /// How someone writes, by who: "me" for the user in this chat, "default"
  /// for the user in general, or a person's name.
  final Map<String, String> styles;

  bool get isEmpty =>
      adds.isEmpty && updates.isEmpty && drops.isEmpty && styles.isEmpty;

  /// This update with only the [styles] [keep] allows.
  MemoryUpdate withStyles(bool Function(String who) keep) => MemoryUpdate(
    adds: adds,
    updates: updates,
    drops: drops,
    styles: {...styles}..removeWhere((who, _) => !keep(who)),
  );

  @override
  String toString() =>
      'MemoryUpdate(+${adds.length} ~${updates.length} -${drops.length}, '
      '${styles.length} styles)';
}

/// The chat completion messages that ask what to change in what is remembered
/// about the conversation [chatTitle].
///
/// Separate from [requestMemoryUpdate] so the prompt can be tested without an
/// endpoint. [fixed] is what the user wrote and pinned — the model is told it
/// so it does not repeat it, and is given no way to change it. [numbered] is
/// what was learned before, which it may rewrite or drop by number. [people]
/// are the names a fact may be filed under; anything else is the chat's.
/// [style] is how everyone writes, so far and as measured in [transcript].
/// [today] is what "tomorrow" in the newest messages is counted from; the
/// [transcript] says which day each message was sent on — see
/// `recentConversationTranscript`'s `withDays`.
///
/// Each new fact is sorted as it is learned: lasting, or temporary with the
/// day it stops being true and what it is worth knowing afterwards — see
/// [LearnedFact.expiredAt]. What only matters for minutes is not learned at
/// all.
List<Map<String, String>> memoryUpdateRequest({
  required List<String> transcript,
  required String chatTitle,
  required List<String> people,
  required DateTime today,
  String fixed = '',
  List<NumberedFact> numbered = const [],
  StyleLearning style = StyleLearning.none,
  String? template,
}) => [
  {
    'role': 'system',
    'content': template ?? AiPrompt.memoryLearning.defaultTemplate,
  },
  {
    'role': 'user',
    'content': memoryUpdatePrompt(
      transcript: const [
        '--- 2026-03-05 (Thu) ---',
        'Lea: Mia hat am 12. März Geburtstag, sie wird 5!',
        'You: krass wie schnell die zeit vergeht',
        'Lea: Ja 🙈 Hab bei der Post gekündigt, ab Montag bin ich bei der Bahn',
        'You: oh nice 👍',
        'Lea: Hoffentlich wird die Pendelei nicht zu schlimm 😅',
        'Lea: Morgen um 10 hab ich Zahnarzt, drück mir die Daumen',
        'You: wird schon passen',
        'Lea: Sitz grad im Auto, meld mich später',
      ],
      chatTitle: 'Lea',
      people: const ['Lea'],
      today: DateTime(2026, 3, 5),
      fixed: 'About Lea:\n- Meine Schwester',
      numbered: const [
        (keys: [], about: 'Lea', text: 'Arbeitet bei der Post', until: null),
        (
          keys: [],
          about: null,
          text: 'Telefonieren meist sonntags',
          until: null,
        ),
      ],
      style: const StyleLearning(
        usual: 'Schreibt kurz und locker',
        myHabits:
            'very short (about 3 words); starts lowercase; no full stop at '
            'the end; emojis sometimes (👍)',
        theirHabits: {
          'Lea':
              'short (about 9 words); starts with a capital; emojis in most '
              'messages (🙈 😅)',
        },
      ),
    ),
  },
  {
    'role': 'assistant',
    'content':
        '{"add": [{"fact": "Tochter Mia, Geburtstag am 12. März", '
        '"about": "Lea"}, {"fact": "Zahnarzttermin am 6. März um 10 Uhr", '
        '"about": "Lea", "until": "2026-03-06", "after": "War am 6. März '
        'beim Zahnarzt"}], "update": [{"id": 1, "fact": "Arbeitet ab '
        'Montag bei der Bahn"}], "drop": [], "style": {"me": "Sehr kurz, '
        'alles klein, ohne Punkt, ab und zu 👍; duzt, locker", "Lea": '
        '"Ganze Sätze mit Großschreibung, fast immer ein Emoji 🙈😅"}}',
  },
  {
    'role': 'user',
    'content': memoryUpdatePrompt(
      transcript: transcript,
      chatTitle: chatTitle,
      people: people,
      today: today,
      fixed: fixed,
      numbered: numbered,
      style: style,
    ),
  },
];

/// [day] as the prompts write it: "2026-11-26 (Thu)". In English whatever
/// the app's language, like the rest of the prompt.
String promptDay(DateTime day) {
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${promptDate(day)} (${names[day.weekday - 1]})';
}

/// The last day something that goes at [t] is true on: the day before, when
/// [t] is the midnight after it.
DateTime _dayBefore(DateTime t) => t == DateTime(t.year, t.month, t.day)
    ? DateTime(t.year, t.month, t.day - 1)
    : t;

/// [day] as YYYY-MM-DD, the shape the prompts ask dates back in.
String promptDate(DateTime day) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${day.year}-${two(day.month)}-${two(day.day)}';
}

/// The user turn of [memoryUpdateRequest].
String memoryUpdatePrompt({
  required List<String> transcript,
  required String chatTitle,
  required List<String> people,
  required DateTime today,
  String fixed = '',
  List<NumberedFact> numbered = const [],
  StyleLearning style = StyleLearning.none,
}) {
  final buffer = StringBuffer()
    ..writeln('Today is ${promptDay(today)}.')
    ..writeln()
    ..writeln('Conversation "$chatTitle" (newest message last):')
    ..writeln(transcript.join('\n'))
    ..writeln()
    ..writeln(
      'People: ${people.isEmpty ? '(only the chat)' : people.join(', ')}',
    )
    ..writeln()
    ..writeln('The user wrote (fixed):')
    ..writeln(fixed.trim().isEmpty ? '(nothing)' : fixed.trim())
    ..writeln()
    ..writeln('Learned so far:');
  if (numbered.isEmpty) buffer.writeln('(nothing)');
  for (var i = 0; i < numbered.length; i++) {
    final fact = numbered[i];
    // The last day it is true: [factExpiry] keeps it to the midnight after.
    final until = switch (fact.until) {
      final end? => ' (until ${promptDate(_dayBefore(end))})',
      null => '',
    };
    buffer.writeln('${i + 1}. [${fact.about ?? 'chat'}] ${fact.text}$until');
  }
  buffer.writeln();
  for (final line in style.promptLines()) {
    buffer.writeln(line);
  }
  buffer
    ..writeln()
    ..write('JSON:');
  return buffer.toString();
}

/// Asks the configured LLM what to change in what is remembered about a
/// conversation.
///
/// The answer is applied by `MemoryBook.applyLearning`, which keeps the
/// user's notes and pinned facts out of its reach whatever the model says.
/// Null on any failure; the caller learns which it was through [onError],
/// which gets a [PersonFactsFailure] for an answer with nothing readable in it
/// and the thrown error for a request that failed.
Future<MemoryUpdate?> requestMemoryUpdate({
  required String baseUrl,
  required String model,
  String? apiKey,
  required List<String> transcript,
  required String chatTitle,
  List<String> people = const [],
  String fixed = '',
  List<NumberedFact> numbered = const [],
  StyleLearning style = StyleLearning.none,
  DateTime? today,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
  Future<void>? cancel,
  void Function(Object error)? onError,
  String? promptTemplate,
  bool background = false,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || transcript.isEmpty) {
    return null;
  }
  final limits = budget ?? LlmBudget.resolve(base);
  final answer = await _complete(
    base: base,
    model: model,
    apiKey: apiKey,
    background: background,
    what: 'memory update',
    temperature: 0.2,
    budget: limits.forFeature(AiFeature.learnFacts),
    thinking: limits.thinking,
    answered: (content) => parseMemoryUpdate(content) != null,
    messages: memoryUpdateRequest(
      transcript: transcript,
      chatTitle: chatTitle,
      people: people,
      today: today ?? DateTime.now(),
      fixed: fixed,
      numbered: numbered,
      style: style,
      template: promptTemplate,
    ),
    timeout: timeout ?? llmResponseTimeout(base, LlmTask.personFacts),
    client: client,
    cancel: cancel,
    onError: onError,
  );
  if (answer == null) return null;
  final update = parseMemoryUpdate(answer.content ?? '');
  // Counts and the finish reason only: never what the model said.
  debugPrint(
    'weft: memory update: ${transcript.length} lines sent, '
    '${update ?? 'nothing readable'}, finish ${answer.finishReason}',
  );
  if (update == null) {
    onError?.call(
      PersonFactsFailure(
        answer.finishReason == 'length'
            ? PersonFactsError.cutOff
            : PersonFactsError.unreadable,
      ),
    );
  }
  return update;
}

/// The changes in whatever the model said: the `{"add", "update", "drop"}`
/// object the prompt asks for, through a code fence or `<think>` block — or,
/// from a model that answers in the older shape, a `{"facts": [...]}` list,
/// read as additions to the chat.
///
/// Null when there is nothing readable in it, which is not the same as an
/// empty update: "nothing changes" is three empty lists.
MemoryUpdate? parseMemoryUpdate(String content) {
  final text = _answerText(content);
  if (text == null) return null;
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start >= 0 && end > start) {
    try {
      final parsed = jsonDecode(text.substring(start, end + 1));
      if (parsed is Map &&
          (parsed['add'] is List ||
              parsed['update'] is List ||
              parsed['drop'] is List ||
              parsed['style'] is Map)) {
        return _memoryUpdateFrom(parsed);
      }
    } on FormatException {
      // The older shape, below.
    }
  }
  final facts = parsePersonFacts(content);
  if (facts == null) return null;
  return MemoryUpdate(adds: [for (final f in facts) MemoryAddition(f)]);
}

MemoryUpdate _memoryUpdateFrom(Map<Object?, Object?> json) {
  int? number(Object? v) => switch (v) {
    int() => v,
    String() => int.tryParse(v.trim()),
    _ => null,
  };
  final adds = <MemoryAddition>[];
  for (final entry in json['add'] is List ? json['add']! as List : const []) {
    final fact = _factText(
      entry is Map ? (Map<Object?, Object?>.of(entry)..remove('about')) : entry,
    );
    if (fact == null || fact.trim().isEmpty) continue;
    final about = entry is Map && entry['about'] is String
        ? (entry['about'] as String).trim()
        : null;
    final (:until, :after) = entry is Map
        ? _timing(entry)
        : (until: null, after: null);
    adds.add(
      MemoryAddition(
        fact.trim(),
        about: about == null || about.isEmpty || about.toLowerCase() == 'chat'
            ? null
            : about,
        until: until,
        after: after,
      ),
    );
    if (adds.length >= kPersonMemoryMaxSuggestions) break;
  }
  final updates = <MemoryChange>[];
  for (final entry
      in json['update'] is List ? json['update']! as List : const []) {
    if (entry is! Map) continue;
    final id = number(entry['id']);
    final fact = _factText(entry);
    if (id == null || fact == null || fact.trim().isEmpty) continue;
    final (:until, :after) = _timing(entry);
    updates.add((id: id, fact: fact.trim(), until: until, after: after));
  }
  final drops = [
    for (final entry in json['drop'] is List ? json['drop']! as List : const [])
      ?number(entry is Map ? entry['id'] : entry),
  ];
  final styles = <String, String>{
    if (json['style'] case final Map raw)
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String && value is String && value.trim().isNotEmpty)
          key.trim(): value.trim(),
  };
  return MemoryUpdate(
    adds: adds,
    updates: updates,
    drops: drops,
    styles: styles,
  );
}

/// What the model said of a fact learned before facts were sorted: lasting,
/// temporary until a day — with what it becomes then — or not worth keeping.
/// See [MemoryBook.classify].
@immutable
class FactClass {
  const FactClass.lasting() : drop = false, until = null, after = null;
  const FactClass.temporary(String this.until, {this.after}) : drop = false;
  const FactClass.drop() : drop = true, until = null, after = null;

  final bool drop;

  /// As [MemoryAddition.until].
  final String? until;

  /// As [MemoryAddition.after].
  final String? after;

  @override
  String toString() => drop
      ? 'FactClass.drop'
      : until == null
      ? 'FactClass.lasting'
      : 'FactClass.temporary';
}

/// The most facts sorted in one request: a page a small model reads in
/// seconds.
const int kClassifyBatch = 20;

/// The chat completion messages that ask which of [facts] are lasting and
/// which temporary — the one pass over what was learned before facts were
/// sorted as they are learned. Each fact goes with the day it was learned,
/// which is what its "tomorrow" means.
List<Map<String, String>> factClassRequest({
  required List<LearnedFact> facts,
  required DateTime today,
}) => [
  {
    'role': 'system',
    'content':
        'You sort what an assistant remembers about people into lasting and '
        'temporary. "lasting": true for months — name, family, job, home, '
        'likes, plans without a date, running jokes. "temporary": true only '
        'until a day — an appointment, a trip, an illness, a deadline, a '
        'visit; give "until", the last day it is true as YYYY-MM-DD counted '
        'from the day the fact was learned, or "?" when there is no telling, '
        'and "after", one short past-tense sentence with the date worth '
        'knowing once it is over, in the language of the fact, or leave it '
        'out when nothing is. "drop": only mattered for minutes or hours — in '
        'the car, eating, on the way. Output ONLY a JSON object {"facts": '
        '[{"id": number, "kind": "lasting" | "temporary" | "drop", "until": '
        '..., "after": ...}]}.',
  },
  {
    'role': 'user',
    'content': factClassPrompt(
      facts: [
        LearnedFact('Arbeitet bei der Bahn', at: DateTime(2026, 3, 2)),
        LearnedFact('Hat morgen Zahnarzt', at: DateTime(2026, 3, 2)),
        LearnedFact('Sitzt gerade im Auto', at: DateTime(2026, 3, 4)),
      ],
      today: DateTime(2026, 3, 5),
    ),
  },
  {
    'role': 'assistant',
    'content':
        '{"facts": [{"id": 1, "kind": "lasting"}, {"id": 2, "kind": '
        '"temporary", "until": "2026-03-03", "after": "War am 3. März beim '
        'Zahnarzt"}, {"id": 3, "kind": "drop"}]}',
  },
  {'role': 'user', 'content': factClassPrompt(facts: facts, today: today)},
];

/// The user turn of [factClassRequest].
String factClassPrompt({
  required List<LearnedFact> facts,
  required DateTime today,
}) {
  final buffer = StringBuffer()
    ..writeln('Today is ${promptDay(today)}.')
    ..writeln()
    ..writeln('Facts (learned on):');
  for (var i = 0; i < facts.length; i++) {
    buffer.writeln('${i + 1}. [${promptDate(facts[i].at)}] ${facts[i].text}');
  }
  buffer
    ..writeln()
    ..write('JSON:');
  return buffer.toString();
}

/// What [content] says of each numbered fact, by number from 1: the
/// `{"facts": [...]}` [factClassRequest] asks for, or a bare list. Null when
/// nothing in it can be read.
Map<int, FactClass>? parseFactClasses(String content) {
  final text = _answerText(content);
  if (text == null) return null;
  Object? within(String open, String close) {
    final start = text.indexOf(open);
    final end = text.lastIndexOf(close);
    if (start < 0 || end <= start) return null;
    try {
      return jsonDecode(text.substring(start, end + 1));
    } on FormatException {
      return null;
    }
  }

  final list = switch (within('{', '}')) {
    {'facts': final List list} => list,
    _ => switch (within('[', ']')) {
      final List list => list,
      _ => null,
    },
  };
  if (list == null) return null;
  final result = <int, FactClass>{};
  for (final entry in list) {
    if (entry is! Map) continue;
    final id = switch (entry['id']) {
      final int v => v,
      final String v => int.tryParse(v.trim()),
      _ => null,
    };
    if (id == null) continue;
    final kind = entry['kind'];
    if (kind is String && kind.trim().toLowerCase() == 'drop') {
      result[id] = const FactClass.drop();
      continue;
    }
    final (:until, :after) = _timing(entry);
    result[id] = until == null
        ? const FactClass.lasting()
        : FactClass.temporary(until, after: after);
  }
  return result;
}

/// Asks the configured LLM which of [facts] — at most [kClassifyBatch] —
/// are lasting and which temporary. What it says is keyed by [factKey] of
/// the fact it is about; null on any failure, which [onError] hears about as
/// [requestMemoryUpdate]'s does.
Future<Map<String, FactClass>?> requestFactClasses({
  required String baseUrl,
  required String model,
  String? apiKey,
  required List<LearnedFact> facts,
  required DateTime today,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
  Future<void>? cancel,
  void Function(Object error)? onError,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || facts.isEmpty) return null;
  final answer = await _complete(
    base: base,
    model: model,
    apiKey: apiKey,
    what: 'sort facts',
    temperature: 0.1,
    budget: (budget ?? LlmBudget.resolve(base)).forFeature(
      AiFeature.learnFacts,
    ),
    thinking: (budget ?? LlmBudget.resolve(base)).thinking,
    answered: (content) => parseFactClasses(content) != null,
    messages: factClassRequest(facts: facts, today: today),
    timeout: timeout ?? llmResponseTimeout(base, LlmTask.personFacts),
    client: client,
    cancel: cancel,
    onError: onError,
  );
  if (answer == null) return null;
  final sorted = parseFactClasses(answer.content ?? '');
  debugPrint(
    'weft: sort facts: ${facts.length} sent, '
    '${sorted?.length ?? 'nothing readable'}, finish ${answer.finishReason}',
  );
  if (sorted == null) {
    onError?.call(
      PersonFactsFailure(
        answer.finishReason == 'length'
            ? PersonFactsError.cutOff
            : PersonFactsError.unreadable,
      ),
    );
    return null;
  }
  return {
    for (final MapEntry(key: id, value: sort) in sorted.entries)
      if (id >= 1 && id <= facts.length) factKey(facts[id - 1].text): sort,
  };
}

/// Whether an entry of the answer is temporary, and what it becomes: its
/// "until" as written, or "?" for one marked temporary without a date — and
/// its "after". Both null for a lasting fact.
///
/// A small model writes `"until": null`, `"never"` or `"kind": "lasting"` for
/// a lasting fact as often as it leaves "until" out, so those are lasting too.
({String? until, String? after}) _timing(Map<Object?, Object?> entry) {
  final raw = entry['until'];
  final kind = entry['kind'];
  var until = raw is String ? raw.trim() : null;
  if (until != null &&
      (until.isEmpty ||
          const {
            'null',
            'none',
            'never',
            'lasting',
          }.contains(until.toLowerCase()))) {
    until = null;
  }
  if (until == null &&
      (entry['temporary'] == true ||
          (kind is String && kind.trim().toLowerCase() == 'temporary'))) {
    until = '?';
  }
  if (kind is String && kind.trim().toLowerCase() == 'lasting') until = null;
  final after = entry['after'];
  return (
    until: until,
    after: until != null && after is String && after.trim().isNotEmpty
        ? after.trim()
        : null,
  );
}

/// What a model said with its reasoning and a code fence taken off, or null
/// for reasoning that never ended.
String? _answerText(String content) {
  var text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  if (RegExp(r'^<think>', caseSensitive: false).hasMatch(text)) return null;
  // A chat template that opens the <think> itself leaves only the closing tag
  // in the answer, after reasoning that may quote a list of its own.
  final close = text.toLowerCase().lastIndexOf('</think>');
  if (close >= 0) text = text.substring(close + '</think>'.length).trim();
  final fence = RegExp(r'```[\w-]*\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();
  return text;
}

/// The chat completion messages that ask for [note] about [name] cut down to
/// a few lines.
List<Map<String, String>> condenseRequest({
  required String name,
  required String note,
  String? template,
}) => [
  {
    'role': 'system',
    'content': template ?? AiPrompt.noteSummary.defaultTemplate,
  },
  {'role': 'user', 'content': 'Notes about $name:\n${note.trim()}\n\nJSON:'},
];

/// Asks the configured LLM for a short version of the person memory [note].
///
/// Like a proposed fact, the answer is only offered: the editor shows it and
/// the user replaces the note with it, or does not. Null on any failure, or
/// for an answer with nothing in it.
Future<String?> condensePersonMemory({
  required String baseUrl,
  required String model,
  String? apiKey,
  required String name,
  required String note,
  LlmBudget? budget,
  LlmClient? client,
  Duration? timeout,
  Future<void>? cancel,
  void Function(Object error)? onError,
  String? promptTemplate,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.isEmpty || model.trim().isEmpty || note.trim().isEmpty) return null;
  final answer = await _complete(
    base: base,
    model: model,
    apiKey: apiKey,
    what: 'condense',
    temperature: 0.2,
    budget: (budget ?? LlmBudget.resolve(base)).forFeature(AiFeature.condense),
    thinking: (budget ?? LlmBudget.resolve(base)).thinking,
    answered: (content) => parseCondensed(content) != null,
    messages: condenseRequest(name: name, note: note, template: promptTemplate),
    timeout: timeout ?? llmResponseTimeout(base, LlmTask.personFacts),
    client: client,
    cancel: cancel,
    onError: onError,
  );
  final content = answer?.content;
  return content == null ? null : parseCondensed(content);
}

/// The short version in whatever the model said: the `{"memory": "…"}` the
/// prompt asks for, or plain text through a code fence. Null for nothing, or
/// for reasoning that never ended.
String? parseCondensed(String content) {
  var text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  if (RegExp(r'^<think>', caseSensitive: false).hasMatch(text)) return null;
  final fence = RegExp(r'```(?:\w+)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start >= 0 && end > start) {
    try {
      final parsed = jsonDecode(text.substring(start, end + 1));
      if (parsed is Map && parsed['memory'] is String) {
        text = parsed['memory'] as String;
      }
    } on FormatException {
      // Plain text, then.
    }
  }
  text = text.trim();
  if (text.isEmpty || !RegExp(r'\p{L}', unicode: true).hasMatch(text)) {
    return null;
  }
  return trimPersonMemory(text, maxChars: kPersonMemoryHostedChars);
}

/// One completion: its text, null when the model gave none, and why it
/// stopped. Null for a request that failed. Cut off before [answered] accepts
/// what it wrote, the model is asked once more with [budget]'s retry room.
/// Logs the status and the error type only: what was said, and what the user
/// wrote about anyone, stay out of the log.
Future<({String? content, String? finishReason})?> _complete({
  required String base,
  required String model,
  String? apiKey,
  required String what,
  required double temperature,
  required FeatureBudget budget,
  required bool thinking,
  required bool Function(String content) answered,
  required List<Map<String, String>> messages,
  required Duration timeout,
  LlmClient? client,
  Future<void>? cancel,
  void Function(Object error)? onError,
  bool background = false,
}) async {
  final url = Uri.parse('$base/chat/completions');
  final owned = client == null;
  final llm = client ?? openLlmClient();
  try {
    final answer = await llm.complete(
      LlmRequest(
        url: url,
        headers: {
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
          // The background pass: Sennit AI never spends free requests on it.
          if (background) kSennitAiPurposeHeader: kSennitAiBackground,
        },
        body: {
          'model': model,
          'temperature': temperature,
          'messages': messages,
        },
        maxTokens: budget.maxTokens,
        retryMaxTokens: budget.retryMaxTokens,
        answered: answered,
        optional: budgetThinkingOptions(base, thinking: thinking),
        timeout: timeout,
        cancel: cancel,
        what: what,
      ),
    );
    if (!answer.ok) {
      debugPrint('weft: $what: $url answered ${answer.status}');
      onError?.call(
        PersonFactsFailure(PersonFactsError.http, status: answer.status),
      );
      return null;
    }
    return (content: answer.content, finishReason: answer.finishReason);
  } on Object catch (error) {
    debugPrint('weft: $what against $url failed: ${error.runtimeType}');
    onError?.call(error);
    return null;
  } finally {
    if (owned) llm.close();
  }
}

/// The facts in whatever the model said: the `{"facts": [...]}` the prompt
/// asks for, or a bare list, through a code fence or `<think>` block. JSON or
/// nothing, for the reason `parseSmartReplies` gives — a model's analysis
/// turned into "facts" would be worse than none.
///
/// Null when there is no list in it at all, which is not the same answer as
/// an empty one: "nothing worth keeping" is `[]`, and reasoning that never
/// ended, or prose, is null. Facts written as objects — `{"person": "Tom",
/// "fact": "Runs"}` — are read too; a small model adds the shape it likes.
List<String>? parsePersonFacts(String content) {
  final text = _answerText(content);
  if (text == null) return null;

  List<Object?>? raw;
  final objStart = text.indexOf('{');
  final objEnd = text.lastIndexOf('}');
  if (objStart >= 0 && objEnd > objStart) {
    try {
      final parsed = jsonDecode(text.substring(objStart, objEnd + 1));
      if (parsed is Map && parsed['facts'] is List) {
        raw = parsed['facts'] as List;
      }
    } on FormatException {
      // Try the bare list below.
    }
  }
  if (raw == null) {
    final start = text.indexOf('[');
    final end = text.lastIndexOf(']');
    if (start >= 0 && end > start) {
      try {
        final parsed = jsonDecode(text.substring(start, end + 1));
        if (parsed is List) raw = parsed;
      } on FormatException {
        // Not JSON: no facts.
      }
    }
  }
  if (raw == null) return null;
  final seen = <String>{};
  return [
    for (final fact in raw.map(_factText).whereType<String>())
      if (fact.trim().isNotEmpty &&
          fact.trim().length <= kPersonFactMaxChars &&
          seen.add(factKey(fact)))
        fact.trim().replaceAll(RegExp(r'\s+'), ' '),
  ].take(kPersonMemoryMaxSuggestions).toList(growable: false);
}

/// One entry of the list as a sentence: a string as it is, or an object's
/// fact, after the name of whoever it is about when it says.
String? _factText(Object? entry) {
  if (entry is String) return entry;
  if (entry is! Map) return null;
  final fact = [
    'fact',
    'text',
    'content',
  ].map((k) => entry[k]).whereType<String>().firstOrNull;
  if (fact == null) return null;
  final who = [
    'person',
    'name',
    'about',
  ].map((k) => entry[k]).whereType<String>().firstOrNull?.trim();
  if (who == null || who.isEmpty || fact.trim().startsWith(who)) return fact;
  return '$who: ${fact.trim()}';
}

/// The longest fact offered; past this the model is writing a summary.
const int kPersonFactMaxChars = 160;
