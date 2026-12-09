import '../models/model_catalog.dart';

/// Which installed models transcribe voice messages on this device.
///
/// [primary] is the model picked in Settings. A model trained on a fixed set
/// of languages (Cohere Nano) gets a [fallback]: the best Whisper model that
/// is installed, for clips in any other language.
class OnDeviceSpeechPlan {
  const OnDeviceSpeechPlan({required this.primary, this.fallback});

  final ModelSpec primary;
  final ModelSpec? fallback;

  @override
  String toString() => 'OnDeviceSpeechPlan(${primary.id}, ${fallback?.id})';
}

/// Whisper models, best first: Small hears accents and noise better.
const List<ModelSpec> _whisperByPreference = [
  ModelCatalog.whisperSmall,
  ModelCatalog.whisperBase,
];

/// The plan for [selectedId] given the models in [installedIds], or null when
/// nothing on the device can transcribe.
///
/// When the selected model's runtime is missing from this build
/// ([cohereRuntimeAvailable] false), an installed Whisper model stands in
/// for it rather than leaving voice messages without a transcription.
OnDeviceSpeechPlan? onDeviceSpeechPlan({
  required String? selectedId,
  required Set<String> installedIds,
  required bool cohereRuntimeAvailable,
}) {
  if (selectedId == null || selectedId.isEmpty) return null;
  final selected = ModelCatalog.byId(selectedId);
  if (selected == null ||
      selected.capability != ModelCapability.speechToText ||
      !installedIds.contains(selected.id)) {
    return null;
  }

  ModelSpec? bestWhisper() {
    for (final spec in _whisperByPreference) {
      if (installedIds.contains(spec.id)) return spec;
    }
    return null;
  }

  if (selected.speechRuntime == SpeechRuntime.cohere &&
      !cohereRuntimeAvailable) {
    final whisper = bestWhisper();
    return whisper == null ? null : OnDeviceSpeechPlan(primary: whisper);
  }
  return OnDeviceSpeechPlan(
    primary: selected,
    fallback: selected.languages == null ? null : bestWhisper(),
  );
}
