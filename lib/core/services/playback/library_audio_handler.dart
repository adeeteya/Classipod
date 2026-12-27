import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:classipod/core/models/music_metadata.dart';
import 'package:classipod/core/models/playback_shuffle_mode.dart';
import 'package:classipod/core/services/playback/logical_queue.dart';
import 'package:classipod/core/utils/album_order.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

class LibraryAudioHandler extends BaseAudioHandler {
  AudioPlayer _player;
  AudioPlayer? _standbyPlayer;
  final Duration retryDelay;
  Timer? _retryTimer;
  bool _disposed = false;
  bool restoringSession = false;
  VoidCallback? onCheckpoint;
  VoidCallback? onRestoreFailure;
  bool _restoredSongPending = false;
  Duration? _initialPosition;

  List<MusicMetadata> get songs => _songs;
  bool get loading => _loading;
  bool _wantPlayback = false;
  bool _recovering = false;
  int _retryAttempt = 0;
  Duration _lastPosition = Duration.zero;
  Duration _resumePosition = Duration.zero;
  Completer<void>? _pendingSeek;
  Duration? _seekTarget;
  bool _crossfadeEnabled;
  bool _crossfading = false;
  bool _interruptedByAudioSession = false;
  bool _audioSessionActive = false;
  double _crossfadeProgress = 0;
  Duration? _crossfadeDuration;
  double _volume = 1;
  int? _preparedIndex;
  int? _preparingIndex;
  int? _gaplessStartingIndex;
  MediaItem? _preparedMediaItem;
  int _preloadVersion = 0;
  Timer? _crossfadeTimer;
  Stopwatch? _crossfadeClock;

  void _interruptSeek() {
    final pending = _pendingSeek;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  bool get recovering => _recovering;
  bool get wantsPlayback => _wantPlayback;
  Duration get displayPosition => _recovering ? _resumePosition : _lastPosition;

  void _cancelRecovery() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _recovering = false;
    _retryAttempt = 0;
  }

  void _scheduleRetry() {
    if (_disposed || !_recovering || !_wantPlayback || _retryTimer != null) {
      return;
    }
    final multiplier = 1 << _retryAttempt.clamp(0, 3);
    _retryAttempt++;
    _retryTimer = Timer(retryDelay * multiplier, () {
      _retryTimer = null;
      unawaited(
        _serialize(() async {
          if (_disposed || !_recovering || !_wantPlayback || _songs.isEmpty) {
            return;
          }
          try {
            await _load(
              logicalQueue.index,
              startPlaying: true,
              recovering: true,
            );
          } catch (_) {}
        }),
      );
    });
  }

  final Future<UriAudioSource> Function(MusicMetadata)? resolveSource;
  final bool Function(MusicMetadata)? canPreloadSource;
  final Future<bool> Function(bool)? setAudioSessionActive;
  bool _sourceLoaded = false;
  int _sourceVersion = 0;
  final LogicalQueue logicalQueue = LogicalQueue();
  final StreamController<int?> _indices = StreamController.broadcast();
  final StreamController<Duration> _positions = StreamController.broadcast();
  final StreamController<Duration?> _durations = StreamController.broadcast();
  final StreamController<bool> _playingEvents = StreamController.broadcast();
  final StreamController<double> _speedEvents = StreamController.broadcast();
  final StreamController<double> _volumeEvents = StreamController.broadcast();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<StreamSubscription<dynamic>> _audioSessionSubscriptions = [];
  Future<void> _audioSessionSetup = Future.value();
  List<MusicMetadata> _songs = [];
  Future<void> _pending = Future.value();
  bool _loading = false;
  String? _error;
  int _errorCode = 1;
  static const serverConnectionErrorCode = 2;

