/// What the user is told when Save did not work, and why.
library;

import '../../app/localisation.dart';
import '../../services/attachments/media_exporter.dart';

/// The toast for a save that failed for [reason]: the reason itself, so a
/// full phone or a dropped connection is not the same unreportable sentence.
String mediaSaveFailureText(AppL10n l10n, SaveFailure reason) =>
    switch (reason) {
      SaveFailure.download => l10n.mediaSaveFailedDownload,
      SaveFailure.noSpace => l10n.mediaSaveFailedNoSpace,
      SaveFailure.storage => l10n.mediaSaveFailedStorage,
      SaveFailure.unknown => l10n.mediaSaveFailed,
    };
