import 'lx_api.dart';

/// Merge one complete aggregate search round. As on the Web, provider order
/// breaks rank ties; [priority] only selects the representative within a row.
List<Song> mergeSongs(
  List<Song> existing,
  Map<MusicSource, List<Song>> pages,
  String keyword,
  List<MusicSource> priority,
) {
  final rows = List.of(existing);
  final seen = <String>{};
  final byTitle = <String, List<int>>{};
  for (final (index, row) in rows.indexed) {
    seen.add(_identity(row));
    seen.addAll(row.alternates.map(_identity));
    (byTitle[_title(row)] ??= []).add(index);
  }
  final query = _normalize(keyword);
  final batch = <({Song song, int score, int rank, int provider})>[];
  // MusicSource.values matches Web SOURCES, independent of response timing.
  for (final source in MusicSource.values) {
    var rank = 0;
    for (final song in pages[source] ?? const <Song>[]) {
      if (!seen.add(_identity(song))) continue;
      batch.add((
        song: song,
        score: _relevance(song, query),
        rank: rank++,
        provider: source.index,
      ));
    }
  }
  batch.sort((a, b) {
    if (a.score != b.score) return b.score.compareTo(a.score);
    if (a.rank != b.rank) return a.rank.compareTo(b.rank);
    return a.provider.compareTo(b.provider);
  });

  final preferred = priority.toSet();
  for (final entry in batch) {
    final song = entry.song;
    final title = _title(song);
    final bucket = byTitle[title] ??= [];
    final index = title.isEmpty
        ? null
        : bucket.where((i) => _matches(rows[i], song, title)).firstOrNull;
    if (index == null) {
      bucket.add(rows.length);
      rows.add(song);
    } else {
      final host = rows[index];
      final members = [host, ...host.alternates, song];
      // Preserve encounter order for sources without an explicit preference.
      final ordered = [
        for (final source in preferred)
          ...members.where((s) => s.source == source),
        ...members.where((s) => !preferred.contains(s.source)),
      ];
      rows[index] = ordered.first.withAlternates(ordered.sublist(1));
    }
  }
  return rows;
}

String _identity(Song song) {
  final data = song.raw;
  final id =
      data['songmid'] ??
      data['songId'] ??
      data['hash'] ??
      data['mid'] ??
      data['copyrightId'] ??
      data['id'] ??
      '${_normalize(data['name'])}:${_normalize(data['singer'])}:${song.interval}';
  return '${song.source.name}:$id';
}

int _relevance(Song song, String query) {
  final name = _normalize(song.raw['name']);
  final singer = _normalize(song.raw['singer']);
  final full = '$name $singer';
  if (name == query || full == query || '$singer $name' == query) return 4;
  if (name.contains(query)) return 3;
  final tokens = query.split(' ');
  if (tokens.length > 1 && tokens.every(full.contains)) return 3;
  return singer.contains(query) ? 2 : 1;
}

// Dart core has no NFKC. Fold full-width ASCII and whitespace used by the SDKs.
final _wide = RegExp(r'[！-～]');
final _spaces = RegExp(r'\s+');
final _punctuation = RegExp(r'''[\s·・,.。!?:;'"‘’“”《》<>【】\[\]()\-_/\\]''');
final _alias = RegExp(r'[(\[【].*?[)\]】]');
final _separator = RegExp(r'[、,/&|;]+| feat\.? | ft\.? ');

String _fold(Object? text) => (text ?? '')
    .toString()
    .replaceAllMapped(
      _wide,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    )
    .toLowerCase();

String _normalize(Object? text) => _fold(text).trim().replaceAll(_spaces, ' ');

// Retain bracket contents in titles (Live, remix, etc.), not in artist names.
String _title(Song song) =>
    _fold(song.raw['name']).replaceAll(_punctuation, '');

Set<String> _artists(Song song) =>
    _fold(song.raw['singer'])
        .replaceAll(_alias, ' ')
        .split(_separator)
        .map((part) => part.replaceAll(_punctuation, ''))
        .where((part) => part.isNotEmpty)
        .toSet();

double _seconds(String interval) {
  final parts = interval.split(':');
  if (parts.length < 2) return 0;
  var total = 0.0;
  for (final part in parts) {
    final value = double.tryParse(part);
    if (value == null || !value.isFinite) return 0;
    total = total * 60 + value;
  }
  return total;
}

bool _matches(Song host, Song song, String title) {
  final duration = _seconds(song.interval);
  final artists = _artists(song);
  if (duration <= 0 || artists.isEmpty) return false;
  // Compare every member: 03:00 and 03:06 must not merge through 03:03.
  return [host, ...host.alternates].every((member) {
    if (member.source == song.source || _title(member) != title) return false;
    final seconds = _seconds(member.interval);
    if (seconds <= 0 || (seconds - duration).abs() > 3) return false;
    final other = _artists(member);
    return artists.length == other.length && artists.containsAll(other);
  });
}