  factory LibraryAudioHandler(
    AudioPlayer player, {
    AudioPlayer? standbyPlayer,
    bool crossfadeEnabled = false,
    Future<UriAudioSource> Function(MusicMetadata)? resolveSource,
    bool Function(MusicMetadata)? canPreloadSource,
    Future<bool> Function(bool)? setAudioSessionActive,
    Stream<AudioInterruptionEvent>? interruptionEvents,
    Stream<void>? becomingNoisyEvents,
    Duration retryDelay = const Duration(seconds: 3),
  }) {
    return LibraryAudioHandler._(
      player,
      standbyPlayer,
      crossfadeEnabled,
      resolveSource: resolveSource,
      canPreloadSource: canPreloadSource,
      setAudioSessionActive: setAudioSessionActive,
      interruptionEvents: interruptionEvents,
      becomingNoisyEvents: becomingNoisyEvents,
      retryDelay: retryDelay,
    );
  }

  LibraryAudioHandler._(
    this._player,
    this._standbyPlayer,
    this._crossfadeEnabled, {
    this.resolveSource,
    this.canPreloadSource,
    this.setAudioSessionActive,
    Stream<AudioInterruptionEvent>? interruptionEvents,
    Stream<void>? becomingNoisyEvents,
    required this.retryDelay,
  }) {
    _listenToPlayer(_player);
    _audioSessionSetup = _listenToAudioSession(
      interruptionEvents: interruptionEvents,
      becomingNoisyEvents: becomingNoisyEvents,
    );
  }

  AudioPlayer get player => _player;
  double get volume => _volume;
  bool get crossfadeEnabled => _crossfadeEnabled;
  Stream<Duration> get positionStream => _positions.stream;
  Stream<Duration?> get durationStream => _durations.stream;
  Stream<bool> get playingStream => _playingEvents.stream;
  Stream<double> get speedStream => _speedEvents.stream;
  Stream<double> get volumeStream => _volumeEvents.stream;

