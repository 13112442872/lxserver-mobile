import 'dart:async';

import 'package:flutter/foundation.dart';

DateTime nextLocalTime(DateTime now, int hour, int minute) {
  final today = DateTime(now.year, now.month, now.day, hour, minute);
  return today.isAfter(now)
      ? today
      : DateTime(now.year, now.month, now.day + 1, hour, minute);
}

/// Session-only. Recompute from the deadline, not the number of timer ticks:
/// callbacks may be coalesced while the app is in the background.
class SleepTimer extends ChangeNotifier {
  SleepTimer({
    required this.pause,
    required this.setGain,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final VoidCallback pause;
  final ValueChanged<double> setGain;
  Timer? _wake;
  DateTime? _deadline;
  bool _finish = false;
  bool _fade = false;
  double _gain = 1;

  DateTime? get deadline => _deadline;
  bool get finish => _finish;
  bool get fade => _fade;
  bool get active => _deadline != null || _finish;
  bool get atEnd => _finish && _deadline == null;
  double get gain => _gain;
  Duration? get remaining => _deadline?.difference(_now());
  String get label {
    if (atEnd) return '曲终';
    final left = remaining;
    if (left == null) return '';
    final seconds = (left.inMilliseconds.clamp(0, 1 << 40) + 999) ~/ 1000;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${seconds >= 3600 ? '${seconds ~/ 3600}:' : ''}${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  }

  void schedule(DateTime time, {bool finish = false, bool fade = false}) {
    _deadline = time;
    _finish = finish;
    _fade = fade && !finish;
    check();
  }

  void stopAtEnd() {
    _deadline = null;
    _finish = true;
    _fade = false;
    check();
  }

  void cancel() {
    _deadline = null;
    _finish = false;
    _fade = false;
    check();
  }

  /// Also checked before starting audio and before automatic advancement.
  bool check() {
    _wake?.cancel();
    final left = remaining;
    final expired = left != null && left <= Duration.zero;
    if (expired) {
      _deadline = null;
      _fade = false;
      if (!_finish) pause();
    } else if (left != null) {
      final interval = _fade && left <= const Duration(seconds: 30)
          ? const Duration(milliseconds: 250)
          : const Duration(seconds: 1);
      _wake = Timer(left < interval ? left : interval, check);
    }
    final factor = _fade && left != null
        ? (left.inMilliseconds / 30000).clamp(0.0, 1.0)
        : 1.0;
    if (factor != _gain) {
      _gain = factor;
      setGain(factor);
    }
    notifyListeners();
    return expired && !_finish;
  }

  @override
  void dispose() {
    _wake?.cancel();
    super.dispose();
  }
}
