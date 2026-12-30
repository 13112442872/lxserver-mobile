import 'dart:math';

import '../../core/lx_api.dart';
import 'music_entity.dart';

// Web entity_merge.js: search metadata only, supplemented by optional work overlap for homonyms.
final _width = RegExp(r'[！-～]');
final _punctuation = RegExp(r'''[\s·・,.。!?:;'"‘’“”《》<>【】\[\]()\-_/\\]''');
final _paren = RegExp(r'[（(\[【]([^）)\]】]*)[）)\]】]');
String _fold(String value) => value
    .replaceAllMapped(
      _width,
      (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
    )
    .trim()
    .toLowerCase();
String _compact(String value) => _fold(value).replaceAll(_punctuation, '');
String _base(String value) => _fold(value).replaceAll(_paren, ' ').trim();
Iterable<String> _aliases(MusicEntity e) => e.raw['alias'] is List
    ? (e.raw['alias'] as List).whereType<String>()
    : const [];
Set<String> _keys(MusicEntity e) {
  final name = '${e.raw['name'] ?? ''}';
  return {
    _compact(name),
    if (e.artist) ...[
      _compact(_base(name)),
      for (final match in _paren.allMatches(_fold(name))) _compact(match[1]!),
      for (final a in _aliases(e)) ...[_compact(a), _compact(_base(a))],
    ],
  }..remove('');
}

Set<String> _artists(String value) => _base(value)
    .split(RegExp(r'[、,/&|;]+| feat\.? | ft\.? '))
    .map(_compact)
    .where((s) => s.isNotEmpty)
    .map(
      (s) => const {'群星', 'variousartists', 'variousartist', 'va'}.contains(s)
          ? '__various__'
          : s,
    )
    .toSet();

List<Map<String, String>> homonymTargets(Iterable<MusicEntity> items) {
  final names = <(MusicSource, String)>{};
  final repeated = <String>{};
  for (final e in items) {
    for (final name in _keys(e)) {
      if (!names.add((e.source, name))) repeated.add(name);
    }
  }
  if (repeated.isEmpty) return [];
  final groups = <MusicSource, List<MusicEntity>>{};
  for (final e in items) {
    if (_keys(e).any(repeated.contains)) (groups[e.source] ??= []).add(e);
  }
  if (groups.length < 2) return [];
  final targets = <Map<String, String>>[];
  for (var i = 0; i < 80 && targets.length < 80; i++) {
    for (final group in groups.values) {
      if (i < group.length && targets.length < 80) {
        targets.add({'id': group[i].id, 'source': group[i].source.name});
      }
    }
  }
  return targets;
}

Set<String> _works(Object? value, String type) {
  if (value is! Map || value[type] is! List) return {};
  return {
    for (final text in (value[type] as List).whereType<String>()) ...[
      _compact(text),
      _compact(_base(text)),
    ],
  }..remove('');
}

num _score(MusicEntity a, MusicEntity b, bool strict, Map works) {
  if (!a.artist) {
    final left = _artists(a.singer), right = _artists(b.singer);
    return left.length == right.length && left.containsAll(right) ? 1 : -1;
  }
  final x = a.number('albumSize') ?? 0, y = b.number('albumSize') ?? 0;
  final p = a.number('musicSize') ?? 0, q = b.number('musicSize') ?? 0;
  final baseA = _compact(_base(a.name)), baseB = _compact(_base(b.name));
  final exact = baseA.isNotEmpty && baseA == baseB;
  if (works.containsKey(a.key) && works.containsKey(b.key)) {
    final sa = _works(works[a.key], 'songs'),
        sb = _works(works[b.key], 'songs');
    final aa = _works(works[a.key], 'albums'),
        ab = _works(works[b.key], 'albums');
    if ((sa.isNotEmpty || aa.isNotEmpty) && (sb.isNotEmpty || ab.isNotEmpty)) {
      final hits =
          sa.intersection(sb).length * 8 + aa.intersection(ab).length * 35;
      if (hits == 0) return -1;
      return 100 +
          hits +
          (exact ? 50 : 0) -
          (_aliases(a).length >= 3 ? 40 : 0) -
          (_aliases(b).length >= 3 ? 40 : 0) +
          (min(x, y) > 0 ? max(0, 20 - (x - y).abs()) : 0);
    }
  }
  final canonical = exact && min(x, y) >= 10 && max(x, y) <= min(x, y) * 1.6;
  if (strict) return canonical ? 45 + max(0, 20 - (x - y).abs()) : -1;
  bool mismatch(int x, int y, int slack) =>
      min(x, y) > 0 && max(x, y) > max(min(x, y) * 4, min(x, y) + slack);
  if (!canonical && (mismatch(x, y, 10) || mismatch(p, q, 40))) return -1;
  final aliases = _keys(a)..remove(baseA);
  final other = _keys(b)..remove(baseB);
  final overlap =
      aliases.contains(_compact(b.name)) ||
      other.contains(_compact(a.name)) ||
      aliases.any(other.contains);
  return (exact ? 30 : 10) +
      (overlap ? 20 : 0) -
      (!exact && _aliases(b).length >= 3 ? 30 : 0) +
      (min(x, y) > 0 ? max(0, 15 - (x - y).abs()) : 0) +
      (min(p, q) > 0 ? max(0, 10 - (p - q).abs() / 10) : 0);
}

num _relevance(MusicEntity e, String keyword) {
  final kw = _fold(keyword), key = _compact(keyword);
  if (key.isEmpty) return 1;
  final name = _fold(e.name), compact = _compact(name);
  if (compact == key || _compact(_base(name)) == key) return 5;
  if (e.artist && _aliases(e).map(_compact).contains(key)) return 4.5;
  if (name.startsWith(kw) || compact.startsWith(key)) return 4;
  if (name.contains(kw) || compact.contains(key)) return 3;
  final artist = _fold(e.singer);
  if (!e.artist && artist.contains(kw)) return 2.5;
  final tokens = kw.split(RegExp(r'\s+'));
  final text = '$name $artist ${_aliases(e).map(_fold).join(' ')}';
  return tokens.length > 1 && tokens.every(text.contains) ? 2.2 : 1;
}

// Card-only enrichment: a favorite or navigation always uses one original ID.
MusicEntity entitySummary(MusicEntity entity) {
  if (entity.alternates.isEmpty) return entity;
  final members = [entity, ...entity.alternates];
  final images = members.map((m) => m.image).where((url) => url.isNotEmpty);
  final picture =
      images
          .where(
            (url) =>
                !url.contains('5639395138885805.jpg') &&
                !url.contains('109951165647004069.jpg'),
          )
          .firstOrNull ??
      images.firstOrNull;
  final aliases = <String, String>{};
  for (final alias in members.expand(_aliases)) {
    aliases.putIfAbsent(_compact(alias), () => alias.trim());
  }
  return entity.merge({
    'avatar': picture,
    if (entity.artist) 'alias': aliases.values.toList(),
    if (!entity.artist && entity.singer.isEmpty)
      'artistName': members.last.singer,
    if (!entity.artist && entity.date.isEmpty)
      'publishTime': members.last.raw['publishTime'],
    for (final key in ['albumSize', 'musicSize', 'size'])
      if (members.any((m) => m.number(key) != null))
        key: members.map((m) => m.number(key) ?? 0).reduce(max),
  });
}

List<MusicEntity> mergeEntities(
  Iterable<MusicEntity> incoming,
  String keyword,
  List<MusicSource> priority, {
  Map works = const {},
}) {
  int rank(MusicEntity e) {
    final i = priority.indexOf(e.source);
    return i < 0 ? priority.length : i;
  }

  final seen = <String>{}, repeated = <String>{};
  final keys = <MusicEntity, Set<String>>{};
  for (final item in incoming) {
    if (!seen.add(item.key)) continue;
    keys[item] = _keys(item);
  }
  final sourceKeys = <(MusicSource, String)>{};
  for (final item in keys.keys.where((e) => e.artist)) {
    for (final key in keys[item]!) {
      if (!sourceKeys.add((item.source, key))) repeated.add(key);
    }
  }
  final ordered = keys.keys.indexed.toList();
  int spam(MusicEntity item) => _aliases(item).length >= 3 ? 1 : 0;
  if (keys.keys.firstOrNull?.artist == true) {
    ordered.sort((a, b) {
      final s = spam(a.$2).compareTo(spam(b.$2));
      if (s != 0) return s;
      final r = rank(a.$2).compareTo(rank(b.$2));
      return r != 0 ? r : a.$1.compareTo(b.$1);
    });
  }
  // Only wy and tx implement this search: at most one partner per host.
  final groups = <MusicEntity>[];
  final index = <String, List<int>>{};
  for (final (_, item) in ordered) {
    final names = keys[item]!;
    final strict = names.any(repeated.contains);
    int? host;
    num best = -1;
    for (final i in names.expand((k) => index[k] ?? const <int>[]).toSet()) {
      final other = groups[i];
      if (other.source == item.source || other.alternates.isNotEmpty) continue;
      final score = _score(other, item, strict, works);
      if (score >= 0 && score > best) {
        host = i;
        best = score;
      }
    }
    if (host == null) {
      for (final key in names) {
        (index[key] ??= []).add(groups.length);
      }
      groups.add(item);
    } else {
      final other = groups[host];
      final (a, b) = rank(item) < rank(other) ? (item, other) : (other, item);
      groups[host] = MusicEntity(a.raw, a.source, a.artist, alternates: [b]);
    }
  }
  final ranked = groups.indexed.map((entry) {
    final (i, e) = entry;
    final info = entitySummary(e);
    final richness =
        (info.image.isEmpty ? 0 : 1000) +
        (e.artist
            ? min(info.number('albumSize') ?? 0, 500) * 2 +
                  min(info.number('musicSize') ?? 0, 2000)
            : min(info.number('size') ?? 0, 200) * 5 +
                  (info.date.isEmpty ? 0 : 50));
    final rel = [
      e,
      ...e.alternates,
    ].map((m) => _relevance(m, keyword)).reduce(max);
    return (e, <num>[-rel, -e.alternates.length, -richness, rank(e), i]);
  }).toList();
  ranked.sort((a, b) {
    for (var i = 0; i < a.$2.length; i++) {
      final cmp = a.$2[i].compareTo(b.$2[i]);
      if (cmp != 0) return cmp;
    }
    return 0;
  });
  return ranked.map((r) => r.$1).toList();
}
