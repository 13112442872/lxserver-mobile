import 'package:flutter/foundation.dart';

import '../../core/lx_api.dart';
import '../../core/page_window.dart';
import 'music_entity.dart';
import 'entity_merge.dart';

class _Bucket {
  int page = 0;
  int? total;
  bool more = true;
  int? failedPage;
  List<MusicEntity> items = [];

  Map<String, dynamic> snapshot() => {
    'page': page,
    'total': total,
    'more': more,
    'failedPage': failedPage,
    'items': items.map((e) => e.raw).toList(),
  };
}

class EntitySearchController extends ChangeNotifier {
  EntitySearchController(
    this.api,
    this.onUnauthorized, {
    this.availableSources,
    this.mergePriority,
  });
  final List<MusicSource> Function()? availableSources, mergePriority;
  List<MusicSource> get _sources =>
      (availableSources?.call() ?? musicSourceOrder)
          .where(supportsEntities)
          .toSet()
          .toList();
  final _selection = <SearchKind, MusicSource>{};
  final _buckets = <MusicSource, _Bucket>{};
  // Legacy callers setting kind directly without an account retain single-source mode.
  late bool aggregate = availableSources != null;
  List<MusicSource> get failedSources => [
    for (final entry in _buckets.entries)
      if (entry.value.failedPage != null) entry.key,
  ];
  Map<String, String> get platformPreferences => {
    'entitySource': aggregate ? 'all' : source.name,
    for (final type in [SearchKind.artist, SearchKind.album])
      '${type.name}Source': type == kind && !aggregate
          ? source.name
          : _selection[type]?.name ?? 'all',
  };
  void restorePlatforms(Map value) {
    _selection.clear();
    for (final type in [SearchKind.artist, SearchKind.album]) {
      final code =
          value['${type.name}Source'] ??
          (type == kind ? value['entitySource'] ?? value['source'] : null);
      final saved = MusicSource.fromCode(code);
      if (saved != null && _sources.contains(saved)) _selection[type] = saved;
    }
    aggregate = !_selection.containsKey(kind);
    source = _selection[kind] ?? _sources.firstOrNull ?? MusicSource.wy;
  }

  Future<void> selectKind(Session session, SearchKind value, String query) =>
      select(session, value, _selection[value], query);

  Future<void> refreshSources(
    Session session, {
    required bool reloadResults,
  }) async {
    final allowed = _sources;
    _selection.removeWhere((_, platform) => !allowed.contains(platform));
    if (kind == SearchKind.song) return;
    if (allowed.isEmpty || (!aggregate && !allowed.contains(source))) {
      clear();
      aggregate = true;
      source = allowed.firstOrNull ?? MusicSource.wy;
    } else if (aggregate && _buckets.keys.any((s) => !allowed.contains(s))) {
      ++_version;
      loading = false;
      _buckets.removeWhere((s, _) => !allowed.contains(s));
      _merge();
    }
    if (reloadResults && keyword.isNotEmpty && allowed.isNotEmpty) {
      await search(session, keyword);
    } else {
      notifyListeners();
    }
  }

  Future<Object> _read(
    Session session,
    String path, {
    Map<String, String>? query,
  }) {
    final version = _version;

    return api.browseQuery(
      () => version == _version,
      () => api.read(session, path, query: query),
    );
  }

  final LxApi api;
  bool _checkingExpiry = false;
  Future<void> revalidate(Session session) async {
    if (_checkingExpiry ||
        loading ||
        keyword.isEmpty ||
        page == 0 ||
        failedSources.isNotEmpty) {
      return;
    }
    _checkingExpiry = true;
    final version = _version;
    final staged = EntitySearchController(
      api,
      () {
        if (version == _version) onUnauthorized();
      },
      availableSources: availableSources,
      mergePriority: mergePriority,
    )..restoreSnapshot(snapshot());
    try {
      final changed = await api.revalidateBrowse(() async {
        await staged.search(session, keyword);
        if (staged.error != null || staged.failedSources.isNotEmpty) {
          throw StateError('Incomplete search refresh');
        }
      }, current: () => version == _version);
      if (changed && version == _version && staged.error == null) {
        restoreSnapshot(staged.snapshot());
        notifyListeners();
      }
    } finally {
      staged.dispose();
      _checkingExpiry = false;
    }
  }

