import 'package:weft_design/weft_design.dart';

import 'localisation.dart';

/// [design]'s name and what it is like, as the picker says them.
({String name, String hint}) designWords(AppL10n l10n, WeftDesign design) =>
    switch (design) {
      WeftDesign.current => (
        name: l10n.designClassic,
        hint: l10n.designClassicHint,
      ),
      WeftDesign.clean => (name: l10n.designClean, hint: l10n.designCleanHint),
      WeftDesign.bold => (name: l10n.designBold, hint: l10n.designBoldHint),
      WeftDesign.now => (name: l10n.designNow, hint: l10n.designNowHint),
    };
