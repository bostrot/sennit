import 'ai_features.dart';
import 'localisation.dart';

/// A feature's name on the list and in the prompt editor.
String aiFeatureTitle(AppL10n l10n, AiFeatureSwitch feature) =>
    switch (feature) {
      AiFeatureSwitch.replySuggestions => l10n.notificationsSmartRepliesTitle,
      AiFeatureSwitch.replyDraft => l10n.aiFeatureDraftTitle,
      AiFeatureSwitch.quickMessages => l10n.quickMessageSheetTitle,
      AiFeatureSwitch.greetings => l10n.occasionsTitle,
      AiFeatureSwitch.companion => l10n.companionTitle,
      AiFeatureSwitch.autoReply => l10n.settingsAutoReplyTitle,
      AiFeatureSwitch.translation => l10n.aiFeatureTranslateTitle,
      AiFeatureSwitch.replyCheck => l10n.aiFeatureReplyCheckTitle,
      AiFeatureSwitch.goodToKnow => l10n.nowGoodToKnow,
      AiFeatureSwitch.calendarEvents => l10n.aiFeatureCalendarTitle,
      AiFeatureSwitch.todo => l10n.todoAiTitle,
      AiFeatureSwitch.todoDifficulty => l10n.aiFeatureTodoDifficultyTitle,
      AiFeatureSwitch.imageDescriptions => l10n.aiFeatureImagesTitle,
      AiFeatureSwitch.personMemory => l10n.personMemorySettingsTitle,
      AiFeatureSwitch.memoryLearning => l10n.aiFeatureLearningTitle,
      AiFeatureSwitch.noteSummaries => l10n.aiFeatureNoteSummaryTitle,
      AiFeatureSwitch.transcription => l10n.aiCapabilityVoice,
      AiFeatureSwitch.smartSearch => l10n.aiFeatureSearchTitle,
    };

/// What a feature does, in a line.
String aiFeatureBody(AppL10n l10n, AiFeatureSwitch feature) =>
    switch (feature) {
      AiFeatureSwitch.replySuggestions => l10n.aiFeatureSuggestionsBody,
      AiFeatureSwitch.replyDraft => l10n.aiFeatureDraftBody,
      AiFeatureSwitch.quickMessages => l10n.quickMessagesSettingsSubtitle,
      AiFeatureSwitch.greetings => l10n.aiFeatureGreetingsBody,
      AiFeatureSwitch.companion => l10n.aiFeatureCompanionBody,
      AiFeatureSwitch.autoReply => l10n.settingsAutoReplySubtitle,
      AiFeatureSwitch.translation => l10n.aiFeatureTranslateBody,
      AiFeatureSwitch.replyCheck => l10n.aiFeatureReplyCheckBody,
      AiFeatureSwitch.goodToKnow => l10n.aiFeatureGoodToKnowBody,
      AiFeatureSwitch.calendarEvents => l10n.aiFeatureCalendarBody,
      AiFeatureSwitch.todo => l10n.aiFeatureTodoBody,
      AiFeatureSwitch.todoDifficulty => l10n.aiFeatureTodoDifficultyBody,
      AiFeatureSwitch.imageDescriptions => l10n.aiFeatureImagesBody,
      AiFeatureSwitch.personMemory => l10n.personMemorySettingsSubtitle,
      AiFeatureSwitch.memoryLearning => l10n.aiFeatureLearningBody,
      AiFeatureSwitch.noteSummaries => l10n.aiFeatureNoteSummaryBody,
      AiFeatureSwitch.transcription => l10n.aiCapabilityVoiceSubtitle,
      AiFeatureSwitch.smartSearch => l10n.aiCapabilitySearchSubtitle,
    };
