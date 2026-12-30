import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../integrations/home_assistant_socket.dart';
import '../sync/todo_list_sync.dart';
import '../sync/todo_plan.dart';
import '../todo_item.dart';
import '../todo_store.dart';
import 'home_assistant_list.dart';

/// Where the connection to a Home Assistant list is kept.
///
/// The choice of list and which item belongs to which to-do are under
/// `todo.`, so they reach the user's other devices: Home Assistant's items
/// have no place for a link of Sennit's own. What this device last saw in the
/// list is under `ha_todo.`, which stays here and out of backups
/// (`kSettingsExcludedFromBackup`).
abstract final class HomeAssistantTodoKeys {
  /// `{id, entity, name, url}` of the chosen list. Not there, off. The id is
  /// new each time a list is connected, and marks everything about it.
  static const String list = 'todo.ha_list';

  /// `todo.ha_link.<to-do id>` → `{c: list id, uid, made}`. `made` when
  /// Sennit put the item there, rather than finding it.
  static const String linkPrefix = 'todo.ha_link.';

  /// `{c: list id, known, made, links}`: what both sides said when they were
  /// last the same, and until when.
  static const String base = 'ha_todo.base';

  /// `{lists: [{entity, url, uids}]}` still to be taken out of lists left
  /// behind.
  static const String clearing = 'ha_todo.clearing';

  static const Set<String> local = {base, clearing};
}

/// Why the list is not being kept up to date. The to-dos are kept in every
/// case.
enum HomeAssistantTodoProblem {
  /// No answer: away from home, or Home Assistant is off.
  unreachable,

  /// The token is not accepted any more.
  refused,

  /// Home Assistant answers, but the list is unavailable.
  notReady,

  /// There is no such list any more.
  listGone,

  /// Many to-dos are gone from the list at once. Waits for the user.
  manyGone,

  /// The address changed, and nothing Sennit knows is in the list there.
  otherServer,

  /// Home Assistant refused some of the changes.
  failed,
}

/// The list in use.
@immutable
class ConnectedList {
  const ConnectedList({
    required this.id,
    required this.entity,
    required this.name,
    required this.url,
  });

  final String id;
  final String entity;
  final String name;
  final String url;

  Map<String, Object?> toJson() => {
    'id': id,
    'entity': entity,
    'name': name,
    'url': url,
  };

  static ConnectedList? fromJson(Map<String, Object?>? json) {
    if (json case {
      'id': final String id,
      'entity': final String entity,
      'name': final String name,
      'url': final String url,
    }) {
      return ConnectedList(id: id, entity: entity, name: name, url: url);
    }
    return null;
  }
}

typedef _SharedLink = ({String uid, bool made});

/// Keeps Sennit's to-dos and one to-do list in the user's Home Assistant the
/// same: see [TodoListSync].
///
/// While the app is open, Home Assistant says when the list changes. Closed,
/// nothing runs; the next start catches up.
class HomeAssistantTodoSync extends TodoListSync<HomeAssistantTodoProblem> {
  HomeAssistantTodoSync({
    required this.api,
    required super.settings,
    required super.applyTodos,
    required super.onChanged,
    required this.madeHere,
    required this.otherDevices,
    this.deviceSeed = '',
    super.now,
    super.settle,
    super.missingFor,
    super.unknownFor,
    super.retryAfter,
    this.adoptAfter = const Duration(seconds: 45),
    this.pollEvery = const Duration(minutes: 1),
    this.lagFor = const Duration(minutes: 2),
  });

  final HomeAssistantLists api;

  /// Whether the to-do with this id was added on this device since it started.
  final bool Function(String id) madeHere;

  /// Whether the to-do list is shared with other devices, which may be about
  /// to put the same to-do on the list.
  final bool Function() otherDevices;

  /// Differs between the user's devices, so that they do not all step in at
  /// the same moment.
  final String deviceSeed;

  /// How long a to-do another device added is left for that device to put on
  /// the list.
  final Duration adoptAfter;

