import 'package:flutter_test/flutter_test.dart';
import 'package:lxserver_mobile/core/lx_api.dart';
import 'package:lxserver_mobile/core/song_merge.dart';

const kw = MusicSource.kw;
const kg = MusicSource.kg;
const tx = MusicSource.tx;
const wy = MusicSource.wy;

Song track(
  MusicSource source,
  int id, {
  String name = '晴天',
  String singer = '甲',
  String interval = '04:29',
}) => Song(
  {'songmid': id, 'name': name, 'singer': singer, 'interval': interval},
  source,
  freshQualityMetadata: true,
);

Iterable<String> ids(List<Song> rows) => rows.map((s) => s.id);

void main() {
  test(
    'deduplicate before interleaving by native rank and Web source order',
    () {
      final rows = mergeSongs(
        [],
        {
          kg: [track(kg, 1, singer: '乙'), track(kg, 2, singer: '乙')],
          kw: [track(kw, 1), track(kw, 1), track(kw, 2)],
        },
        '晴天',
        [kg, kw],
      );
      expect(ids(rows), ['kw:1', 'kg:1', 'kw:2', 'kg:2']);
    },
  );

  test(
    'title and artist combinations outrank tokens, artist and unrelated',
    () {
      final rows = mergeSongs(
        [],
        {
          kw: [
            track(kw, 1, name: '夜'),
            track(kw, 2, name: '夜', singer: 'Rain 甲组合'),
            track(kw, 3, name: 'Rain Live'),
            track(kw, 4, name: 'ＲＡＩＮ'),
            track(kw, 5, name: '甲', singer: 'rain'),
            track(kw, 6, name: 'rain 甲'),
            track(kw, 7, name: 'rain 甲 (Live)'),
          ],
        },
        ' Rain   甲 ',
        [],
      );
      expect(ids(rows), [
        'kw:4',
        'kw:5',
        'kw:6',
        'kw:2',
        'kw:3',
        'kw:7',
        'kw:1',
      ]);
      // Multi-token queries also match all tokens inside just the artist field.
      final single = mergeSongs(
        [],
        {
          kw: [
            track(kw, 1, name: '夜'),
            track(kw, 2, name: '夜', singer: '晴天乐队'),
            track(kw, 3, name: '晴天 (Live)'),
            track(kw, 4),
          ],
        },
        '晴天',
        [],
      );
      expect(ids(single), ['kw:4', 'kw:3', 'kw:2', 'kw:1']);
    },
  );

  test('promotion on append keeps earlier positions and flat alternatives', () {
    const priority = [wy, tx, kw, kg];
    final first = mergeSongs(
      [],
      {
        kw: [track(kw, 1, name: '夜'), track(kw, 2)],
        tx: [track(tx, 3)],
      },
      '新歌',
      priority,
    );
    final second = mergeSongs(
      first,
      {
        kw: [track(kw, 2, name: '重复'), track(kw, 6, name: '新歌')],
        kg: [track(kg, 5)],
        wy: [track(wy, 4, interval: '04:30')],
        tx: [track(tx, 3)],
      },
      '新歌',
      priority,
    );
    expect(ids(first), ['kw:1', 'tx:3']);
    expect(ids(first.last.alternates), ['kw:2']);
    expect(ids(second), ['kw:1', 'wy:4', 'kw:6']);
    expect(ids(second[1].alternates), ['tx:3', 'kw:2', 'kg:5']);
    for (final song in second[1].alternates) {
      expect(song.alternates, isEmpty);
      expect(song.freshQualityMetadata, isTrue);
    }
  });

  test('artist sets ignore aliases and order but keep titles and versions', () {
    final rows = mergeSongs(
      [],
      {
        kw: [track(kw, 1, singer: '甲（A） feat. 乙')],
        kg: [track(kg, 2, singer: '乙／甲', name: '《晴 天》！')],
        tx: [track(tx, 3), track(tx, 4, singer: '甲、乙', name: '晴天 (Live)')],
        wy: [track(wy, 5, singer: '甲、乙丙')],
      },
      '晴天',
      [],
    );
    expect(rows, hasLength(4));
    expect(ids(rows.first.alternates), ['kg:2']);
  });

  test('missing IDs use normalized metadata, missing artists never merge', () {
    final rows = mergeSongs(
      [],
      {
        kw: [
          Song({'name': 'ABC', 'interval': '03:00'}, kw),
          Song({'name': ' abc ', 'interval': '03:00'}, kw),
          Song({'name': 'ABC', 'interval': '03:01'}, kw),
        ],
        tx: [
          Song({'name': 'ABC', 'interval': '03:00'}, tx),
        ],
      },
      'abc',
      [],
    );
    expect(rows.map((s) => s.source), [kw, tx, kw]);
    expect(rows.last.interval, '03:01');
  });

  test('duration must be known and within three seconds of every member', () {
    final rows = mergeSongs(
      [],
      {
        kw: [track(kw, 1, interval: '00:03:03')],
        kg: [track(kg, 2, interval: '03:00')],
        tx: [track(tx, 3, interval: '03:06')],
        wy: [track(wy, 4, interval: ''), track(wy, 5, interval: '--:--')],
      },
      '晴天',
      [],
    );
    expect(ids(rows), ['kw:1', 'tx:3', 'wy:4', 'wy:5']);
    expect(ids(rows.first.alternates), ['kg:2']);
  });
}
