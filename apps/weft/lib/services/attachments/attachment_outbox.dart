/// The attachments that were sent and are not in their chats yet, written down
/// so that they outlive the app.
library;

import 'package:flutter/foundation.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// What stopped an attachment.
enum OutgoingStop {
  /// It could not be sent, and waits for the user.
  failed,

  /// The user cancelled it. It can be sent after all while it is on screen,
  /// and is not there any more after a restart.
  cancelled,
}

/// One attachment as it was sent.
@immutable
class OutgoingFile {
  const OutgoingFile({
    required this.id,
    required this.account,
    required this.roomId,
    required this.network,
    required this.from,
    required this.name,
    required this.sizeBytes,
    required this.mimeType,
    this.quality,
    this.asFile = false,
    this.isVoiceNote = false,
    this.durationMs,
    this.caption,
    this.copy,
    this.stopped,
    this.problem,
  });

  /// The transaction id its message goes out under, always the same one: the
  /// server takes it once, however often it is sent.
  final String id;

  /// Who sent it, and the room it was sent to. It goes nowhere else.
  final String account;
  final String roomId;
  final ChatNetwork network;

  /// Where the file was picked, for as long as there is no [copy].
  final String from;
  final String name;
  final int sizeBytes;
  final String mimeType;
  final MediaQuality? quality;
  final bool asFile;
  final bool isVoiceNote;
  final int? durationMs;
  final String? caption;

  /// Sennit's own copy, as `MediaShrinker.nameOf` names it.
  final String? copy;

  /// Why it does not go on by itself, or null when it does.
  final OutgoingStop? stopped;
  final UploadProblem? problem;

  Map<String, Object?> toJson() => {
    'account': account,
    'room': roomId,
    'network': network.id,
    'from': from,
    'name': name,
    'size': sizeBytes,
    'type': mimeType,
    'quality': ?quality?.id,
    if (asFile) 'file': true,
    if (isVoiceNote) 'voice': true,
    'duration': ?durationMs,
    'caption': ?caption,
    'copy': ?copy,
    'stopped': ?stopped?.name,
    'problem': ?problem?.name,
  };

  static OutgoingFile? _read(String id, Object? json) {
    if (json is! Map) return null;
    if (json case {
      'account': final String account,
      'room': final String room,
      'network': final String network,
      'from': final String from,
      'name': final String name,
      'size': final int size,
      'type': final String type,
    }) {
      final quality = json['quality'];
      return OutgoingFile(
        id: id,
        account: account,
        roomId: room,
        network: ChatNetwork.fromId(network),
        from: from,
        name: name,
        sizeBytes: size,
        mimeType: type,
        quality: quality is String ? MediaQuality.fromId(quality) : null,
        asFile: json['file'] == true,
        isVoiceNote: json['voice'] == true,
        durationMs: json['duration'] as int?,
        caption: json['caption'] as String?,
        copy: json['copy'] as String?,
        stopped: OutgoingStop.values.asNameMap()[json['stopped']],
        problem: UploadProblem.values.asNameMap()[json['problem']],
      );
    }
    return null;
  }
}

/// Keeps the [OutgoingFile]s in the settings, beside the queue of the messages
/// that wait: in the encrypted database, and gone with it at sign-out.
///
/// Read anew for every change, so that nothing comes back that was deleted
/// meanwhile.
class AttachmentOutbox {
  const AttachmentOutbox(this._settings);

  final SettingsStore _settings;

  Map<String, Object?> _read() =>
      _settings.getJson(WeftSettings.sendFiles) ?? const {};

  /// Everything not sent, in the order it was sent in.
  List<OutgoingFile> get all => [
    for (final MapEntry(:key, :value) in _read().entries)
      ?OutgoingFile._read(key, value),
  ];

  bool has(String id) => _read().containsKey(id);

  void add(OutgoingFile file) => _settings.setJson(WeftSettings.sendFiles, {
    ..._read(),
    file.id: file.toJson(),
  });

  /// Notes that Sennit has its own [copy] of [id] now.
  void copied(String id, String copy) => _change(id, {'copy': copy});

  /// Notes that [id] is [stopped] now, for [problem] if that is known, or
  /// goes on.
  void settle(String id, OutgoingStop? stopped, [UploadProblem? problem]) =>
      _change(id, {'stopped': stopped?.name, 'problem': problem?.name});

  void _change(String id, Map<String, Object?> fields) {
    final all = _read();
    final old = all[id];
    if (old is! Map) return;
    final next = {...old.cast<String, Object?>(), ...fields}
      ..removeWhere((_, value) => value == null);
    if (mapEquals(next, old.cast<String, Object?>())) return;
    _settings.setJson(WeftSettings.sendFiles, {...all, id: next});
  }

  /// Forgets [id]: it is sent, or was discarded.
  void drop(String id) {
    final all = _read();
    if (!all.containsKey(id)) return;
    final rest = {...all}..remove(id);
    if (rest.isEmpty) {
      _settings.remove(WeftSettings.sendFiles);
    } else {
      _settings.setJson(WeftSettings.sendFiles, rest);
    }
  }
}
