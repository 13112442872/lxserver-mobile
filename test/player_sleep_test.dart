import 'dart:async';

import 'package:audio_service/audio_service.dart' show MediaControl;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lxserver_mobile/core/lx_api.dart';
import 'package:lxserver_mobile/features/player/playback_mode.dart';
import 'package:lxserver_mobile/features/player/player_controller.dart';
import 'package:lxserver_mobile/features/player/player_controls.dart';
import 'package:lxserver_mobile/features/player/sleep_timer.dart';
import 'package:lxserver_mobile/features/player/sleep_timer_sheet.dart';
import 'package:lxserver_mobile/features/player/system_audio_handler.dart';

final _session = Session(
  Uri.parse('https://fixture.test'),
  'fixture',
  'fixture',
);
final _songs = [
  for (final id in ['a', 'b', 'c'])
    Song({'songmid': id, 'name': id}, MusicSource.wy),
];

class _Api extends LxApi {
  final waiting = <Song, Completer<void>>{};
  final requested = <Song>[];
  final platforms = <MusicSource>[];
  @override
  Future<PlaybackResource> resolveMember(
    Session session,
    Song member,
    String quality,
    List<String> excluded,
  ) async {
    platforms.add(member.source);
    return PlaybackResource(
      Uri.parse('https://fixture.test/audio'),
      quality,
      quality,
      audioPlatform: member.source,
    );
  }

  @override
  Future<Map<String, dynamic>> lyrics(Session s, Song song) async => {};
  @override
  Future<PlaybackResource?> cachedPlayback(
    Session s,
    Song song,
    String quality,
  ) async {
    requested.add(song);
    await waiting[song]?.future;
    return PlaybackResource(
      Uri.parse('https://fixture.test/${song.name}'),
      quality,
      quality,
    );
  }
}

class _BrokenStream extends Fake implements PlayerException {}

class _Decoder extends Fake implements AudioPlayer {
  final states = StreamController<PlayerState>.broadcast();
  final ready = Completer<void>();
  int plays = 0, pauses = 0;
  Duration? initial;
  @override
  double volume = .8;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<PlayerException> get errorStream => errors.stream;
  final errors = StreamController<PlayerException>.broadcast();
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Future<void> play() async {
    plays++;
  }

  @override
  Future<void> pause() async {
    pauses++;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await errors.close();
    await states.close();
  }

  @override
  Future<void> setVolume(double value) async {
    volume = value;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {}
  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    initial = initialPosition;
    await ready.future;
    return const Duration(minutes: 3);
  }
}