  /// How often to look where Home Assistant does not say when it changes.
  final Duration pollEvery;

  /// How long an item may still look as it did before a change of Sennit's:
  /// lists kept on the internet can take a moment.
  final Duration lagFor;

  final Map<String, DateTime> _unlinkedSince = {};
  final Map<String, ({DateTime at, Set<String> before})> _creating = {};
  final Map<String, ({DateTime at, HomeAssistantItem was})> _changing = {};
  final Map<String, DateTime> _deleting = {};
  bool _adoptAll = false;
  bool _asleep = false;
  bool _inFront = true;
  bool _sharedChanged = false;
  bool _refused = false;
  bool _wasGone = false;
  int _failures = 0;

  @override
  bool get enabled => list != null;

  ConnectedList? get list =>
      ConnectedList.fromJson(settings.getJson(HomeAssistantTodoKeys.list));

  /// What the list was last seen to allow; null before the first answer.
  ListFeatures? get features => _features;
  ListFeatures? _features;

  /// How many to-dos [HomeAssistantTodoProblem.manyGone] is about.
  int get goneCount => _gone.length;
  Set<String> _gone = const {};

  void start() {
    _inFront = true;
    _asleep = false;
    soon();
  }

  @override
  void soon([Duration? after]) {
    if (!_asleep) super.soon(after);
  }

  /// A to-do changed in Sennit. Not a reason to knock again on a door that
  /// is not answering: the retry already waiting covers it.
  void todosChanged() {
    if (!enabled && !_live) return;
    // Settings change all the time; this is about the to-dos.
    if (_seen == _rows()) return;
    if (_failures == 0 && !_refused) soon();
  }

  int? _seen;

  /// Stands for the to-dos and what is shared about the list, as they are.
  int _rows() => Object.hashAllUnordered([
    for (final MapEntry(:key, :value) in settings.all().entries)
      if (key.startsWith(TodoStore.itemPrefix) ||
          key.startsWith(HomeAssistantTodoKeys.linkPrefix) ||
          key == HomeAssistantTodoKeys.list)
        Object.hash(key, value),
  ]);

  /// The app is out of sight, where its connection would only be cut off.
  /// Sends what is waiting first.
  Future<void> paused() async {
    if (!_inFront) return;
    _inFront = false;
    stopTimer();
    if (enabled && _failures == 0 && !_refused) await run();
    // Back in front before that was done.
    if (_inFront) return;
    _asleep = true;
    stopTimer();
    _disconnect();
  }

  @override
  void resumed() {
    _inFront = true;
    _asleep = false;
    _failures = 0;
    if (_refused) return;
    super.resumed();
  }

  /// "Try again".
  Future<void> tryAgain() {
    _refused = false;
    _failures = 0;
    return run();
  }

  @override
  void dispose() {
    super.dispose();
    api.close();
  }

  /// Starts with the list [entity]. Both sides are put together: what says
  /// the same is one, everything else is added to the other side, and nothing
  /// is deleted.
  Future<void> connect(String entity, String name) => next(() async {
    _connect(entity, name);
    await round();
  });

  /// Moves to another list. [removeOurs] is about the one left behind.
  Future<void> useList(
    String entity,
    String name, {
    required bool removeOurs,
  }) => next(() async {
    _leave(removeOurs: removeOurs);
    _connect(entity, name);
    await round();
  });

  /// Switches off, here and on the user's other devices. [removeOurs] also
  /// takes out of the list what Sennit put there. What was made in Home
  /// Assistant stays.
  Future<void> disconnect({required bool removeOurs}) => next(() async {
    _leave(removeOurs: removeOurs);
    report(null, always: true);
    await _clear();
  });

  /// After [HomeAssistantTodoProblem.manyGone]: puts them on the list again.
  Future<void> addAgain() => next(() async {
    final config = list;
    if (config == null) return;
    final base = _readBase(config.id);
    for (final id in _gone) {
      base.links.remove(id);
      base.made.remove(id);
      _unshare(id);
    }
    _writeBase(config.id, base);
    _adoptAll = true;
    await round();
  });