  Future<void> _listenToAudioSession({
    Stream<AudioInterruptionEvent>? interruptionEvents,
    Stream<void>? becomingNoisyEvents,
  }) async {
    final AudioSession? session;
    if (interruptionEvents == null || becomingNoisyEvents == null) {
      try {
        session = await AudioSession.instance;
      } catch (error) {
        debugPrint('Could not listen to audio session: ${error.runtimeType}');
        return;
      }
    } else {
      session = null;
    }
    if (_disposed) return;
    _audioSessionSubscriptions.add(
      (interruptionEvents ?? session!.interruptionEventStream).listen(
        _handleInterruption,
        onError: _reportError,
      ),
    );
    _audioSessionSubscriptions.add(
      (becomingNoisyEvents ?? session!.becomingNoisyEventStream).listen(
        (_) => unawaited(pause()),
        onError: _reportError,
      ),
    );
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      if ((event.type == AudioInterruptionType.pause ||
              event.type == AudioInterruptionType.unknown) &&
          _wantPlayback &&
          !_interruptedByAudioSession) {
        _interruptedByAudioSession = true;
        _audioSessionActive = false;
        unawaited(_pauseForInterruption().catchError(_reportError));
      }
      return;
    }
    if (event.type == AudioInterruptionType.pause &&
        _interruptedByAudioSession) {
      _interruptedByAudioSession = false;
      unawaited(play().catchError(_reportError));
    }
  }

  Future<void> _pauseForInterruption() {
    return _serialize(() async {
      if (!_wantPlayback) return;
      await _player.pause();
      await _standbyPlayer?.pause();
      if (_crossfading) {
        _crossfadeTimer?.cancel();
        _crossfadeTimer = null;
        _crossfadeClock?.stop();
      }
      _broadcast();
    });
  }

  Future<void> _setAudioSessionActive(bool active, {bool force = false}) async {
    if (!force && _audioSessionActive == active) return;
    final success =
        await (setAudioSessionActive?.call(active) ??
            AudioSession.instance.then((session) => session.setActive(active)));
    if (active && !success) {
      throw StateError('Audio session could not be activated');
    }
    _audioSessionActive = active && success;
  }

  void _listenToPlayer(AudioPlayer source) {
    _subscriptions.add(
      source.positionStream.listen((position) {
        if (!identical(source, _player)) return;
        _positions.add(position);
        if (!_loading &&
            _sourceLoaded &&
            _pendingSeek == null &&
            !_recovering &&
            source.processingState == ProcessingState.ready) {
          if (position > Duration.zero) {
            _lastPosition = position;
            _restoredSongPending = false;
          }
        }
        if (identical(source, _player)) _maybeStartCrossfade(position);
        _broadcast();
      }),
    );
    _subscriptions.add(
      source.durationStream.listen((duration) {
        if (identical(source, _player)) _durations.add(duration);
      }),
    );
    _subscriptions.add(
      source.playbackEventStream.listen((_) {
        if (identical(source, _player)) _broadcast();
      }),
    );
    _subscriptions.add(
      source.playingStream.listen((playing) {
        if (!identical(source, _player)) return;
        _playingEvents.add(playing);
        _broadcast();
      }),
    );
    _subscriptions.add(
      source.speedStream.listen((speed) {
        if (identical(source, _player)) _speedEvents.add(speed);
      }),
    );
    _subscriptions.add(
      source.processingStateStream.distinct().listen((processing) {
        if (processing == ProcessingState.completed &&
            identical(source, _player) &&
            source.playing &&
            !_loading) {
          unawaited(
            _serialize(() async {
              if (!identical(source, _player) ||
                  !source.playing ||
                  source.processingState != ProcessingState.completed) {
                return;
              }
              final next = logicalQueue.next(automatic: true);
              if (next == null) {
                await source.pause();
              } else {
                await _transitionTo(next);
              }
            }).catchError(_reportError),
          );
        }
      }),
    );
    _subscriptions.add(
      source.errorStream.listen((error) {
        if (identical(source, _player)) _reportError(error);
      }),
    );
  }

  Stream<int?> get indexStream => _indices.stream;
  int? get currentIndex => _songs.isEmpty ? null : logicalQueue.index;

  Future<void> _serialize(Future<void> Function() action) {
    final result = _pending.then((_) async {
      try {
        await action();
      } finally {
        onCheckpoint?.call();
      }
    });
    _pending = result.catchError((Object _) {});
    return result;
  }

  Future<void> setCrossfadeEnabled(bool enabled) async {
    if (_crossfadeEnabled == enabled) return;
    _crossfadeEnabled = enabled;
    if (!enabled && _crossfading) {
      await _cancelCrossfade();
    }
    unawaited(_prepareNext());
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 1).toDouble();
    if (_crossfading) {
      await _setCrossfadeVolumes(_crossfadeProgress);
    } else {
      await _player.setVolume(_volume);
    }
    _volumeEvents.add(_volume);
  }

  Future<void> _setCrossfadeVolumes(double progress) async {
    final standby = _standbyPlayer;
    if (standby == null) return;
    await Future.wait([
      _player.setVolume(_volume * (1 - progress)),
      standby.setVolume(_volume * progress),
    ]);
  }

  void _maybeStartCrossfade(Duration position) {
    if (!_wantPlayback ||
        !_player.playing ||
        _crossfading ||
        _standbyPlayer == null ||
        _preparedIndex == null ||
        logicalQueue.next(automatic: true) != _preparedIndex) {
      return;
    }
    final duration =
        _player.duration ??
        (_songs.isEmpty
            ? null
            : Duration(
                milliseconds: _songs[logicalQueue.index].getTrackDuration,
              ));
    if (duration == null || duration <= Duration.zero) return;
    if (!_crossfadeEnabled) {
      if (_gaplessStartingIndex != _preparedIndex &&
          duration - position <= const Duration(milliseconds: 50)) {
        final standby = _standbyPlayer!;
        _gaplessStartingIndex = _preparedIndex;
        unawaited(
          () async {
            await standby.setVolume(0);
            if (_gaplessStartingIndex == _preparedIndex) await standby.play();
          }().catchError(_reportError),
        );
      }
      return;
    }
    if (logicalQueue.loopMode == LoopMode.one) return;
    final fadeDuration = Duration(
      microseconds: (duration.inMicroseconds ~/ 2)
          .clamp(1, const Duration(seconds: 5).inMicroseconds)
          .toInt(),
    );
    if (duration - position <= fadeDuration) _startCrossfade(fadeDuration);
  }

  void _startCrossfade(Duration duration) {
    final standby = _standbyPlayer;
    if (standby == null || _preparedIndex == null) return;
    _crossfading = true;
    final initialProgress = _crossfadeProgress;
    _crossfadeDuration = duration;
    _crossfadeClock = Stopwatch()..start();
    if (initialProgress == 0) {
      unawaited(
        () async {
          await standby.setVolume(0);
          if (!_crossfading) return;
          await standby.play();
        }().catchError(_reportError),
      );
    } else {
      unawaited(standby.play().catchError(_reportError));
    }
    final remaining = Duration(
      microseconds: (duration.inMicroseconds * (1 - initialProgress)).round(),
    );
    _crossfadeTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (!_crossfading) {
        timer.cancel();
        return;
      }
      final elapsed = _crossfadeClock?.elapsed ?? Duration.zero;
      _crossfadeProgress =
          (initialProgress + elapsed.inMicroseconds / remaining.inMicroseconds)
              .clamp(0, 1)
              .toDouble();
      unawaited(
        _setCrossfadeVolumes(_crossfadeProgress).catchError(_reportError),
      );
      if (_crossfadeProgress >= 1) {
        timer.cancel();
        _crossfadeTimer = null;
        final next = _preparedIndex;
        if (next != null) {
          unawaited(
            _serialize(() => _promotePrepared(next)).catchError(_reportError),
          );
        }
      }
    });
  }

  Future<void> _transitionTo(int index) async {
    if (_preparedIndex == index && _standbyPlayer != null) {
      await _promotePrepared(index);
    } else {
      await _load(index, startPlaying: true);
    }
  }

  Future<void> _promotePrepared(int index) async {
    final incoming = _standbyPlayer;
    if (incoming == null || _preparedIndex != index) {
      _crossfading = false;
      _crossfadeTimer?.cancel();
      _crossfadeTimer = null;
      await _load(index, startPlaying: _wantPlayback);
      return;
    }
    final outgoing = _player;
    final wasCrossfading = _crossfading;
    _preloadVersion++;
    _preparingIndex = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfadeClock?.stop();
    _crossfading = false;
    _crossfadeProgress = 0;
    if (_wantPlayback) {
      await _setAudioSessionActive(true, force: true);
      if (!wasCrossfading) {
        await incoming.setVolume(_volume);
        if (!incoming.playing) {
          unawaited(incoming.play().catchError(_reportError));
        }
      } else {
        await incoming.setVolume(_volume);
      }
    } else {
      await incoming.pause();
      await incoming.setVolume(_volume);
    }
    await outgoing.pause();
    await outgoing.setVolume(0);
    _player = incoming;
    _standbyPlayer = outgoing;
    _preparedIndex = null;
    _gaplessStartingIndex = null;
    final item = _preparedMediaItem;
    _preparedMediaItem = null;
    _sourceLoaded = true;
    logicalQueue.index = index;
    _lastPosition = incoming.position;
    _resumePosition = incoming.position;
    _indices.add(index);
    if (item != null) {
      mediaItem.add(
        item.copyWith(
          id: 'classipod-current',
          extras: {...?item.extras, 'songId': item.id},
        ),
      );
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _listenToPlayer(incoming);
    _positions.add(incoming.position);
    _durations.add(incoming.duration);
    _playingEvents.add(incoming.playing);
    _speedEvents.add(incoming.speed);
    _volumeEvents.add(_volume);
    _broadcast();
    unawaited(_prepareNext());
  }

  Future<void> _prepareNext() async {
    final standby = _standbyPlayer;
    if (standby == null || !_sourceLoaded || _songs.isEmpty) return;
    final next = logicalQueue.next(automatic: true);
    if (next == _preparedIndex || next == _preparingIndex) return;
    final token = ++_preloadVersion;
    if (next == null) {
      _preparedIndex = null;
      _preparedMediaItem = null;
      _preparingIndex = null;
      await standby.pause();
      return;
    }
    _preparedIndex = null;
    _preparedMediaItem = null;
    _preparingIndex = next;
    _gaplessStartingIndex = null;
    try {
      await standby.pause();
      await standby.setVolume(0);
      if (canPreloadSource?.call(_songs[next]) == false) return;
      final source = resolveSource == null
          ? _songs[next].toAudioSource() as UriAudioSource
          : await resolveSource!(_songs[next]);
      if (token != _preloadVersion || standby != _standbyPlayer) return;
      await standby.setAudioSource(source);
      if (token != _preloadVersion || standby != _standbyPlayer) return;
      _preparedIndex = next;
      _preparedMediaItem = source.tag as MediaItem;
    } catch (error) {
      if (token == _preloadVersion) {
        debugPrint('Could not preload next track: ${error.runtimeType}');
      }
    } finally {
      if (token == _preloadVersion) _preparingIndex = null;
    }
  }

  Future<void> _cancelCrossfade() async {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfadeClock?.stop();
    _crossfading = false;
    _crossfadeProgress = 0;
    _crossfadeDuration = null;
    _gaplessStartingIndex = null;
    final standby = _standbyPlayer;
    if (standby != null) {
      await standby.pause();
      await standby.setVolume(0);
      await _player.setVolume(_volume);
    }
  }

  void _resetQueue({int initialIndex = 0}) {
    final albums = <Object, List<int>>{};
    for (var index = 0; index < _songs.length; index++) {
      final song = _songs[index];
      final Object key =
          (song.albumName?.trim().isNotEmpty ?? false) ||
              song.remoteAlbumId != null
          ? albumIdentityOf(song)
          : index;
      albums.putIfAbsent(key, () => []).add(index);
    }
    for (final album in albums.values) {
      album.sort((a, b) {
        final comparison = compareAlbumTracks(_songs[a], _songs[b]);
        return comparison == 0 ? a.compareTo(b) : comparison;
      });
    }
    logicalQueue.reset(
      _songs.length,
      albums: albums.values.toList(),
      initialIndex: initialIndex,
    );
  }

  Future<void> setSongs(List<MusicMetadata> songs, {bool preload = true}) {
    _restoredSongPending = false;
    _interruptSeek();
    _wantPlayback = false;
    _interruptedByAudioSession = false;
    _cancelRecovery();
    return _serialize(() async {
      _preloadVersion++;
      _preparingIndex = null;
      await _cancelCrossfade();
      final hadSongs = _songs.isNotEmpty;
      if (hadSongs) await player.pause();
      await _standbyPlayer?.pause();
      await _setAudioSessionActive(false);
      _songs = List.unmodifiable(songs);
      _resetQueue();
      _initialPosition = null;
      _lastPosition = Duration.zero;
      if (songs.isEmpty) {
        _error = null;
        if (hadSongs) await player.clearAudioSources();
        await _standbyPlayer?.stop();
        _preparedIndex = null;
        _preparingIndex = null;
        _preparedMediaItem = null;
        _preloadVersion++;
        _sourceLoaded = false;
        mediaItem.add(null);
        _indices.add(null);
        _broadcast();
      } else {
        await _load(0, preload: preload);
      }
    });
  }

  Future<void> restoreSongs(
    List<MusicMetadata> songs, {
    required int index,
    required Duration position,
    bool resetOnFailure = false,
  }) async {
    await setSongs(songs, preload: false);
    if (songs.isEmpty) return;
    await _serialize(() async {
      logicalQueue.index = index;
      _restoredSongPending = resetOnFailure;
      _initialPosition = position;
      _lastPosition = position;
      _indices.add(index);
      _broadcast();
      unawaited(_prepareNext());
    });
  }

  Future<void> select(int index, {bool startPlaying = true}) {
    _restoredSongPending = false;
    if (index < 0 || index >= _songs.length) return Future.value();
    _interruptSeek();
    _wantPlayback = startPlaying;
    _cancelRecovery();
    _sourceVersion++;
    return _serialize(() async {
      if (index < 0 || index >= _songs.length) return;
      _preloadVersion++;
      _preparingIndex = null;
      if (index == _preparedIndex && _standbyPlayer != null) {
        await _cancelCrossfade();
        await _standbyPlayer!.seek(Duration.zero);
        _crossfading = false;
        await _promotePrepared(index);
        return;
      }
      await _cancelCrossfade();
      await _load(index, startPlaying: startPlaying);
    });
  }

  Future<void> reconcileSongs(List<MusicMetadata> songs) async {
    final retainedIds = songs.map((song) => song.identity).toSet();
    final current = _songs.isEmpty ? null : _songs[logicalQueue.index];
    final removedCurrent =
        current != null && !retainedIds.contains(current.identity);
    final removedLoadingSource =
        _loading &&
        _songs.any(
          (song) => song.isSubsonic && !retainedIds.contains(song.identity),
        );
    if (removedCurrent || removedLoadingSource) {
      _interruptSeek();
      _wantPlayback = false;
      _cancelRecovery();
      _sourceVersion++;
      await player.stop();
    }
    await _serialize(() async {
      final identity = _songs.isEmpty
          ? null
          : _songs[logicalQueue.index].identity;
      final nextIndex = songs.indexWhere((song) => song.identity == identity);
      _songs = List.unmodifiable(songs);
      _resetQueue(initialIndex: nextIndex < 0 ? 0 : nextIndex);
      if (nextIndex >= 0) {
        _indices.add(nextIndex);
        unawaited(_prepareNext());
      } else {
        _preloadVersion++;
        _preparingIndex = null;
        await _standbyPlayer?.stop();
        _preparedIndex = null;
        _preparedMediaItem = null;
        _initialPosition = null;
        _lastPosition = Duration.zero;
        await player.stop();
        await player.clearAudioSources();
        _sourceLoaded = false;
        mediaItem.add(null);
        _indices.add(songs.isEmpty ? null : 0);
      }
      _broadcast();
    });
  }

  Future<void> _load(
    int index, {
    bool startPlaying = false,
    bool preload = true,
    bool recovering = false,
    Duration initialPosition = Duration.zero,
  }) async {
    if (!recovering) {
      _cancelRecovery();
      _initialPosition = null;
      _lastPosition = initialPosition;
    }
    _loading = true;
    _preloadVersion++;
    _preparingIndex = null;
    final version = _sourceVersion;
    _error = null;
    try {
      if (_standbyPlayer != null) {
        await _cancelCrossfade();
        await _standbyPlayer!.stop();
        _preparedIndex = null;
      }
      if (!preload) {
        _sourceLoaded = false;
        logicalQueue.index = index;
        _indices.add(index);
        mediaItem.add(null);
        return;
      }
      await player.pause();
      // just_audio_web caches the playlist by ID, which setAudioSource reuses.
      // Release that backend before replacing its source to avoid replaying
      // the first track. https://github.com/ryanheise/just_audio/issues/1513
      if (kIsWeb) await player.stop();
      _sourceLoaded = false;
      // Commit identity before resolution, including failures on another track.
      logicalQueue.index = index;
      _indices.add(index);
      _initialPosition = recovering ? _resumePosition : initialPosition;
      final source = resolveSource == null
          ? _songs[index].toAudioSource() as UriAudioSource
          : await resolveSource!(_songs[index]);
      if (version != _sourceVersion) return;
      final item = source.tag as MediaItem;
      mediaItem.add(
        item.copyWith(
          id: 'classipod-current',
          extras: {...?item.extras, 'songId': item.id},
        ),
      );
      await player.setAudioSource(
        source,
        preload: preload,
        initialPosition: recovering ? _resumePosition : initialPosition,
      );
      if (version != _sourceVersion) return;
      _sourceLoaded = true;
      _initialPosition = null;
      if (recovering) _lastPosition = _resumePosition;
      _cancelRecovery();
      if (startPlaying && _wantPlayback) await _startPlayer();
      unawaited(_prepareNext());
    } catch (error) {
      if (version != _sourceVersion) return;
      _reportError(error);
      throw StateError(_error ?? 'Playback failed');
    } finally {
      _loading = false;
      _broadcast();
    }
  }

  Future<void> _startPlayer() async {
    await _setAudioSessionActive(true, force: true);
    _error = null;
    _broadcast();
    unawaited(player.play().catchError(_reportError));
  }

  @override
  Future<void> play() {
    _wantPlayback = true;
    _interruptedByAudioSession = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    return _serialize(() async {
      if (_songs.isEmpty) return;
      if (_recovering) {
        await _load(logicalQueue.index, startPlaying: true, recovering: true);
        return;
      }
      if (!_sourceLoaded) {
        await _load(
          logicalQueue.index,
          startPlaying: true,
          initialPosition: _initialPosition ?? Duration.zero,
        );
        return;
      }
      if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
        _lastPosition = Duration.zero;
      }
      if (_crossfading && _standbyPlayer != null) {
        final duration = _crossfadeDuration;
        if (duration != null) _startCrossfade(duration);
      } else if (_gaplessStartingIndex == _preparedIndex) {
        unawaited(_standbyPlayer?.play().catchError(_reportError));
      }
      if (_preparedIndex == null) unawaited(_prepareNext());
      await _startPlayer();
    });
  }

  @override
  Future<void> pause() {
    _interruptSeek();
    _wantPlayback = false;
    _interruptedByAudioSession = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    return _serialize(() async {
      await player.pause();
      if (_crossfading) {
        _crossfadeTimer?.cancel();
        _crossfadeTimer = null;
        _crossfadeClock?.stop();
      }
      await _standbyPlayer?.pause();
      await _setAudioSessionActive(false);
      _broadcast();
    });
  }

  @override
  Future<void> stop() {
    _interruptSeek();
    _wantPlayback = false;
    _interruptedByAudioSession = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    _sourceVersion++;
    return _serialize(() async {
      _preloadVersion++;
      _preparingIndex = null;
      await _cancelCrossfade();
      await player.stop();
      await _standbyPlayer?.stop();
      await _setAudioSessionActive(false);
      _preparedIndex = null;
      _preparedMediaItem = null;
      _broadcast();
    });
  }

  @override
  Future<void> seek(Duration position) {
    _interruptSeek();
    final interrupted = Completer<void>();
    _pendingSeek = interrupted;
    return _serialize(() async {
      try {
        if (interrupted.isCompleted) return;
        if (_crossfading) await _cancelCrossfade();
        _lastPosition = position;
        _seekTarget = position;
        if (_recovering) {
          _resumePosition = position;
          _broadcast();
        } else if (!_sourceLoaded) {
          _initialPosition = position;
          _broadcast();
        } else {
          await Future.any<void>([player.seek(position), interrupted.future]);
        }
      } catch (error) {
        if (!interrupted.isCompleted) _reportError(error);
      } finally {
        if (identical(_pendingSeek, interrupted)) {
          _pendingSeek = null;
          _seekTarget = null;
        }
      }
    });
  }

  @override
  Future<void> skipToNext() {
    final next = logicalQueue.next();
    return next == null
        ? Future.value()
        : select(next, startPlaying: _wantPlayback);
  }

  @override
  Future<void> skipToPrevious() {
    if ((_sourceLoaded && !_recovering ? player.position : displayPosition) >
        const Duration(seconds: 3)) {
      return seek(Duration.zero);
    }
    final previous = logicalQueue.previous();
    return previous == null
        ? Future.value()
        : select(previous, startPlaying: _wantPlayback);
  }

  @override
  Future<void> skipToQueueItem(int index) => select(index);

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    if (_crossfading || _gaplessStartingIndex != null) {
      await _cancelCrossfade();
    }
    logicalQueue.loopMode = switch (repeatMode) {
      AudioServiceRepeatMode.one => LoopMode.one,
      AudioServiceRepeatMode.all ||
      AudioServiceRepeatMode.group => LoopMode.all,
      AudioServiceRepeatMode.none => LoopMode.off,
    };
    unawaited(_prepareNext());
    _broadcast();
    onCheckpoint?.call();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    if (_crossfading || _gaplessStartingIndex != null) {
      await _cancelCrossfade();
    }
    logicalQueue.setShuffle(PlaybackShuffleMode.fromAudioService(shuffleMode));
    unawaited(_prepareNext());
    _broadcast();
    onCheckpoint?.call();
  }

  void _reportError(Object error) {
    if (_restoredSongPending && onRestoreFailure != null) {
      _restoredSongPending = false;
      _sourceVersion++;
      _wantPlayback = false;
      _cancelRecovery();
      _interruptSeek();
      _sourceLoaded = false;
      _initialPosition = null;
      _lastPosition = Duration.zero;
      _error = null;
      onRestoreFailure!();
      _broadcast();
      return;
    }
    final remote = _songs.isNotEmpty && _songs[logicalQueue.index].isSubsonic;
    final message = error.toString().toLowerCase();
    final blockedHttp =
        message.contains('cleartext') ||
        message.contains('http playback is blocked') ||
        message.contains('app transport security');
    final connectionFailed =
        remote &&
        !blockedHttp &&
        ((error is PlayerException &&
                error.code == 0 &&
                message.contains('source error')) ||
            message.contains('connectexception') ||
            message.contains('failed to connect') ||
            message.contains('socketexception') ||
            message.contains('unknownhost') ||
            message.contains('failed host lookup') ||
            message.contains('network is unreachable') ||
            message.contains('network request failed') ||
            message.contains('network connection was lost') ||
            message.contains('internet connection appears to be offline') ||
            message.contains('timed out') ||
            message.contains('connection reset') ||
            message.contains('server connection lost') ||
            RegExp(r'(response code|status code|http)[^0-9]*5[0-9]{2}')
                .hasMatch(message) ||
            (error is PlayerException &&
                [-1001, -1003, -1004, -1005, -1009].contains(error.code)));
    _errorCode = connectionFailed ? serverConnectionErrorCode : 1;
    _error = connectionFailed
        ? 'Server connection lost. Reconnecting…'
        : blockedHttp
        ? 'HTTP playback is blocked by platform security. '
              'Use an HTTPS server URL in Library Settings.'
        : remote
        ? 'Subsonic playback failed. Check your connection '
              'and sign in from Library Settings.'
        : error.toString();
    if (connectionFailed) {
      if (!_recovering) {
        if (_seekTarget != null || _initialPosition != null) {
          _lastPosition = _seekTarget ?? _initialPosition!;
        } else if (player.position > _lastPosition) {
          _lastPosition = player.position;
        }
        _resumePosition = _lastPosition;
      }
      _recovering = true;
      _sourceLoaded = false;
      _scheduleRetry();
    } else {
      _cancelRecovery();
    }
    _interruptSeek();
    _broadcast();
  }

  void _broadcast() {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          (_recovering ? _wantPlayback : player.playing)
              ? MediaControl.pause
              : MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: _recovering
            ? (_wantPlayback
                  ? AudioProcessingState.buffering
                  : AudioProcessingState.ready)
            : _error != null
            ? AudioProcessingState.error
            : switch (player.processingState) {
                ProcessingState.idle => AudioProcessingState.idle,
                ProcessingState.loading => AudioProcessingState.loading,
                ProcessingState.buffering => AudioProcessingState.buffering,
                ProcessingState.ready => AudioProcessingState.ready,
                ProcessingState.completed => AudioProcessingState.completed,
              },
        errorCode: _recovering || _error == null ? null : _errorCode,
        errorMessage: _recovering ? null : _error,
        playing: _recovering ? _wantPlayback : player.playing,
        updatePosition: displayPosition,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
        repeatMode: switch (logicalQueue.loopMode) {
          LoopMode.off => AudioServiceRepeatMode.none,
          LoopMode.one => AudioServiceRepeatMode.one,
          LoopMode.all => AudioServiceRepeatMode.all,
        },
        shuffleMode: logicalQueue.shuffleMode.audioServiceMode,
      ),
    );
  }

  Future<void> dispose() async {
    onCheckpoint?.call();
    onCheckpoint = null;
    onRestoreFailure = null;
    _disposed = true;
    _interruptSeek();
    _wantPlayback = false;
    _sourceVersion++;
    _preloadVersion++;
    _preparingIndex = null;
    _cancelRecovery();
    _crossfadeTimer?.cancel();
    _crossfadeClock?.stop();
    await _standbyPlayer?.stop();
    await _standbyPlayer?.dispose();
    await _setAudioSessionActive(false);
    await _audioSessionSetup;
    for (final subscription in _audioSessionSubscriptions) {
      await subscription.cancel();
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _indices.close();
    await _positions.close();
    await _durations.close();
    await _playingEvents.close();
    await _speedEvents.close();
    await _volumeEvents.close();
  }
}