  final VoidCallback onUnauthorized;
  SearchKind kind = SearchKind.song;
  MusicSource source = MusicSource.wy;
  String keyword = '';
  List<MusicEntity> items = [];
  int page = 0;
  int? total;
  bool loading = false, hasMore = false;
  String? error;
  int _version = 0;
  int revision = 0;
  final _window = PageWindow<MusicEntity>((e) => e.key);
  Map<String, dynamic> snapshot() => {
    'kind': kind.name,
    ...platformPreferences,
    'source': source.name,
    'keyword': keyword,
    if (!aggregate) 'items': items.map((e) => e.raw).toList(),
    if (aggregate)
      'buckets': {
        for (final entry in _buckets.entries)
          entry.key.name: entry.value.snapshot(),
      },
    'page': page,
    'total': total,
    'hasMore': hasMore,
    'revision': revision,
    'window': _window.snapshot((e) => e.raw),
  };
  void restoreSnapshot(Map value) {
    kind =
        SearchKind.values.where((e) => e.name == value['kind']).firstOrNull ??
        SearchKind.song;
    clear();
    restorePlatforms(value);
    keyword = value['keyword'] is String ? value['keyword'] : '';
    revision = resultTotal(value['revision']) ?? 0;
    if (aggregate) {
      final buckets = value['buckets'];
      if (buckets is Map) {
        for (final platform in _sources) {
          final data = buckets[platform.name];
          if (data is! Map || data['items'] is! List) continue;
          _buckets[platform] = _Bucket()
            ..page = resultTotal(data['page']) ?? 0
            ..total = resultTotal(data['total'])
            ..more = data['more'] == true
            ..failedPage = resultTotal(data['failedPage'])
            ..items = parseEntities(
              data['items'],
              platform,
              kind == SearchKind.artist,
            );
        }
      }
      _merge();
      return;
    }
    MusicEntity decode(Map<String, dynamic> data) =>
        MusicEntity(data, source, kind == SearchKind.artist);
    items = (value['items'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(decode)
        .toList();
    page = resultTotal(value['page']) ?? 0;
    total = resultTotal(value['total']);
    hasMore = value['hasMore'] == true;
    revision = resultTotal(value['revision']) ?? 0;
    if (value['window'] is Map) {
      _window.restoreSnapshot(value['window'], decode);
    }
    loading = false;
    error = null;
  }

  bool get hasWindow => _window.ready && total != null;
  List<MusicEntity> pageItems(int page, int size) => hasWindow
      ? _window.items(page, size)
      : items.skip(page * size).take(size).toList();
  Future<void> ensurePage(Session session, int displayPage, int size) async {
    if (!hasWindow || loading) return;
    final version = ++_version;
    loading = true;
    error = null;
    notifyListeners();
    try {
      for (final native in _window.missing(displayPage, size)) {
        final data = await _read(
          session,
          '/api/music/search',
          query: {
            'name': keyword,
            'source': source.name,
            'type': kind.apiType,
            'page': '$native',
            'limit': '20',
          },
        );
        if (version != _version) return;
        if (data is! Map<String, dynamic>) throw const ApiFailure('搜索结果格式不兼容');
        final result = parseEntities(
          data['list'],
          source,
          kind == SearchKind.artist,
        );
        final known = items.map((e) => e.key).toSet();
        if (result.isEmpty || result.every((e) => known.contains(e.key))) {
          throw const ApiFailure('该页为空或重复，请尝试前面的页码');
        }
        final reported = resultTotal(data['total']);
        if (reported != null && reported > 0) total = reported;
        _window.add(native, result, total: total, size: 20, hasMore: true);
        items = _window.all;
      }
    } on ApiFailure catch (e) {
      if (version != _version) return;
      error = e.message;
      if (e.unauthorized) onUnauthorized();
    } catch (_) {
      if (version == _version) error = '该页加载失败，请重试';
    } finally {
      if (version == _version) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void clear() {
    ++_version;
    revision++;
    _window.clear();
    _buckets.clear();
    _works = const {};
    items = [];
    page = 0;
    total = null;
    loading = false;
    hasMore = false;
    error = null;
  }

  void reset() {
    clear();
    kind = SearchKind.song;
    keyword = '';
    source = MusicSource.wy;
    _selection.clear();
    aggregate = true;
    notifyListeners();
  }

  Future<void> select(
    Session session,
    SearchKind value,
    MusicSource? platform,
    String query,
  ) async {
    final allowed = _sources;
    clear();
    kind = value;
    aggregate = value == SearchKind.song || !allowed.contains(platform);
    if (aggregate) {
      _selection.remove(value);
    } else {
      _selection[value] = platform!;
    }
    source = _selection[value] ?? allowed.firstOrNull ?? MusicSource.wy;
    keyword = query.trim();
    if (value != SearchKind.song && keyword.isNotEmpty && allowed.isNotEmpty) {
      await search(session, keyword);
    } else {
      notifyListeners();
    }
  }

  Future<List<MusicEntity>> findArtists(
    Session session,
    MusicSource source,
    String name,
  ) async {
    final data = await _read(
      session,
      '/api/music/search',
      query: {
        'name': name,
        'source': source.name,
        'type': SearchKind.artist.apiType,
        'page': '1',
        'limit': '20',
      },
    );
    if (data is! Map<String, dynamic> || data['list'] is! List) {
      throw const ApiFailure('搜索结果格式不兼容');
    }
    final candidates = <String, MusicEntity>{
      for (final artist in parseEntities(data['list'], source, true))
        if (isArtistDetailId(source, artist.id)) artist.id: artist,
    }.values.toList();
    final exact = candidates.where((artist) => artist.name == name).toList();
    return exact.isEmpty ? candidates : exact;
  }

  Map _works = const {};
  void _merge() {
    items = mergeEntities(
      _buckets.values.expand((b) => b.items),
      keyword,
      mergePriority?.call() ?? musicSourceOrder,
      works: _works,
    );
    page = 0;
    for (final b in _buckets.values) {
      if (b.page > page) page = b.page;
    }
    hasMore = _buckets.values.any((b) => b.more && b.failedPage == null);
    error = _buckets.isNotEmpty && failedSources.length == _buckets.length
        ? '搜索暂时失败，请重试'
        : null;
  }

  void rerank() {
    if (!aggregate || _buckets.isEmpty) return;
    _merge();
    notifyListeners();
  }

  Future<void> retrySearchSource(Session session, MusicSource platform) async {
    if (loading ||
        !aggregate ||
        !failedSources.contains(platform) ||
        !_sources.contains(platform)) {
      return;
    }
    await api.refreshBrowse(
      () => _aggregateSearch(session, keyword, retry: platform),
    );
  }

  Future<void> _aggregateSearch(
    Session session,
    String query, {
    bool more = false,
    MusicSource? retry,
  }) async {
    final sources = _sources;
    final first = !more && retry == null;
    if (first) {
      if (query.isEmpty || query != keyword || !api.refreshingBrowse) {
        clear();
      } else {
        revision++;
        _buckets.removeWhere((s, _) => !sources.contains(s));
      }
      keyword = query;
    }
    if (query.isEmpty || sources.isEmpty) {
      clear();
      notifyListeners();
      return;
    }
    final version = ++_version;
    final targets = <MusicSource, int>{};
    for (final platform in sources) {
      final bucket = _buckets[platform] ??= _Bucket();
      if (first) {
        targets[platform] = 1;
      } else if (retry == platform && bucket.failedPage != null) {
        targets[platform] = bucket.failedPage!;
      } else if (more && bucket.more && bucket.failedPage == null) {
        targets[platform] = bucket.page + 1;
      }
    }
    loading = true;
    error = null;
    notifyListeners();
    await Future.wait(
      targets.entries.map((entry) async {
        if (version != _version) return;
        final platform = entry.key, next = entry.value;
        final bucket = _buckets[platform]!;
        try {
          final data = await _read(
            session,
            '/api/music/search',
            query: {
              'name': query,
              'source': platform.name,
              'type': kind.apiType,
              'page': '$next',
              'limit': '20',
            },
          );
          if (version != _version) return;
          if (data is! Map) throw const ApiFailure('搜索结果格式不兼容');
          final result = parseEntities(
            data['list'],
            platform,
            kind == SearchKind.artist,
          );
          final prior = next == 1 ? <MusicEntity>[] : bucket.items;
          final seen = prior.map((e) => e.id).toSet();
          final fresh = result.where((e) => seen.add(e.id)).toList();
          final reported = resultTotal(data['total']);
          if (next == 1) bucket.total = null;
          if (reported != null && reported > 0) bucket.total = reported;
          bucket.items = [...prior, ...fresh];
          bucket.page = next;
          bucket.failedPage = null;
          bucket.more =
              fresh.isNotEmpty &&
              (bucket.total != null
                  ? bucket.items.length < bucket.total!
                  : data['hasMore'] is bool
                  ? data['hasMore'] == true
                  : result.length >= 20);
        } catch (e) {
          if (version != _version) return;
          bucket.failedPage = next;
          if (e is ApiFailure && e.unauthorized) onUnauthorized();
        }
        if (version == _version) rerank();
      }),
    );
    if (version != _version) return;
    if (kind == SearchKind.artist && !api.readingCachedBrowseOnly) {
      final targets = homonymTargets(_buckets.values.expand((b) => b.items));
      if (targets.isNotEmpty) {
        try {
          final works = await api.singerWorks(session, targets);
          if (version != _version) return;
          _works = works;
        } on ApiFailure catch (e) {
          if (version != _version) return;
          if (e.unauthorized) {
            onUnauthorized();
            return;
          }
          // Optional endpoint: use conservative metadata grouping on timeout/404.
        }
      }
    }
    loading = false;
    _merge();
    notifyListeners();
  }

  Future<void> search(
    Session session,
    String query, {
    bool more = false,
  }) async {
    if (kind == SearchKind.song || (more && (loading || !hasMore))) return;
    if (aggregate) {
      return _aggregateSearch(
        session,
        more ? keyword : query.trim(),
        more: more,
      );
    }
    if (!_sources.contains(source)) return;
    final retained = !more && api.refreshingBrowse ? List.of(items) : null;
    final retainedWindow = _window.copy();
    final retainedPage = page, retainedTotal = total;
    final retainedMore = hasMore;
    if (!more) clear();
    keyword = query.trim();
    if (keyword.isEmpty) {
      notifyListeners();
      return;
    }
    final version = ++_version;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final next = page + 1;
      final data = await _read(
        session,
        '/api/music/search',
        query: {
          'name': keyword,
          'source': source.name,
          'type': kind.apiType,
          'page': '$next',
          'limit': '20',
        },
      );
      if (version != _version) return;
      if (data is! Map<String, dynamic>) throw const ApiFailure('搜索结果格式不兼容');
      final result = parseEntities(
        data['list'],
        source,
        kind == SearchKind.artist,
      );
      final ids = items.map((v) => v.key).toSet();
      final fresh = result.where((v) => ids.add(v.key)).toList();
      page = next;
      final reported = int.tryParse('${data['total']}');
      // 网易后续原生页可能不返回总数，保留首屏总数。
      if (reported != null && reported > 0) total = reported;
      _window.add(
        next,
        result,
        total: total,
        size: 20,
        hasMore: fresh.isNotEmpty && result.length >= 20,
      );
      items = _window.all;
      hasMore =
          fresh.isNotEmpty &&
          (total != null ? items.length < total! : result.length >= 20);
    } on ApiFailure catch (e) {
      if (version != _version) return;
      error = e.message;
      if (e.unauthorized) onUnauthorized();
    } catch (_) {
      if (version == _version) error = '搜索暂时失败，请重试';
    } finally {
      if (version == _version) {
        if (error != null && retained != null) {
          items = retained;
          page = retainedPage;
          total = retainedTotal;
          hasMore = retainedMore;
          _window.restore(retainedWindow);
        }
        loading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    ++_version;
    super.dispose();
  }
}
