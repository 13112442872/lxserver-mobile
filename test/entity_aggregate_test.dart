import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lxserver_mobile/app/controller.dart';
import 'package:lxserver_mobile/core/lx_api.dart';
import 'package:lxserver_mobile/features/search/entity_detail_screen.dart';
import 'package:lxserver_mobile/features/search/entity_merge.dart';
import 'package:lxserver_mobile/features/search/entity_search_controller.dart';
import 'package:lxserver_mobile/features/search/entity_search_screen.dart';
import 'package:lxserver_mobile/features/search/music_entity.dart';
import 'package:lxserver_mobile/features/search/search_screen.dart';

void main() {
  final session = Session(Uri.parse('https://example.test'), 'test', 'fixture');
  const wy = MusicSource.wy, tx = MusicSource.tx;
  http.Response response(Object data) => http.Response.bytes(
    utf8.encode(jsonEncode(data)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  test(
    'Artist aliases, homonyms, volume and primary metadata stay separate',
    () {
      MusicEntity singer(
        MusicSource s,
        String id,
        String name, [
        int size = 1,
      ]) => MusicEntity({'name': name, 'id': id, 'albumSize': size}, s, true);
      final left = singer(wy, '1', '测试', 21).merge({
        'alias': ['Artist'],
        'picUrl': 'https://example.test/image',
      });
      final right = singer(tx, 'a', 'ＡＲＴＩＳＴ', 19);
      final group = mergeEntities(
        [singer(tx, 'b', '测试频道', 200), left, right],
        '测试',
        [tx, wy],
      ).first;
      expect(group.source, tx);
      expect(group.alternates.single.id, '1');
      expect(entitySummary(group).image, left.image);
      expect(entitySummary(group).number('albumSize'), 21);
      expect(group.favorite['picUrl'], isEmpty);
      expect(group.favorite['id'], 'a');
      expect(
        mergeEntities([left, singer(tx, 'b', '测试')], '测试', [wy, tx]),
        hasLength(2),
      );
      final names = [
        singer(wy, '2', '同名'),
        singer(wy, '3', '同名'),
        singer(tx, 'c', '同名'),
      ];
      expect(mergeEntities(names, '同名', [wy, tx]), hasLength(3));
      expect(homonymTargets(names), hasLength(3));
      final verified = mergeEntities(
        names,
        '同名',
        [wy, tx],
        works: {
          'wy:2': {
            'songs': ['A'],
          },
          'wy:3': {
            'songs': ['B'],
          },
          'tx:c': {
            'songs': ['B'],
          },
        },
      );
      expect(verified, hasLength(2));
      expect(verified.first.id, '3');
      expect(verified.first.alternates.single.id, 'c');
    },
  );

  test(
    'Album artist sets are order independent and distinct titles stay apart',
    () {
      MusicEntity album(MusicSource s, String id, String name, String artist) =>
          MusicEntity({'name': name, 'id': id, 'artistName': artist}, s, false);
      final merged = mergeEntities(
        [
          album(wy, '1', 'Test', 'A、B'),
          album(tx, '1', 'TEST', 'B / A'),
          album(tx, '2', 'Test', 'A'),
          album(tx, '3', 'Test (live)', 'A、B'),
          album(tx, '4', 'Various', '群星'),
          album(wy, '5', 'Various', 'Various Artists'),
        ],
        'test',
        [tx, wy],
      );
      expect(merged, hasLength(4));
      expect(merged.first.key, 'tx:1');
      expect(merged.first.alternates.single.key, 'wy:1');
      expect(merged.where((e) => e.alternates.isNotEmpty), hasLength(2));
    },
  );

  test(
    'Aggregate retries only a failed cursor; changing kind restores independent choices',
    () async {
      final calls = <String>[];
      var failTx = true;
      var allowed = [wy, tx, MusicSource.kw];
      final api = LxApi(
        client: MockClient((r) async {
          final q = r.url.queryParameters;
          calls.add('${q['source']}:${q['type']}:${q['page']}:${q['limit']}');
          if (q['source'] == 'tx' && failTx) return http.Response('{}', 500);
          return response({
            'list': [
              {'id': q['page'], 'name': 'Artist ${q['page']}'},
            ],
            'total': 2,
          });
        }),
      );
      EntitySearchController build() => EntitySearchController(
        api,
        () {},
        availableSources: () => allowed,
        mergePriority: () => [tx, wy],
      );
      final c = build();
      addTearDown(c.dispose);
      await c.selectKind(session, SearchKind.artist, 'Artist');
      expect(c.aggregate, isTrue);
      expect(calls, unorderedEquals(['wy:singer:1:20', 'tx:singer:1:20']));
      expect(c.items.single.key, 'wy:1');
      expect(c.failedSources, [tx]);
      await c.search(session, c.keyword, more: true);
      expect(calls.last, 'wy:singer:2:20');
      expect(c.hasMore, isFalse);
      final d = build()..restoreSnapshot(c.snapshot());
      addTearDown(d.dispose);
      expect(d.failedSources, [tx]);
      failTx = false;
      await d.retrySearchSource(session, tx);
      expect(calls.length, 4);
      expect(calls.last, 'tx:singer:1:20');
      expect(d.items.first.alternates.single.key, 'wy:1');
      await d.search(session, d.keyword, more: true);
      expect(calls.last, 'tx:singer:2:20');
      expect(d.items, hasLength(2));
      expect(d.hasMore, isFalse);
      await d.select(session, SearchKind.artist, tx, '');
      await d.selectKind(session, SearchKind.album, '');
      expect(d.aggregate, isTrue);
      await d.select(session, SearchKind.album, wy, '');
      await d.selectKind(session, SearchKind.song, '');
      c.restoreSnapshot(d.snapshot());
      await c.selectKind(session, SearchKind.artist, '');
      expect(c.aggregate, isFalse);
      expect(c.source, tx);
      allowed = [wy];
      await c.refreshSources(session, reloadResults: false);
      expect(c.aggregate, isTrue);
      await c.selectKind(session, SearchKind.album, '');
      expect(c.aggregate, isFalse);
      expect(c.source, wy);
    },
  );

  testWidgets(
    'Aggregate album opens chosen member without touching favorite or page mode',
    (tester) async {
      final requests = <Uri>[];
      final c =
          AppController(
              api: LxApi(
                client: MockClient((r) async {
                  requests.add(r.url);
                  if (r.url.path == '/api/music/search') {
                    return response({
                      'list': [
                        {
                          'name': 'Fixture',
                          'artistName': 'Artist',
                          'id': '${r.url.queryParameters['source']}-id',
                        },
                      ],
                      'total': 40,
                    });
                  }
                  if (r.url.path.endsWith('/albumSongs')) {
                    return response({'list': []});
                  }
                  return response([]);
                }),
              ),
            )
            ..session = session
            ..pagedCollections = true
            ..mergePriority = [tx, wy];
      await c.selectSearchKind(SearchKind.album, 'Fixture');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: EntitySearchScreen(controller: c)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNWidgets(3));
      expect(find.byTooltip('下一页'), findsNothing);
      await tester.tap(find.widgetWithText(ChoiceChip, '聚合'));
      await tester.pumpAndSettle();
      expect(
        requests.where((uri) => uri.path.endsWith('/search')),
        hasLength(2),
      );
      await tester.tap(find.text('QQ +1'));
      await tester.pumpAndSettle();
      expect(find.byType(EntityDetailScreen), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, '网易'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EntityDetailScreen>(find.byType(EntityDetailScreen))
            .entity
            .key,
        'wy:wy-id',
      );
      expect(
        requests
            .firstWhere((u) => u.path.endsWith('/albumSongs'))
            .queryParameters['source'],
        'wy',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );

  testWidgets(
    'Six equal chips fit normal width; song picker cancellation preserves the row',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final song = Song({'name': 'Fixture', 'songmid': 'a'}, tx).withAlternates(
        [
          Song({'name': 'B', 'songmid': 'b'}, wy),
          Song({'name': 'C', 'songmid': 'c'}, MusicSource.kg),
        ],
      );
      final c = AppController()
        ..session = session
        ..aggregate = true
        ..songs = [song];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SearchScreen(controller: c)),
        ),
      );
      await tester.pumpAndSettle();
      final chips = find.byType(ChoiceChip);
      expect(chips, findsNWidgets(6));
      expect(tester.getRect(chips.last).right, closeTo(344, .1));
      expect(tester.widget<ChoiceChip>(chips.first).selected, isTrue);
      await tester.tap(find.text('QQ +2'));
      await tester.pumpAndSettle();
      expect(find.text('选择播放来源'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(c.songs.single, same(song));
      expect(c.player.current, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
}