  /// After [HomeAssistantTodoProblem.manyGone]: they may go here too.
  Future<void> removeGone() => next(() => _compareOnce(goneConfirmed: true));

  /// After [HomeAssistantTodoProblem.otherServer]: this is the right one.
  Future<void> useThisServer() => next(() async {
    final config = list;
    if (config == null) return;
    _leave(removeOurs: false);
    _connect(config.entity, config.name);
    await round();
  });

  void _connect(String entity, String name) {
    final config = ConnectedList(
      id:
          '${now().microsecondsSinceEpoch.toRadixString(36)}'
          '${Random().nextInt(1 << 20).toRadixString(36)}',
      entity: entity,
      name: name,
      url: api.address,
    );
    settings
      ..setJson(HomeAssistantTodoKeys.list, config.toJson())
      // The one-way copy from before would add everything a second time.
      ..setBool(oneWaySwitch, value: false)
      ..remove(HomeAssistantTodoKeys.base);
    // Used again: what is in it now is wanted.
    _writeClearing([
      for (final left in _clearing)
        if (left['entity'] != entity || left['url'] != config.url) left,
    ]);
    _forget();
    _adoptAll = true;
    report(null, always: true);
  }

  /// `TodoSettings.homeAssistantSync`: adding new to-dos to a list without
  /// reading it, as builds before this did.
  static const String oneWaySwitch = 'todo.ha_sync';

  void _leave({required bool removeOurs}) {
    final config = list;
    if (config != null && removeOurs) {
      _writeClearing([
        ..._clearing,
        {
          'entity': config.entity,
          'url': config.url,
          'uids': [
            for (final link in _shared(config.id).values)
              if (link.made) link.uid,
          ],
        },
      ]);
    }
    settings
      ..remove(HomeAssistantTodoKeys.list)
      ..remove(HomeAssistantTodoKeys.base);
    for (final key in settings.all().keys.toList()) {
      if (key.startsWith(HomeAssistantTodoKeys.linkPrefix)) {
        settings.remove(key);
      }
    }
    _forget();
    _disconnect();
  }

  void _forget() {
    lookAfresh();
    _unlinkedSince.clear();
    _creating.clear();
    _changing.clear();
    _deleting.clear();
    _gone = const {};
    _features = null;
    _failures = 0;
    _refused = false;
  }

  void _disconnect() {
    if (list case final config?) {
      // Up to here it would have told of a change.
      if (_live) _knownUntil(config.id, now());
    }
    _live = false;
    api.close();
  }

  bool _live = false;

  void _knownUntil(String id, DateTime at) {
    final base = _readBase(id);
    if (base.known == null || base.known!.isAfter(at)) return;
    _writeBase(id, (known: at, made: base.made, links: base.links));
  }

  @override
  @protected
  Future<void> round() async {
    if (disposed) return;
    if (enabled) {
      await _compareOnce();
    } else if (settings.getJson(HomeAssistantTodoKeys.clearing) == null) {
      // Off, maybe on another device.
      settings.remove(HomeAssistantTodoKeys.base);
      _forget();
      _disconnect();
      report(null);
    }
    await _clear();
  }

  List<Map<String, Object?>> get _clearing => [
    if (settings.getJson(HomeAssistantTodoKeys.clearing)?['lists']
        case final List<Object?> lists)
      for (final left in lists)
        if (left is Map) left.cast<String, Object?>(),
  ];

  void _writeClearing(List<Map<String, Object?>> lists) => lists.isEmpty
      ? settings.remove(HomeAssistantTodoKeys.clearing)
      : settings.setJson(HomeAssistantTodoKeys.clearing, {'lists': lists});

