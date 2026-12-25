import 'package:wakelock_plus/wakelock_plus.dart';

final _owners = <Object>{};
Future<void> _lastToggle = Future.value();

/// Keeps the screen on while at least one [owner] needs it. Safe to call from
/// every build: the platform is only called when the outcome changes.
/// Owners that go away while needing it must release it in their dispose().
void setKeepAwake(Object owner, bool needed) {
  final wasAwake = _owners.isNotEmpty;
  needed ? _owners.add(owner) : _owners.remove(owner);
  final awake = _owners.isNotEmpty;
  if (awake == wasAwake) return;
  // One at a time: on Linux, releasing before the request has been answered
  // does nothing. Failures are ignored, the app works without a wakelock.
  _lastToggle = _lastToggle
      .then((_) => WakelockPlus.toggle(enable: awake))
      .catchError((_) {});
}
