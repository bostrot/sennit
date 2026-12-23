import '../components/design_preview.dart';
import 'clean.dart';
import 'design.dart';

/// Looks like Clean; what differs is the start tab, which is the app's, and
/// the chips in a chat.
final nowDesign = WeftDesignSpec(
  ready: true,
  tokens: cleanTokens.copyWith(chatByTopic: true),
  scheme: cleanScheme,
  palette: cleanPalette,
  sketch: WeftDesignSketch.question,
);