  /// Takes what Sennit had put into lists left behind out of them.
  Future<void> _clear() async {
    final lists = _clearing;
    if (lists.isEmpty) return;
    while (lists.isNotEmpty) {
      final {'entity': entity, 'url': url, 'uids': uids} = lists.first;
      // On another server there is nothing of ours to find.
      if (entity is String &&
          uids is List &&
          uids.isNotEmpty &&
          url == api.address) {
        try {
          final (:features, :items) = await api.read(entity);
          for (final item in items) {
            if (item.uid == null || !uids.contains(item.uid)) continue;
            if (features.delete) await _delete(entity, item.uid!);
          }
        } on ListUnreadable catch (error) {
          if (error.trouble != ListTrouble.gone) rethrow;
        }
      }
      lists.removeAt(0);
      _writeClearing(lists);
    }
    if (!enabled) {
      _failures = 0;
      api.close();
      report(null);
    }
  }

  Future<void> _compareOnce({bool goneConfirmed = false}) async {
    if (disposed) return;
    var config = list;
    if (config == null) return;
    final listId = config.id;
    final pushes = _live = await api.watch(
      config.entity,
      onChange: () {
        // It was as last read until now.
        _knownUntil(listId, now());
        soon();
      },
      onClosed: (lastHeard) {
        _live = false;
        _knownUntil(listId, lastHeard);
        soon(const Duration(seconds: 5));
      },
    );
    final (:features, :items) = await api.read(config.entity);
    // Switched off, or to another list, during the wait.
    if (disposed || list?.id != listId) return;
    final learnt = _features?.bits != features.bits;
    _features = features;
    _wasGone = false;
    final readAt = now();

    final base = _readBase(listId);
    final byKey = _keyed(items);
    if (config.url != api.address) {
      final known = {
        for (final link in _shared(listId).values) link.uid,
        for (final link in base.links.values) ?link.externalId,
      };
      // A name can be the same anywhere; an id cannot.
      if (!byKey.values.any((i) => i.uid != null && known.contains(i.uid))) {
        return report(HomeAssistantTodoProblem.otherServer);
      }
      config = ConnectedList(
        id: config.id,
        entity: config.entity,
        name: config.name,
        url: api.address,
      );
      settings.setJson(HomeAssistantTodoKeys.list, config.toJson());
      _sharedChanged = true;
    }

    final refusedAny = await _settle(config, base, byKey, features);
    final shared = _shared(listId);
    final todoByUid = {
      for (final MapEntry(key: id, value: link) in shared.entries) link.uid: id,
    };
    final links = {...base.links};
    final present = {
      for (final todo in TodoStore.read(settings)) todo.id: todo,
    };
    for (final MapEntry(key: id, value: link) in shared.entries) {
      final todo = present[id];
      if (links.containsKey(id) || todo == null) continue;
      links[id] = EntryLink(
        title: todo.title,
        due: todo.due,
        done: todo.done,
        externalId: link.uid,
        assumed: true,
      );
    }

    // Asked for and shown a little differently than asked: the one new item
    // nobody knows is the one to-do still waited for.
    if (_creating.length == 1) {
      final MapEntry(key: id, value: asked) = _creating.entries.single;
      final fresh = [
        for (final key in byKey.keys)
          if (!asked.before.contains(key) && !todoByUid.containsKey(key)) key,
      ];
      if (present[id] case final todo?
          when fresh.length == 1 &&
              _alike(todo.title, byKey[fresh.single]!.title)) {
        todoByUid[fresh.single] = id;
        links[id] = EntryLink(
          title: todo.title,
          due: todo.due,
          done: todo.done,
          externalId: fresh.single,
          dated: features.dates,
        );
      }
    }
    for (final MapEntry(key: id, value: link) in base.links.entries) {
      // Gone on both sides.
      if (!present.containsKey(id) && !byKey.containsKey(link.externalId)) {
        _unshare(id);
      }
    }

    _deleting.removeWhere((_, at) => readAt.difference(at) > lagFor);
    var order = 0;
    final entries = [
      for (final MapEntry(:key, value: item) in byKey.entries)
        if (!_deleting.containsKey(key))
          _entry(
            key,
            _asSeen(key, item, readAt),
            todoId: todoByUid[key],
            known: base.known,
            // One after the other, so new ones keep the list's order.
            at: readAt.subtract(Duration(milliseconds: order++)),
          ),
    ];

    _seen = _rows();
    final plan = compare(
      entries,
      links,
      importId: (key) => importedHomeAssistantId(config!.entity, key),
      dates: features.dates,
      holdLookalikes: true,
      askAtHalf: true,
      goneConfirmed: goneConfirmed,
    );
    if (plan.emptied) {
      _gone = plan.gone;
      return report(HomeAssistantTodoProblem.manyGone);
    }
    _gone = const {};

    // Sennit's side first. If Home Assistant then refuses its part, the links
    // stay as they were and the next round finds the same differences again.
    if (plan.putTodos.isNotEmpty || plan.removeTodos.isNotEmpty) {
      applyTodos(changed: plan.putTodos, removed: plan.removeTodos);
    }
    plan.removeTodos.forEach(_unshare);

    final kept = {...plan.links};
    final made = {...base.made}..removeWhere((id) => !kept.containsKey(id));
    for (final MapEntry(key: id, value: link) in kept.entries) {
      final uid = link.externalId;
      if (uid == null || shared[id]?.uid == uid) continue;
      // One this device asked for, which only now shows on the list.
      final ours = _creating.remove(id) != null;
      if (ours) made.add(id);
      _share(listId, id, (uid: uid, made: ours));
    }

    var failed = refusedAny;
    Duration? wait;
    try {
      final idByKey = {
        for (final MapEntry(key: id, value: link) in {
          ...links,
          ...plan.links,
        }.entries)
          ?link.externalId: id,
      };
      for (final write in plan.writes) {
        if (write is! CreateEntry) continue;
        kept.remove(write.todoId);
        // Its item before is gone; the next one gets a link of its own.
        _unshare(write.todoId);
      }
      // Until a change went through, what was the same before still counts.
      void keepOld(String? id) {
        if (id == null) return;
        final old = links[id];
        // One not compared yet is still not.
        old == null || old.assumed ? kept.remove(id) : kept[id] = old;
      }

      for (final write in plan.writes) {
        switch (write) {
          case CreateEntry():
            break;
          case UpdateEntry(:final id):
            keepOld(idByKey[id]);
          case DeleteEntry(:final id):
            keepOld(idByKey[id]);
        }
      }

      for (final write in plan.writes) {
        try {
          switch (write) {
            case CreateEntry(:final todoId, :final title, :final due):
              if (!features.create) continue;
              if (_waitFor(todoId, readAt) case final left?) {
                if (wait == null || left < wait) wait = left;
                continue;
              }
              final key = await _create(config, write, byKey, features);
              if (key == null) continue;
              kept[todoId] = EntryLink(
                title: title,
                due: due,
                externalId: key,
                dated: features.dates,
              );
              made.add(todoId);
              _share(listId, todoId, (uid: key, made: true));
              _writeBase(listId, (known: readAt, made: made, links: kept));
            case UpdateEntry(:final id):
              if (!features.update) continue;
              final item = byKey[id];
              // Gone since: the next round sees to it.
              if (item == null) continue;
              await _update(config.entity, write, item, features);
              final todoId = idByKey[id];
              if (todoId == null) continue;
              kept[todoId] = plan.links[todoId]!;
              if (item.uid == null && write.title != null) {
                // Its name is all it is known by.
                final key = _nameKey(write.title!);
                kept[todoId] = kept[todoId]!.withExternalId(key);
                _share(listId, todoId, (uid: key, made: false));
              } else {
                _changing[id] = (at: readAt, was: item);
              }
            case DeleteEntry(:final id):
              // Home Assistant deletes by id only.
              if (!features.delete || byKey[id]?.uid == null) continue;
              await _delete(config.entity, id);
              _deleting[id] = readAt;
              if (idByKey[id] case final todoId?) {
                kept.remove(todoId);
                made.remove(todoId);
                _unshare(todoId);
              }
          }
        } on HomeAssistantFailure catch (error) {
          if (error.fault != HomeAssistantFault.rejected) rethrow;
          failed = true;
        }
      }
      _adoptAll = false;
    } finally {
      if (!disposed && list?.id == listId) {
        _writeBase(listId, (known: readAt, made: made, links: kept));
        _tellShared();
      }
    }
    if (disposed) return;
    _failures = 0;
    report(failed ? HomeAssistantTodoProblem.failed : null, always: learnt);
    if (failed) {
      soon(retryAfter * 5);
    } else {
      followUp(plan);
      if (plan.missing.isEmpty && wait != null) soon(wait);
      if (!pushes && plan.missing.isEmpty && wait == null) soon(pollEvery);
    }
  }

