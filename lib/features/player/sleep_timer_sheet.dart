import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../shared/app_modal.dart';
import 'sleep_timer.dart';

class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton({super.key, required this.timer});
  final SleepTimer timer;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: timer,
    builder: (context, _) => IconButton(
      tooltip: '睡眠定时',
      color: timer.active ? lxGreen : null,
      padding: EdgeInsets.zero,
      onPressed: () => showAppSheet<void>(
        context: context,
        title: '睡眠定时',
        closeLabel: '关闭',
        builder: (_) => _SleepSheet(timer),
      ),
      icon: !timer.active
          ? const Icon(Icons.schedule_rounded)
          : SizedBox(
              width: 46,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.schedule_rounded, size: 20),
                  SizedBox(
                    height: 16,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        timer.label,
                        style: const TextStyle(
                          fontSize: 11,
                          color: lxGreen,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
    ),
  );
}

class _SleepSheet extends StatefulWidget {
  const _SleepSheet(this.timer);
  final SleepTimer timer;
  @override
  State<_SleepSheet> createState() => _SleepSheetState();
}

enum _Choice { duration, custom, clock, end }

class _SleepSheetState extends State<_SleepSheet> {
  SleepTimer get timer => widget.timer;
  late _Choice choice = timer.atEnd
      ? _Choice.end
      : timer.active
      ? _Choice.clock
      : _Choice.duration;
  late TimeOfDay time = TimeOfDay.fromDateTime(
    timer.deadline ?? DateTime.now().add(const Duration(minutes: 30)),
  );
  late DateTime? original = timer.deadline;
  late bool finish = timer.finish && !timer.atEnd;
  late bool fade = timer.fade;
  int minutes = 30;
  int? custom;

  DateTime _clock(DateTime now) =>
      original ?? nextLocalTime(now, time.hour, time.minute);
  String get _clockLabel {
    final now = DateTime.now();
    final target = _clock(now);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${DateUtils.isSameDay(now, target) ? '今天' : '明天'} ${two(target.hour)}:${two(target.minute)}';
  }

  void _save() {
    if (choice == _Choice.end) {
      timer.stopAtEnd();
    } else {
      final now = DateTime.now();
      final target = choice == _Choice.clock
          ? _clock(now)
          : now.add(
              Duration(minutes: choice == _Choice.custom ? custom! : minutes),
            );
      timer.schedule(target, finish: finish, fade: fade);
    }
    Navigator.pop(context);
  }

  Future<void> _pick() async {
    final value = await showTimePicker(
      context: context,
      initialTime: time,
      helpText: '指定暂停时间',
      cancelText: '取消',
      confirmText: '确定',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (!mounted || value == null) return;
    setState(() {
      choice = _Choice.clock;
      original = null;
      time = value;
    });
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ListenableBuilder(
          listenable: timer,
          builder: (context, _) => !timer.active
              ? const SizedBox.shrink()
              : Row(
                  children: [
                    Expanded(
                      child: Text(
                        timer.atEnd ? '曲终后暂停' : '剩余 ${timer.label}',
                        style: const TextStyle(color: lxGreen),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        timer.cancel();
                        Navigator.pop(context);
                      },
                      child: const Text('取消定时'),
                    ),
                  ],
                ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final value in [15, 30, 45, 60, 90])
              ChoiceChip(
                label: Text('$value 分钟'),
                showCheckmark: false,
                selected: choice == _Choice.duration && value == minutes,
                onSelected: (_) => setState(() {
                  choice = _Choice.duration;
                  minutes = value;
                }),
              ),
            ChoiceChip(
              label: const Text('自定义时长'),
              selected: choice == _Choice.custom,
              showCheckmark: false,
              onSelected: (_) => setState(() {
                if (choice != _Choice.custom) custom = null;
                choice = _Choice.custom;
              }),
            ),
          ],
        ),
        if (choice == _Choice.custom)
          TextField(
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4),
            ],
            decoration: const InputDecoration(
              hintText: '1–1440',
              suffixText: '分钟',
            ),
            onChanged: (text) => setState(() {
              final value = int.tryParse(text) ?? 0;
              custom = value >= 1 && value <= 1440 ? value : null;
            }),
          ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: const Text('指定时间'),
          subtitle: Text(_clockLabel),
          selected: choice == _Choice.clock,
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _pick,
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: const Text('当前歌曲结束后暂停'),
          selected: choice == _Choice.end,
          trailing: choice == _Choice.end
              ? const Icon(Icons.check_rounded)
              : null,
          onTap: () => setState(() => choice = _Choice.end),
        ),
        if (choice != _Choice.end) ...[
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            title: const Text('到时播完当前歌曲'),
            value: finish,
            onChanged: (value) => setState(() => finish = value),
          ),
          if (!finish)
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              title: const Text('最后 30 秒淡出'),
              value: fade,
              onChanged: (value) => setState(() => fade = value),
            ),
        ],
        Padding(
          padding: const EdgeInsets.only(bottom: 12, top: 4),
          child: Text(
            choice == _Choice.end || finish
                ? '手动切歌后，播完新歌再暂停。'
                : '暂停或切到后台仍计时，到时立即暂停。',
            style: modalSupportingTextStyle,
          ),
        ),
        FilledButton(
          onPressed: choice == _Choice.custom && custom == null ? null : _save,
          child: const Text('确定'),
        ),
      ],
    ),
  );
}
