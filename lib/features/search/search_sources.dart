import 'package:flutter/material.dart';

import '../../core/lx_api.dart';
import '../../shared/app_modal.dart';
import '../../shared/music_badge.dart';
import '../../shared/platform_filters.dart';

class SearchSources extends StatelessWidget {
  const SearchSources({
    super.key,
    required this.sources,
    required this.selected,
    required this.onSelected,
    required this.failures,
    required this.retry,
    this.scrollKey,
  });
  final List<MusicSource> sources, failures;
  final MusicSource? selected;
  final ValueChanged<MusicSource?> onSelected;
  final ValueChanged<MusicSource>? retry;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      EqualFilterRow(
        labels: ['聚合', for (final source in sources) source.label],
        compact: true,
        selectedIndex: selected == null ? 0 : sources.indexOf(selected!) + 1,
        scrollKey: scrollKey,
        onSelected: (i) {
          final value = i == 0 ? null : sources[i - 1];
          if (value != selected) onSelected(value);
        },
      ),
      if (selected == null && failures.isNotEmpty)
        Wrap(
          children: [
            for (final platform in failures)
              TextButton.icon(
                icon: const Icon(Icons.refresh, size: 16),
                label: Text('${platform.label}失败 · 重试'),
                onPressed: retry == null ? null : () => retry!(platform),
              ),
          ],
        ),
    ],
  );
}

class SourcePicker<T> extends StatelessWidget {
  const SourcePicker({
    super.key,
    required this.title,
    required this.members,
    required this.platform,
    required this.describe,
    required this.onSelected,
  });
  final String title;
  final List<T> members;
  final MusicSource Function(T) platform;
  final String Function(T) describe;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final source = platform(members.first);
    return Tooltip(
      message: title,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () async {
          final choice = await showAppSheet<T>(
            context: context,
            title: title,
            builder: (sheet) => ListView(
              shrinkWrap: true,
              children: [
                for (final item in members)
                  ListTile(
                    leading: MusicBadge(
                      platform(item).label,
                      tone: MusicBadge.source(platform(item)),
                    ),
                    title: Text(
                      describe(item),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: item == members.first,
                    onTap: () => Navigator.pop(sheet, item),
                  ),
              ],
            ),
          );
          if (context.mounted && choice != null) onSelected(choice);
        },
        child: MusicBadge(
          '${source.label} +${members.length - 1}',
          tone: MusicBadge.source(source),
        ),
      ),
    );
  }
}