  /// Two devices can still put the same to-do on the list, or make a to-do
  /// each from the same item, when they are at it in the same moments. The
  /// links they share afterwards say so, and both come to the same end.
  /// True when Home Assistant refused a removal.
  Future<bool> _settle(
    ConnectedList config,
    _Base base,
    Map<String, HomeAssistantItem> byKey,
    ListFeatures features,
  ) async {
    var refused = false;
    final claimed = <String, List<String>>{};
    for (final MapEntry(key: id, value: link) in _shared(
      config.id,
    ).entries.toList()) {
      final mine = base.links[id]?.externalId;
      if (mine != null && mine != link.uid) {
        if (byKey.containsKey(link.uid)) {
          // Another device's item won. The one made here is the extra.
          if (base.made.remove(id) && byKey[mine]?.uid != null) {
            try {
              if (features.delete) await _delete(config.entity, mine);
              byKey.remove(mine);
              _deleting[mine] = now();
            } on HomeAssistantFailure catch (error) {
              if (error.fault != HomeAssistantFault.rejected) rethrow;
              refused = true;
            }
          }
          base.links[id] = base.links[id]!.withExternalId(link.uid);
        } else if (byKey.containsKey(mine)) {
          _share(config.id, id, (uid: mine, made: base.made.contains(id)));
          (claimed[mine] ??= []).add(id);
          continue;
        }
      }
      (claimed[link.uid] ??= []).add(id);
    }
    for (final MapEntry(key: uid, value: ids) in claimed.entries) {
      if (ids.length < 2) continue;
      final imported = importedHomeAssistantId(config.entity, uid);
      ids.sort((a, b) {
        if (a == imported) return 1;
        if (b == imported) return -1;
        return a.compareTo(b);
      });
      for (final id in ids.skip(1)) {
        base.links.remove(id);
        base.made.remove(id);
        _unshare(id);
        if (id != imported) continue;
        // The same to-do, made a second time from its own item. What it
        // counted for goes with it; the one that stays counts instead.
        settings.remove(TodoStore.logPrefix + id);
        applyTodos(removed: [id]);
      }
    }
    return refused;
  }

