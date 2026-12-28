import 'dart:async';

import 'package:classipod/features/sleep_timer/provider/sleep_timer_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class TestPlayback implements SleepTimerPlayback {
  final indices = StreamController<int?>.broadcast();
  final durations = StreamController<Duration?>.broadcast();
  final positions = StreamController<Duration>.broadcast();
  int stops = 0;

  @override
  int? currentIndex = 0;
  @override
  Duration? duration = const Duration(minutes: 3);
  @override
  bool playing = true;
  @override
  Duration position = const Duration(minutes: 1);
  @override
  double get speed => 1;
  @override
  Stream<int?> get currentIndexStream => indices.stream;
  @override
  Stream<Duration?> get durationStream => durations.stream;
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<double> get speedStream => const Stream.empty();
  @override
  Future<void> stop() async => stops++;
}

void main() {
  late TestPlayback playback;
  late ProviderContainer container;

  setUp(() {
    playback = TestPlayback();
    container = ProviderContainer(
      overrides: [
        sleepTimerPlaybackProvider.overrideWithValue(playback),
        // Leave the end-of-song timer pending to exercise the index fallback.
        sleepTimerSchedulerProvider.overrideWithValue(
          (_, _) => Timer(Duration.zero, () {}),
        ),
      ],
    );
    container
        .read(sleepTimerControllerProvider.notifier)
        .stopAtEndOfCurrentSong();
  });
  tearDown(() => container.dispose());

  test('stops when a longer joined track reports before its index', () async {
    playback.positions.add(const Duration(minutes: 3));
    await pumpEventQueue();
    playback
      ..currentIndex = 1
      ..duration = const Duration(minutes: 9)
      ..position = Duration.zero;
    playback.durations.add(playback.duration);
    playback.positions.add(playback.position);
    await pumpEventQueue();
    playback.indices.add(1);
    await pumpEventQueue();
    expect(playback.stops, 1);
    expect(container.read(sleepTimerControllerProvider).isActive, isFalse);
  });

  test('follows a track selected before the current one ended', () async {
    playback
      ..currentIndex = 1
      ..position = Duration.zero;
    playback.indices.add(1);
    await pumpEventQueue();
    expect(playback.stops, 0);
    expect(container.read(sleepTimerControllerProvider).isActive, isTrue);
  });
}