void main() {
  late DateTime now;
  late PlayerController player;
  late _Api api;
  late List<_Decoder> decoders;
  late bool hold;
  setUp(() {
    now = DateTime(2026, 12, 31, 23, 10);
    api = _Api();
    decoders = [];
    hold = false;
    player = PlayerController(
      api,
      () => fail('stale unauthorized'),
      now: () => now,
      createAudio: () {
        final decoder = _Decoder();
        if (!hold) decoder.ready.complete();
        decoders.add(decoder);
        return decoder;
      },
    );
  });
  tearDown(() => player.dispose());

  test('指定时间只取下一个本地时刻，跨年按明天计算', () {
    expect(nextLocalTime(now, 23, 11), DateTime(2026, 12, 31, 23, 11));
    expect(nextLocalTime(now, 23, 10), DateTime(2027, 1, 1, 23, 10));
    expect(nextLocalTime(now, 0, 5), DateTime(2027, 1, 1, 0, 5));
  });

  test('手选平台不改队列；播放下一首再返回使用默认平台', () async {
    final item = _songs[0].withAlternates([
      Song({'songmid': 'txA', 'name': 'a'}, MusicSource.tx),
    ]);
    await player.play(
      _session,
      item.preferSource(MusicSource.tx),
      queueEntry: item,
      songs: [item, _songs[1]],
    );
    expect(player.current?.source, MusicSource.tx);
    expect(player.queue.first.source, MusicSource.wy);
    await player.next();
    await player.previous();
    expect(player.current?.source, MusicSource.wy);
  });

  test('断流保留进度切换到备用平台；暂停后迟到的错误不自动播放', () async {
    final item = _songs.first.withAlternates([
      Song({'name': 'a', 'songmid': '2'}, MusicSource.tx),
    ]);
    await player.play(_session, item, songs: [item]);
    player.position = const Duration(seconds: 23);
    decoders.first.errors.add(_BrokenStream());
    await Future<void>.delayed(Duration.zero);
    expect(api.platforms, [MusicSource.tx]);
    expect(decoders.last.initial, const Duration(seconds: 23));
    expect(player.audioPlatform, MusicSource.tx);
    expect(player.playing, true);
    await player.toggle();
    decoders.last.errors.add(_BrokenStream());
    await Future<void>.delayed(Duration.zero);
    expect(player.playing, false);
    expect(api.platforms, hasLength(1));
  });
  test('连续切歌：旧解析和解码晚到，不发声、不改写错误', () async {
    final gate = api.waiting[_songs.first] = Completer<void>();
    final first = player.play(_session, _songs.first, songs: _songs);
    await Future<void>.delayed(Duration.zero);
    expect(api.requested, [_songs.first]);
    hold = true;
    final second = player.next();
    await Future<void>.delayed(Duration.zero);
    expect(decoders, hasLength(1));
    hold = false;
    await player.next();
    expect(player.current, _songs.last);
    gate.completeError(const ApiFailure('旧请求失败'));
    decoders.first.ready.complete();
    await Future.wait([first, second]);
    expect(decoders.map((d) => d.plays), [0, 1]);
    expect(player.error, isNull);
    expect(player.current, _songs.last);
    expect(player.playing, isTrue);
  });

  test('系统暂停取消首次加载，播放幂等；保留进度并可继续', () async {
    final handler = SystemAudioHandler(player);
    addTearDown(handler.dispose);
    hold = true;
    const mark = Duration(seconds: 42);
    final pending = player.play(
      _session,
      _songs.first,
      songs: _songs,
      resumePosition: mark,
    );
    await Future<void>.delayed(Duration.zero);
    expect(handler.playbackState.value.controls, contains(MediaControl.pause));
    await handler.play();
    expect(player.loading, isTrue);
    await handler.pause();
    await handler.pause();
    decoders.single.ready.complete();
    await pending;
    expect(player.canPause, isFalse);
    expect(player.error, isNull);
    expect(player.position, mark);
    expect(player.queue, _songs);
    expect(decoders.single.plays, 0);
    hold = false;
    await handler.play();
    expect(decoders.last.initial, mark);
    expect(decoders.last.plays, 1);
  });

  test('暂停也计时；替换或取消淡出恢复应用音量，超时保留进度', () async {
    await player.play(_session, _songs.first, songs: _songs);
    final timer = player.sleepTimer;
    final decoder = decoders.single;
    timer.schedule(now.add(const Duration(minutes: 1)), fade: true);
    await player.toggle();
    now = now.add(const Duration(seconds: 45));
    timer.check();
    expect(decoder.volume, closeTo(.4, .001));
    timer.cancel();
    expect(decoder.volume, .8);
    timer.schedule(now.add(const Duration(seconds: 15)), fade: true);
    timer.schedule(now.add(const Duration(minutes: 2)));
    expect(decoder.volume, .8);
    await player.toggle();
    player.position = const Duration(seconds: 33);
    now = now.add(const Duration(minutes: 3));
    timer.check();
    expect(timer.active, isFalse);
    expect(player.playing, isFalse);
    expect(decoder.pauses, 2);
    expect(player.position.inSeconds, 33);
    expect(player.queue, _songs);
  });

  test('延迟唤醒：解码完成先检查截止时间，不短暂发声', () async {
    hold = true;
    player.sleepTimer.schedule(now.add(const Duration(minutes: 15)));
    final pending = player.play(_session, _songs.first, songs: _songs);
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(minutes: 20));
    decoders.single.ready.complete();
    await pending;
    expect(player.canPause, isFalse);
    expect(decoders.single.plays, 0);
    expect(player.sleepTimer.active, isFalse);
    expect(player.error, isNull);
  });

  for (final mode in PlaybackMode.values) {
    test('曲终优先于${mode.label}，等待期间跟随手动切歌', () async {
      await player.play(_session, _songs.first, songs: _songs);
      player.setMode(mode);
      final timer = player.sleepTimer;
      timer.schedule(
        now.add(const Duration(minutes: 1)),
        finish: true,
        fade: true,
      );
      now = now.add(const Duration(minutes: 1));
      timer.check();
      expect(timer.label, '曲终');
      expect(timer.fade, isFalse);
      await player.select(1);
      decoders.last.states.add(PlayerState(true, ProcessingState.completed));
      await Future<void>.delayed(Duration.zero);
      expect(player.current, _songs[1]);
      expect(decoders, hasLength(2));
      expect(player.playing, isFalse);
      expect(timer.active, isFalse);
    });
  }

  testWidgets('定时入口可选曲终，重新打开可取消', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SleepTimerButton(timer: player.sleepTimer)),
      ),
    );
    await tester.tap(find.byTooltip('睡眠定时'));
    await tester.pumpAndSettle();
    for (final m in [15, 30, 45, 60, 90]) {
      expect(find.text('$m 分钟'), findsOneWidget);
    }
    await tester.tap(find.text('当前歌曲结束后暂停'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('曲终'), findsOneWidget);
    await tester.tap(find.byTooltip('睡眠定时'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消定时'));
    await tester.pumpAndSettle();
    expect(player.sleepTimer.active, isFalse);
  });

  testWidgets('迷你和完整播放器的中央按钮均可取消加载', (tester) async {
    player.enqueueNext(_session, _songs);
    for (final large in [false, true]) {
      player.resolving = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayButton(player: player, large: large),
          ),
        ),
      );
      await tester.tap(find.byTooltip('取消加载'));
      await tester.pump();
      expect(player.loading, isFalse);
    }
  });
}
