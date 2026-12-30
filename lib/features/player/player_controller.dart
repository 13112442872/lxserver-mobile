import 'dart:async';

import 'playback_mode.dart';
import 'playback_resume.dart';
import 'sleep_timer.dart';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../../core/lx_api.dart';
import 'lyrics.dart';
import 'quality.dart';
import 'playback_cache.dart';
import '../local_media/local_media_controller.dart';
import '../local_media/audio_transfer.dart';

class PlayerController extends ChangeNotifier {
  PlayerController(
    this.api,
    this.onUnauthorized, {
    this.onQualityChanged,
    this.onModeChanged,
    PlaybackCache? cache,
    this.serverQualities,
    this.localMedia,
    this.createAudio,
    DateTime Function()? now,
  }) : cache = cache ?? PlaybackCache() {
    sleepTimer = SleepTimer(pause: _sleep, setGain: _setGain, now: now);
  }
  final AudioPlayer Function()? createAudio;
  late final SleepTimer sleepTimer;
  bool get loading => resolving || changingQuality;
  bool get canPause => playing || loading;
  MusicSource? get audioPlatform => _resource?.audioPlatform;
  final PlaybackCache cache;
  final LocalMediaController? localMedia;
  final CachedAudioProxy _cacheProxy = CachedAudioProxy();
  final LxApi api;
  final Iterable<String> Function(Song)? serverQualities;
  void refreshQualityAvailability() => notifyListeners();
  Iterable<String> get _verifiedQualities => [
    ?reportedQuality,
    if (current != null) ...?serverQualities?.call(current!),
    if (current != null) ...?localMedia?.folders(current!).keys,
  ];
  List<AudioQuality> get knownQualityOptions => current == null
      ? []
      : QualityPolicy.knownOptions(current!, verified: _verifiedQualities);
  List<AudioQuality> get unverifiedQualityOptions => current == null
      ? []
      : QualityPolicy.unverifiedOptions(current!, verified: _verifiedQualities);
  final VoidCallback onUnauthorized;
  final Future<void> Function(String)? onQualityChanged;
  String preferredQuality = 'flac';
  String? rememberedQuality(Session session, Song song) => cache.successful(
    cache.scope(session),
    song,
    preference: preferredQuality,
  );
  String _playbackPreference = 'flac';
  Future<void> setPreferredQuality(String value) async {
    if (AudioQuality.find(value) == null || value == preferredQuality) return;
    preferredQuality = value;
    notifyListeners();
    try {
      await onQualityChanged?.call(value);
    } catch (_) {
      throw const ApiFailure('首选音质已修改，但未能保存到本机');
    }
  }

  String? requestedQuality;
  String? reportedQuality;
  String? qualityNotice;
  bool changingQuality = false;
  String? qualityTarget;
  bool qualityFailed = false;
  PlaybackResource? _resource;
  String get qualityLabel => AudioQuality.labelOf(reportedQuality);
  List<AudioQuality> get qualityOptions =>
      current == null ? [] : QualityPolicy.selectable(current!);
  void restoreQuality(String? value) {
    preferredQuality = AudioQuality.find(value)?.id ?? 'flac';
  }

  void _applyResource(PlaybackResource resource) {
    _resource = resource;
    requestedQuality = resource.requestedQuality;
    reportedQuality = AudioQuality.find(resource.reportedQuality)?.id;
    if (resource.localFile) qualityNotice = null;
    final session = _session;
    final song = current;
    if (session != null && song != null) {
      localMedia?.confirmPlayback(session, song, resource.requestedQuality);
    }
    if (!resource.localFile && requestedQuality != _playbackPreference) {
      qualityNotice = '请求音质不可用，已使用${AudioQuality.labelOf(requestedQuality)}';
    }
    unawaited(loadLyrics());
    if (reportedQuality == null) {
      qualityNotice = '已请求${AudioQuality.labelOf(requestedQuality)}，服务器未确认音质';
    }
    final platform = resource.audioPlatform;
    if (platform != null && platform != song?.source) {
      qualityNotice = [?qualityNotice, '音频来自${platform.label}'].join(' · ');
    }
  }

