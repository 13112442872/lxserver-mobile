import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lxserver_mobile/core/lx_api.dart';
import 'package:lxserver_mobile/features/player/quality.dart';

void main() {
  final session = Session(Uri.parse('https://example.test'), 'test', 'fixture');
  Song track(MusicSource source) => Song({
    'name': 'A',
    'singer': 'B',
    'songmid': source.index + 1,
    'interval': '03:30',
  }, source);
  for (final badStream in [false, true]) {
    test(
      'Retry same quality on alternate after ${badStream ? 'media' : 'resolver'} failure',
      () async {
        final requests = <String>[];
        final api = LxApi(
          client: MockClient((req) async {
            final body = jsonDecode(req.body);
            final src = body['songInfo']['source'];
            requests.add('$src:${body['quality']}');
            if (src == 'tx' && !badStream) {
              return http.Response('{"errorCode":"QUALITY_UNAVAILABLE"}', 400);
            }
            return http.Response(
              jsonEncode({
                'url': 'https://example.test/$src',
                'type': body['quality'],
              }),
              200,
            );
          }),
        );
        final song = track(
          MusicSource.tx,
        ).withAlternates([track(MusicSource.wy)]);
        final result = await loadWithQualityFallback(
          song: song,
          preference: 'flac',
          resolve: (q) => fail('Unexpected legacy resolution'),
          resolveMember: (member, q, excluded) =>
              api.resolveMember(session, member, q, excluded),
          load: (r) async {
            if (r.url.path == '/tx') throw StateError('expired');
          },
          isCurrent: () => true,
          onAttempt: (_) {},
        );
        expect(requests, ['tx:flac', 'wy:flac']);
        expect(result?.audioPlatform, MusicSource.wy);
        expect(song.source, MusicSource.tx);
        expect(
          song.preferSource(MusicSource.wy).alternates.single.source,
          MusicSource.tx,
        );
      },
    );
  }
}