  /// How long the to-do [id] is still left to the device it was added on, or
  /// null when it is this one's to put on the list.
  Duration? _waitFor(String id, DateTime at) {
    if (_creating[id] case final asked?) {
      // Asked for before and not seen since: a list that is slow to show it.
      if (at.difference(asked.at) < const Duration(days: 1)) return pollEvery;
      _creating.remove(id);
    }
    if (_adoptAll || madeHere(id) || !otherDevices()) return null;
    final since = _unlinkedSince.putIfAbsent(id, () => at);
    final spread = deviceSeed.codeUnits.fold(0, (sum, c) => sum * 31 + c) % 45;
    final left = adoptAfter + Duration(seconds: spread) - at.difference(since);
    return left > Duration.zero ? left : null;
  }

  /// Adds an item and finds out which one it became: Home Assistant does not
  /// say. Null when it does not show yet. [byKey] is updated.
  Future<String?> _create(
    ConnectedList config,
    CreateEntry write,
    Map<String, HomeAssistantItem> byKey,
    ListFeatures features,
  ) async {
    final before = byKey.keys.toSet();
    // Before the call: when the answer is lost, it may be there all the same.
    _creating[write.todoId] = (at: now(), before: before);
    try {
      await api.call('add_item', config.entity, {
        'item': write.title,
        if (features.dates && write.due != null)
          'due_date': formatTodoDate(write.due!),
      });
    } on HomeAssistantFailure catch (error) {
      if (error.fault == HomeAssistantFault.rejected) {
        _creating.remove(write.todoId);
      }
      rethrow;
    }
    final after = _keyed((await api.read(config.entity)).items);
    byKey
      ..clear()
      ..addAll(after);
    final fresh = [
      for (final key in after.keys)
        if (!before.contains(key)) key,
    ];
    final key =
        fresh.where((key) => after[key]!.title == write.title).firstOrNull ??
        // Some lists change the wording a little.
        (fresh.length == 1 && _alike(write.title, after[fresh.single]!.title)
            ? fresh.single
            : null);
    if (key != null) _creating.remove(write.todoId);
    return key;
  }