  AudioPlayer? _audio;
  ProcessingState get processingState =>
      _audio?.processingState ?? ProcessingState.idle;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<Song> _queue = [];
  List<Song> get queue => List.unmodifiable(_queue);
  int index = -1;
  PlaybackMode mode = PlaybackMode.order;
  final Future<void> Function(String)? onModeChanged;
  void restoreMode(String? value) {
    mode =
        PlaybackMode.values.where((m) => m.name == value).firstOrNull ??
        PlaybackMode.order;
  }

  bool _advancing = false;
  bool _needsResume = false;
  PlaybackSnapshot? snapshot(Session session) => current == null
      ? null
      : PlaybackSnapshot(
          scope: PlaybackSnapshot.scopeFor(session),
          songs: queue,
          index: index,
          position: position,
          duration: duration,
          quality: requestedQuality,
          reportedQuality: reportedQuality,
        );
  void restorePlayback(Session session, PlaybackSnapshot state) {
    if (state.scope != PlaybackSnapshot.scopeFor(session)) return;
    _oneTimeSource = null;
    _session = session;
    _queue
      ..clear()
      ..addAll(state.songs);
    index = state.index;
    position = state.position;
    duration = state.duration;
    requestedQuality = state.quality;
    reportedQuality = state.reportedQuality;
    _playbackPreference = state.quality ?? preferredQuality;
    playing = false;
    _needsResume = true;
    notifyListeners();
  }

  void setMode(PlaybackMode value) {
    mode = value;
    unawaited(
      onModeChanged?.call(value.name).catchError((Object _) {}) ??
          Future.value(),
    );
    notifyListeners();
  }

  bool get canNext => nextQueueIndex(mode, index, _queue.length) != null;
  bool get canPrevious =>
      index > 0 || (mode != PlaybackMode.order && _queue.isNotEmpty);
  Song? _oneTimeSource;
  Song? get current => index >= 0 && index < _queue.length
      ? _oneTimeSource ?? _queue[index]
      : null;
  Session? _session;
  bool resolving = false;
  bool playing = false;
  bool _wantsAudio = false;
  final _brokenStreams = <(MusicSource, String)>{};

  // A decoder can fail after setUrl succeeded. Resume at the last position,
  // never retry a failed platform/tier in this play, and never revive a pause.
  bool _recoverStream() {
    final song = current, session = _session, quality = requestedQuality;
    if (!_wantsAudio ||
        song == null ||
        session == null ||
        quality == null ||
        song.alternates.isEmpty ||
        loading ||
        _needsResume) {
      return false;
    }
    final platform = audioPlatform ?? song.source;
    if (!_brokenStreams.add((platform, quality))) return false;
    cache.invalidateUrl(cache.scope(session), song, quality);
    unawaited(
      play(
        session,
        song,
        queueEntry: _queue[index],
        quality: quality,
        resumePosition: position,
        recoverStream: true,
      ),
    );
    return true;
  }

  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  String? error;
  int _generation = 0;
  int _lyricVersion = 0;
  Lyrics lyrics = const Lyrics([], '');
  bool loadingLyrics = false;
  String? lyricError;

  Future<void> loadLyrics() async {
    final session = _session;
    final song = current;
    if (session == null || song == null) return;
    final version = ++_lyricVersion;
    loadingLyrics = true;
    lyricError = null;
    lyrics = const Lyrics([], '');
    notifyListeners();
    try {
      final data =
          await (localMedia?.lyrics(
                session,
                song,
                kind: _resource?.downloadedFile == true
                    ? LocalLyricsKind.download
                    : LocalLyricsKind.cache,
              ) ??
              api.lyrics(session, song));
      if (version != _lyricVersion) return;
      lyrics = Lyrics.parse(data);
    } on ApiFailure catch (e) {
      if (version != _lyricVersion) return;
      lyricError = e.message;
      if (e.unauthorized) onUnauthorized();
    } catch (_) {
      if (version == _lyricVersion) lyricError = '歌词暂时无法加载';
    } finally {
      if (version == _lyricVersion) {
        loadingLyrics = false;
        notifyListeners();
      }
    }
  }

