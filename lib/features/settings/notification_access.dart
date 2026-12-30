import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

class NotificationAccess {
  static const channel = MethodChannel('dev.lxserver.mobile/notifications');

  static Future<String?> invoke(String method) async {
    try {
      return await channel.invokeMethod<String>(method);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // The audio engine can outlive its activity.
      return null;
    }
  }

  static void onFirstPlayback(Listenable player, bool Function() playing) {
    var pending = false;
    Future<void> check() async {
      if (pending ||
          !playing() ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      pending = true;
      final response = await invoke('requestOnce');
      if (response == 'handled') player.removeListener(check);
      pending = false;
    }

    player.addListener(check);
  }
}

class NotificationSettingsTile extends StatefulWidget {
  const NotificationSettingsTile({super.key});
  @override
  State<NotificationSettingsTile> createState() =>
      _NotificationSettingsTileState();
}

class _NotificationSettingsTileState extends State<NotificationSettingsTile>
    with WidgetsBindingObserver {
  String? _status;
  int _revision = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final version = ++_revision;
    final status = await NotificationAccess.invoke('status');
    if (mounted && version == _revision) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.notifications_outlined, color: lxGreen),
    title: const Text('通知权限'),
    subtitle: Text(switch (_status) {
      'enabled' => '已开启',
      'blocked' => '未开启 · 点此打开系统设置',
      'channelBlocked' => '音乐播放通知已关闭 · 点此设置',
      _ => '查看系统通知设置',
    }),
    trailing: const Icon(Icons.open_in_new_rounded),
    onTap: () async {
      final value = await NotificationAccess.invoke('openSettings');
      if (value != 'opened' && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请在系统设置 → 应用 → LX Mobile 中打开通知')),
        );
      }
    },
  );
}