  /// Whether [shown] is what a list may have made of [asked]: shortened, or
  /// in other capitals. Not something else that was added just then.
  static bool _alike(String asked, String shown) {
    final a = asked.toLowerCase().trim();
    final b = shown.toLowerCase().trim();
    return b.isNotEmpty && (a.startsWith(b) || b.startsWith(a));
  }

  Future<void> _update(
    String entity,
    UpdateEntry write,
    HomeAssistantItem item,
    ListFeatures features,
  ) async {
    final due = write.due;
    final time = item.time;
    await api.call('update_item', entity, {
      'item': item.uid ?? item.title,
      'rename': ?write.title,
      'status': ?switch (write.done) {
        true => 'completed',
        false => 'needs_action',
        null => null,
      },
      if (write.setDue)
        // A time of day set there stays, on the new day.
        if (due != null && time != null && features.times)
          'due_datetime': '${formatTodoDate(due)} $time'
        else
          'due_date': due == null ? null : formatTodoDate(due),
    });
  }

  Future<void> _delete(String entity, String uid) async {
    try {
      await api.call('remove_item', entity, {
        'item': [uid],
      });
    } on HomeAssistantFailure catch (error) {
      if (error.fault != HomeAssistantFault.rejected) rethrow;
      // Gone already is as good.
      final (features: _, :items) = await api.read(entity);
      if (items.any((item) => item.uid == uid)) rethrow;
    }
  }

  /// [item], or as it will be once a change just made there shows.
  HomeAssistantItem _asSeen(String key, HomeAssistantItem item, DateTime at) {
    final change = _changing[key];
    if (change == null) return item;
    final was = change.was;
    if (at.difference(change.at) > lagFor ||
        item.title != was.title ||
        item.due != was.due ||
        item.done != was.done) {
      _changing.remove(key);
      return item;
    }
    final link = list == null ? null : _linkOfKey(key);
    if (link == null) return item;
    return HomeAssistantItem(
      uid: item.uid,
      title: link.title,
      due: link.due == null ? null : formatTodoDate(link.due!),
      done: link.done,
    );
  }

  EntryLink? _linkOfKey(String key) => _readBase(
    list!.id,
  ).links.values.where((link) => link.externalId == key).firstOrNull;

  ListEntry _entry(
    String key,
    HomeAssistantItem item, {
    required String? todoId,
    required DateTime? known,
    required DateTime at,
  }) => ListEntry(
    id: key,
    externalId: key,
    title: item.title,
    createdAt: at,
    // Items carry no times. What is certain is that it was as before until
    // [known], so only a change of Sennit's from before then is older.
    modifiedAt: known,
    due: item.day,
    done: item.done,
    doneAt: item.done ? item.completedAt ?? at : null,
    todoId: todoId,
    linkable: false,
  );