  double _volume = 1;
  bool _fading = false;
  void _setGain(double gain) {
    final player = _audio;
    if (player != null && !_fading) _volume = player.volume;
    _fading = gain < 1;
    if (player != null) {
      unawaited(player.setVolume(_volume * gain).catchError((Object _) {}));
    }
  }

  void _sleep() {
    if (loading) {
      unawaited(_cancelLoad());
    } else if (_audio != null && !_needsResume) {
      unawaited(_pause());
    }
  }

  Future<void> _pause() async {
    _wantsAudio = false;
    final generation = _generation;
    playing = false;
    try {
      await _audio?.pause();
    } catch (_) {
      if (generation != _generation) return;
      error = '暂停失败，请重试';
    }
    if (generation == _generation) notifyListeners();
  }

  Future<void> _cancelLoad() async {
    _wantsAudio = false;
    ++_generation;
    ++_lyricVersion;
    loadingLyrics = false;
    resolving = changingQuality = playing = false;
    qualityFailed = false;
    error = qualityNotice = qualityTarget = null;
    _needsResume = true;
    _resource = null;
    final generation = _generation;
    final detached = _detach();
    notifyListeners();
    await detached;
    if (generation == _generation) await _release();
  }

  // Never reuse a decoder across track requests: late state, position and
  // error events from an interrupted native load carry no request identifier.
  Future<void> _detach() async {
    final old = _audio;
    _audio = null;
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    _cacheProxy.clear();
    if (old != null) {
      if (!_fading) _volume = old.volume;
      try {
        await old.stop();
      } catch (_) {
        // Disposing still releases a decoder interrupted during preparation.
      }
      await old.dispose().catchError((Object _) {});
    }
  }

  // LocalMediaController has one transfer slot. If an old open is still
  // pending, the new decoder streams directly instead of waiting for HTTP.
  bool _preparing = false;
  Future<void> _released = Future.value();
  Future<void> _release({AudioTransfer? only}) {
    return _released = _released
        .then((_) async {
          await localMedia?.releasePlayback(only: only);
        })
        .catchError((Object _) {});
  }

