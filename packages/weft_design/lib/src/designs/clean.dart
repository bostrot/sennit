import 'package:flutter/material.dart';

import '../tokens.dart';
import 'design.dart';
import 'design_tokens.dart';

const cleanTokens = WeftDesignTokens(
  avatarShape: WeftAvatarShape.squircle,
  chatRow: WeftChatRowStyle(
    avatarSize: 48,
    padding: EdgeInsets.symmetric(
      horizontal: WeftSpace.sm,
      vertical: WeftSpace.sm,
    ),
    titleWeight: FontWeight.w500,
  ),
  section: WeftSectionStyle(form: WeftSectionForm.card),
  message: WeftMessageStyle(
    networkMark: WeftNetworkMark.change,
    radius: Radius.circular(22),
    tail: null,
    joined: Radius.circular(7),
  ),
);

/// Plain rows, floating bars, the network named only where it changes.
const cleanDesign = WeftDesignSpec(tokens: cleanTokens);