  /// The items by what tells them apart. That is their id; one without goes
  /// by its name. Two without an id and with the same name cannot be told
  /// apart by Home Assistant either, and are left alone.
  static Map<String, HomeAssistantItem> _keyed(List<HomeAssistantItem> items) {
    final names = <String, int>{};
    for (final item in items) {
      names[item.title] = (names[item.title] ?? 0) + 1;
    }
    return {
      for (final item in items)
        ?(item.uid ?? (names[item.title] == 1 ? _nameKey(item.title) : null)):
            item,
    };
  }

  static String _nameKey(String title) => 'name:$title';

  // What is kept.

  Map<String, _SharedLink> _shared(String listId) {
    final out = <String, _SharedLink>{};
    for (final key in settings.all().keys) {
      if (!key.startsWith(HomeAssistantTodoKeys.linkPrefix)) continue;
      if (settings.getJson(key) case {
        'c': final String c,
        'uid': final String uid,
        'made': final bool made,
      } when c == listId) {
        out[key.substring(HomeAssistantTodoKeys.linkPrefix.length)] = (
          uid: uid,
          made: made,
        );
      }
    }
    return out;
  }

  void _share(String listId, String id, _SharedLink link) {
    settings.setJson('${HomeAssistantTodoKeys.linkPrefix}$id', {
      'c': listId,
      'uid': link.uid,
      'made': link.made,
    });
    _sharedChanged = true;
  }

  void _unshare(String id) {
    final key = '${HomeAssistantTodoKeys.linkPrefix}$id';
    if (settings.getString(key) == null) return;
    settings.remove(key);
    _sharedChanged = true;
  }

  void _tellShared() {
    if (!_sharedChanged) return;
    _sharedChanged = false;
    onChanged();
  }

  _Base _readBase(String listId) {
    final json = settings.getJson(HomeAssistantTodoKeys.base);
    if (json == null || json['c'] != listId) {
      return (known: null, made: {}, links: {});
    }
    final made = json['made'];
    return (
      known: DateTime.tryParse('${json['known']}')?.toLocal(),
      made: {if (made is List) ...made.whereType<String>()},
      links: TodoListSync.linksFrom(json['links']),
    );
  }

  void _writeBase(String listId, _Base base) =>
      keep(HomeAssistantTodoKeys.base, {
        'c': listId,
        'known': ?base.known?.toUtc().toIso8601String(),
        'made': base.made.toList(),
        'links': TodoListSync.linksToJson(base.links),
      });

  @override
  ({HomeAssistantTodoProblem problem, Duration? retry}) onError(Object error) {
    final gone = error is ListUnreadable && error.trouble == ListTrouble.gone;
    final problem = switch (error) {
      // Home Assistant does not know its lists for a moment while it starts.
      ListUnreadable() when gone && _wasGone =>
        HomeAssistantTodoProblem.listGone,
      ListUnreadable() => HomeAssistantTodoProblem.notReady,
      HomeAssistantFailure(fault: HomeAssistantFault.refused) =>
        HomeAssistantTodoProblem.refused,
      HomeAssistantFailure(fault: HomeAssistantFault.unreachable) =>
        HomeAssistantTodoProblem.unreachable,
      _ => HomeAssistantTodoProblem.failed,
    };
    _wasGone = gone;
    if (problem == HomeAssistantTodoProblem.refused) {
      // Asking again with the same token can get the device locked out.
      _refused = true;
      return (problem: problem, retry: null);
    }
    _failures++;
    final waits = [1, 2, 5, 15];
    return (
      problem: problem,
      retry: retryAfter * waits[min(_failures, waits.length) - 1],
    );
  }
}

typedef _Base = ({
  DateTime? known,
  Set<String> made,
  Map<String, EntryLink> links,
});