  AudioPlayer get audio {
    if (_audio != null) return _audio!;
    final player = _audio = createAudio?.call() ?? AudioPlayer();
    if (_volume != 1 || _fading) {
      unawaited(
        player.setVolume(_volume * sleepTimer.gain).catchError((Object _) {}),
      );
    }
    _subscriptions.add(
      player.playerStateStream.listen((state) {
        if (player != _audio || _needsResume) return;
        playing = state.playing;
        if (state.processingState == ProcessingState.completed &&
            state.playing &&
            !resolving &&
            !_advancing) {
          unawaited(_completed());
        }
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.positionStream.listen((value) {
        if (player != _audio || resolving || _needsResume) return;
        position = value;
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.durationStream.listen((value) {
        if (player != _audio || _needsResume || value == null) return;
        duration = value;
        notifyListeners();
      }),
    );
    _subscriptions.add(
      player.errorStream.listen((_) {
        // setUrl failures are handled by the fallback loop. Don't flash an error mid-retry.
        if (player != _audio || loading || _needsResume || current == null) {
          return;
        }
        final song = current;
        final session = _session;
        if (song != null && session != null && requestedQuality != null) {
          cache.invalidateUrl(cache.scope(session), song, requestedQuality!);
        }
        if (_recoverStream()) return;
        _wantsAudio = false;
        error = '音频加载失败，请重试或切换平台';
        playing = false;
        notifyListeners();
      }),
    );
    return player;
  }

  Future<void> play(
    Session session,
    Song song, {
    List<Song>? songs,
    Song? queueEntry,
    bool recoverStream = false,
    String? quality,
    Duration? resumePosition,
  }) async {
    if (sleepTimer.active && sleepTimer.check()) return;
    if (!recoverStream) _brokenStreams.clear();
    _wantsAudio = false;
    final previousDuration = duration;
    _advancing = false;
    playing = false;
    _needsResume = false;
    _session = session;
    _playbackPreference =
        quality ??
        cache.successful(
          cache.scope(session),
          song,
          preference: preferredQuality,
        ) ??
        preferredQuality;
    if (songs != null) {
      _queue
        ..clear()
        ..addAll(songs);
    }
    final entry = queueEntry ?? song;
    index = _queue.indexWhere((s) => s.id == entry.id);
    _oneTimeSource = queueEntry == null ? null : song;
    if (index < 0) {
      _queue.add(entry);
      index = _queue.length - 1;
    }
    final generation = ++_generation;
    final cacheScope = cache.scope(session);
    changingQuality = false;
    qualityTarget = null;
    qualityFailed = false;
    requestedQuality = QualityPolicy.initial(song, preferredQuality);
    reportedQuality = null;
    _resource = null;
    qualityNotice = requestedQuality == preferredQuality
        ? null
        : '当前平台使用${AudioQuality.labelOf(requestedQuality)}，首选${AudioQuality.labelOf(preferredQuality)}';
    resolving = true;
    error = null;
    position = resumePosition ?? Duration.zero;
    duration = resumePosition == null ? Duration.zero : previousDuration;
    final detached = _detach();
    unawaited(loadLyrics());
    try {
      await detached;
      if (generation != _generation) return;
      await _release();
      if (generation != _generation) return;
      final folders = localMedia?.folders(song);
      final downloads =
          folders?.entries
              .where((entry) => entry.value == LocalLyricsKind.download.folder)
              .map((entry) => entry.key)
              .toSet() ??
          <String>{};
      final resource = await loadWithQualityFallback(
        recoverPlaybackConnection: true,
        failedStreams: Set.of(_brokenStreams),
        preferredLocalQualities: quality == null
            ? {
                preferredQuality,
                ...QualityPolicy.priority,
                ...downloads,
              }.where(downloads.contains)
            : const [],
        localFile: (q) =>
            localMedia?.localResource(session, song, q) ?? Future.value(),
        serverCache: (quality) => api.cachedPlayback(session, song, quality),
        resolveMember: (item, quality, excluded) =>
            api.resolveMember(session, item, quality, excluded),
        resolveFromSources: (quality, excluded) => api.resolvePlayback(
          session,
          song,
          quality: quality,
          excludeApiSources: excluded,
        ),
        cache: cache,
        scope: cacheScope,
        song: song,
        preference: quality ?? preferredQuality,
        respectMetadata: quality == null,
        resolve: (quality) =>
            api.resolvePlayback(session, song, quality: quality),
        load: (resource) async {
          // Never send LX credentials to a third-party audio CDN.
          await _loadResource(
            generation,
            session,
            song,
            resource,
            initialPosition: resumePosition,
          );
        },
        isCurrent: () =>
            generation == _generation && cache.scope(session) == cacheScope,
        onAttempt: (quality) {
          if (generation != _generation) return;
          qualityTarget = quality;
          requestedQuality = quality;
          qualityNotice = '正在尝试${AudioQuality.labelOf(quality)}';
          notifyListeners();
        },
      );
      if (resource == null || generation != _generation) {
        if (generation == _generation) {
          qualityNotice = null;
          error = '音源配置已更新，请重新播放';
        }
        return;
      }
      qualityNotice = null;
      error = null;
      _applyResource(resource);
      _start(generation);
    } on ApiFailure catch (e) {
      if (generation != _generation) return;
      error = e.message;
      if (e.unauthorized) onUnauthorized();
    } catch (_) {
      if (generation == _generation) error = '无法播放这首歌，请重试或切换平台';
    } finally {
      if (generation == _generation) {
        resolving = false;
        if (error != null && resumePosition != null) {
          position = resumePosition;
          duration = previousDuration;
          _needsResume = true;
        }
        notifyListeners();
      }
    }
  }

  Future<void> retryPreferredQuality() async {
    await changeQuality(preferredQuality, retry: true, remember: true);
  }

  Future<void> changeQuality(
    String value, {
    bool retry = true,
    bool remember = false,
  }) async {
    final session = _session;
    final song = current;
    if (session == null ||
        song == null ||
        resolving ||
        changingQuality ||
        (!qualityOptions.any((v) => v.id == value) &&
            value != preferredQuality)) {
      return;
    }
    final generation = ++_generation;
    final cacheScope = cache.scope(session);
    if (retry && remember) cache.forget(cacheScope, song);
    final previousPreference = _playbackPreference;
    _playbackPreference = value;
    changingQuality = true;
    qualityTarget = value;
    qualityFailed = false;
    error = null;
    qualityNotice = null;
    notifyListeners();
    final previousResource = _resource;
    var replacedAudio = false;
    var resume = false;
    var savedPosition = position;
    try {
      if (generation != _generation) return;
      final resource = await loadWithQualityFallback(
        localFile: (q) =>
            localMedia?.localResource(session, song, q) ?? Future.value(),
        localFirst: false,
        serverCache: (quality) => api.cachedPlayback(session, song, quality),
        resolveMember: (item, quality, excluded) =>
            api.resolveMember(session, item, quality, excluded),
        resolveFromSources: (quality, excluded) => api.resolvePlayback(
          session,
          song,
          quality: quality,
          excludeApiSources: excluded,
        ),
        cache: remember ? cache : null,
        scope: cacheScope,
        respectMetadata: false,
        exactQuality: !remember,
        song: song,
        preference: value,
        resolve: (quality) =>
            api.resolvePlayback(session, song, quality: quality),
        load: (resource) async {
          if (generation != _generation) throw TransferCancelled();
          if (!replacedAudio) {
            savedPosition = position;
            resume = playing;
          }
          resolving = true;
          replacedAudio = true;
          notifyListeners();
          await _loadResource(
            generation,
            session,
            song,
            resource,
            initialPosition: savedPosition,
          );
        },
        isCurrent: () =>
            generation == _generation && cache.scope(session) == cacheScope,
        onAttempt: (quality) {
          if (generation != _generation) return;
          qualityTarget = quality;
          qualityNotice = '正在尝试${AudioQuality.labelOf(quality)}';
          notifyListeners();
        },
      );
      if (resource == null || generation != _generation) {
        if (generation == _generation) qualityNotice = '音源配置已更新，请重新尝试';
        return;
      }
      qualityNotice = null;
      _applyResource(resource);
      if (generation != _generation) return;
      cache.success(cacheScope, song, resource, preference: preferredQuality);
      _needsResume = false;
      error = null;
      if (resume) {
        _start(generation);
      } else {
        await audio.pause();
      }
    } catch (e) {
      if (generation != _generation) return;
      _playbackPreference = previousPreference;
      if (e is ApiFailure && e.unauthorized) {
        onUnauthorized();
        return;
      }
      qualityFailed = true;
      qualityNotice = e is ApiFailure
          ? '${e.message}${previousResource == null ? '' : '，保持原音质'}'
          : '音频加载失败';
      if (replacedAudio) {
        try {
          if (previousResource == null) throw StateError('No previous audio');
          await _loadResource(
            generation,
            session,
            song,
            previousResource,
            initialPosition: savedPosition,
          );
          if (generation != _generation) return;
          _applyResource(previousResource);
          if (generation != _generation) return;
          if (remember &&
              cache.scope(session) == cacheScope &&
              QualityPolicy.attempts(
                song,
                preferredQuality,
                respectMetadata: false,
              ).contains(previousResource.requestedQuality)) {
            cache.success(
              cacheScope,
              song,
              previousResource,
              preference: preferredQuality,
            );
          }
          error = null;
          qualityNotice = '切换音质失败，已恢复原音频';
          if (resume) {
            _start(generation);
          } else {
            await audio.pause();
          }
        } catch (_) {
          if (generation == _generation) {
            error = '切换失败，请重新播放';
            qualityNotice = null;
          }
        }
      }
    } finally {
      if (generation == _generation) {
        changingQuality = false;
        resolving = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadResource(
    int generation,
    Session session,
    Song song,
    PlaybackResource r, {
    Duration? initialPosition,
  }) async {
    void check() {
      if (generation != _generation ||
          (sleepTimer.active && sleepTimer.check())) {
        throw TransferCancelled();
      }
    }

    check();
    if (_audio != null) {
      await _detach();
      check();
      await _release();
      check();
    }
    if (r.localFile) {
      try {
        await localMedia?.pin(session, song, r.requestedQuality);
        check();
        await audio.setAudioSource(
          AudioSource.uri(r.url),
          initialPosition: initialPosition,
        );
      } catch (_) {
        if (generation == _generation) {
          await localMedia?.invalidate(session, song, r.requestedQuality);
        }
        rethrow;
      }
      return;
    }
    AudioTransfer? transfer;
    try {
      if (!_preparing) {
        _preparing = true;
        try {
          transfer = await localMedia?.prepareCache(
            session,
            song,
            r,
            current: () => generation == _generation,
          );
          check();
        } finally {
          _preparing = false;
        }
      }
      if (transfer == null) {
        await audio.setUrl(r.url.toString(), initialPosition: initialPosition);
        return;
      }
      final uri = await _cacheProxy.add(transfer);
      check();
      await audio.setAudioSource(
        AudioSource.uri(uri),
        initialPosition: initialPosition,
      );
      check();
      await localMedia?.acceptCache(session, song, r, transfer);
    } catch (e) {
      if (generation == _generation || transfer != null) {
        await _release(only: transfer);
      }
      check();
      if (e is ApiFailure && e.kind == FailureKind.storage) {
        await audio.setUrl(r.url.toString(), initialPosition: initialPosition);
      } else {
        rethrow;
      }
    }
  }

  void _start(int generation) {
    if (generation != _generation ||
        (sleepTimer.active && sleepTimer.check())) {
      return;
    }
    playing = true;
    _wantsAudio = true;
    unawaited(
      audio.play().catchError((Object _) {
        if (generation == _generation && playing) {
          if (_recoverStream()) return;
          _wantsAudio = false;
          playing = false;
          error = '播放失败，请重试';
          notifyListeners();
        }
      }),
    );
  }

  Future<void> toggle() async {
    if (current == null) return;
    if (loading) return _cancelLoad();
    if (sleepTimer.active && sleepTimer.check()) return;
    if (_needsResume && _session != null) {
      await play(
        _session!,
        current!,
        quality: requestedQuality,
        queueEntry: _oneTimeSource == null ? null : _queue[index],
        resumePosition: position,
      );
      return;
    }
    if (error != null && _session != null) {
      await play(
        _session!,
        current!,
        queueEntry: _oneTimeSource == null ? null : _queue[index],
      );
      return;
    }
    if (playing) return _pause();
    _start(_generation);
    notifyListeners();
  }

  Future<void> next() async {
    final target = nextQueueIndex(mode, index, _queue.length);
    if (_session != null && target != null) {
      await play(_session!, _queue[target]);
    }
  }

  Future<void> previous() async {
    if (_session == null || !canPrevious) return;
    final target = mode == PlaybackMode.random
        ? nextQueueIndex(mode, index, _queue.length)!
        : index > 0
        ? index - 1
        : _queue.length - 1;
    await play(_session!, _queue[target]);
  }

  Future<void> _completed() async {
    final generation = _generation;
    _advancing = true;
    try {
      if (sleepTimer.active) {
        if (sleepTimer.check()) return;
        if (sleepTimer.atEnd) {
          sleepTimer.cancel();
          if (loading) {
            await _cancelLoad();
          } else {
            await _pause();
          }
          if (generation == _generation) await seek(Duration.zero);
          return;
        }
      }
      final target = nextQueueIndex(
        mode,
        index,
        _queue.length,
        completed: true,
      );
      if (target != null && _session != null) {
        await play(_session!, _queue[target]);
      } else {
        if (loading) {
          await _cancelLoad();
        } else {
          await _pause();
        }
        if (generation == _generation) await seek(Duration.zero);
      }
    } finally {
      if (generation == _generation) _advancing = false;
    }
  }

  Future<void> select(int value) async {
    if (_session != null) await play(_session!, _queue[value]);
  }

  void enqueue(Session session, Song song) {
    enqueueAll(session, [song]);
  }

  void enqueueAll(Session session, Iterable<Song> songs) {
    _session = session;
    final ids = _queue.map((s) => s.id).toSet();
    _queue.addAll(songs.where((s) => ids.add(s.id)));
    notifyListeners();
  }

  int enqueueNext(Session session, Iterable<Song> songs) {
    final active = current == null ? null : _queue[index];
    final chosen = <String, Song>{};
    for (final song in songs) {
      if (song.id != active?.id && song.id != _oneTimeSource?.id) {
        chosen.putIfAbsent(song.id, () => song);
      }
    }
    if (chosen.isEmpty) return 0;
    _session = session;
    _queue.removeWhere((song) => chosen.containsKey(song.id));
    index = active == null
        ? -1
        : _queue.indexWhere((song) => song.id == active.id);
    _queue.insertAll(index < 0 ? 0 : index + 1, chosen.values);
    if (active == null) {
      restorePlayback(
        session,
        PlaybackSnapshot(
          scope: PlaybackSnapshot.scopeFor(session),
          songs: List.of(_queue),
          index: 0,
          position: Duration.zero,
          duration: Duration.zero,
        ),
      );
    } else {
      notifyListeners();
    }
    return chosen.length;
  }

  Future<void> remove(int value) async {
    if (value < 0 || value >= _queue.length) return;
    if (sleepTimer.active && sleepTimer.check()) return;
    final wasCurrent = value == index;
    _queue.removeAt(value);
    if (wasCurrent) {
      if (_queue.isEmpty) {
        await reset();
      } else if (_session != null) {
        await play(_session!, _queue[value.clamp(0, _queue.length - 1)]);
      }
    } else {
      if (value < index) index--;
      notifyListeners();
    }
  }

  Future<void> seek(Duration value) async {
    if (_needsResume) {
      position = Duration(
        milliseconds: value.inMilliseconds.clamp(
          0,
          duration.inMilliseconds > 0
              ? duration.inMilliseconds
              : value.inMilliseconds,
        ),
      );
      notifyListeners();
      return;
    }
    if (resolving) return;
    final generation = _generation;
    try {
      await _audio?.seek(value);
    } catch (_) {
      if (generation != _generation) return;
      error = '暂时无法调整进度';
      notifyListeners();
    }
  }

  Future<void> reset() async {
    _needsResume = false;
    ++_generation;
    _oneTimeSource = null;
    _wantsAudio = false;
    cache.clear();
    ++_lyricVersion;
    lyrics = const Lyrics([], '');
    loadingLyrics = false;
    lyricError = null;
    resolving = false;
    _session = null;
    _queue.clear();
    index = -1;
    error = null;
    requestedQuality = null;
    qualityTarget = null;
    qualityFailed = false;
    reportedQuality = null;
    qualityNotice = null;
    changingQuality = false;
    _resource = null;
    playing = false;
    position = Duration.zero;
    duration = Duration.zero;
    final generation = _generation;
    final detached = _detach();
    sleepTimer.cancel();
    notifyListeners();
    await detached;
    if (generation == _generation) await _release();
  }

  @override
  void dispose() {
    ++_generation;
    ++_lyricVersion;
    sleepTimer.dispose();
    unawaited(_detach());
    unawaited(_cacheProxy.close());
    super.dispose();
  }
}
