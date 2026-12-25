import '../components/design_preview.dart';
import 'clean.dart';
import 'design.dart';
import 'design_tokens.dart';

/// Looks like Clean; what differs is the start tab, which is the app's, and
/// the chips in a chat.
final nowDesign = WeftDesignSpec(
  ready: true,
  tokens: cleanTokens.copyWith(chatByTopic: true, board: WeftBoardForm.deck),
  scheme: cleanScheme,
  palette: cleanPalette,
  sketch: WeftDesignSketch.question,
);
