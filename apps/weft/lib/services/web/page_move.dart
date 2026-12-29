import '../../data/remote_chat_repository.dart';

/// Waits until a page may leave [current], its line to the phone, for [next],
/// the one at the phone's new address. False when it has to stay where it is:
/// one of the two is over.
///
/// That can take long, since nobody is interrupted: neither while something is
/// on its way to the phone nor while the page [isInUse]. The new line may be
/// gone by then, so it is looked at last. [letGo] takes the caret out of the
/// field that has it; what is typed or sent meanwhile is waited for again.
Future<bool> mayLeave(
  RemoteChatRepository current,
  RemoteChatRepository next, {
  required bool Function() isInUse,
  required Future<void> Function() letGo,
  Duration gap = const Duration(milliseconds: 500),
}) async {
  bool areUp() => !current.isOver && !next.isOver;
  bool isBusy() => current.isWaiting || isInUse();
  while (areUp()) {
    if (isBusy()) {
      await Future<void>.delayed(gap);
      continue;
    }
    // A line can be dead without a word.
    if (!await next.isPhoneThere()) return false;
    if (isBusy()) continue;
    await letGo();
    if (areUp() && !isBusy()) return true;
  }
  return false;
}
