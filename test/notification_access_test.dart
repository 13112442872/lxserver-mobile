import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lxserver_mobile/features/settings/notification_access.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(NotificationAccess.channel, null),
  );

  testWidgets('首次前台播放触发一次，后台和恢复队列不触发', (tester) async {
    var requests = 0;
    messenger.setMockMethodCallHandler(NotificationAccess.channel, (
      call,
    ) async {
      expect(call.method, 'requestOnce');
      requests++;
      return 'handled';
    });
    final player = ValueNotifier(false);
    addTearDown(player.dispose);
    NotificationAccess.onFirstPlayback(player, () => player.value);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    player.value = true;
    await tester.pump();
    expect(requests, 0);
    player.value = false;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(requests, 0);
    player.value = true;
    await tester.pump();
    player.value = false;
    player.value = true;
    await tester.pump();
    expect(requests, 1);
  });

  testWidgets('通知设置往返：应用关闭、渠道关闭及已开启', (tester) async {
    var status = 'blocked';
    var opened = false;
    messenger.setMockMethodCallHandler(NotificationAccess.channel, (
      call,
    ) async {
      if (call.method == 'openSettings') {
        opened = true;
        return 'opened';
      }
      expect(call.method, 'status');
      return status;
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: NotificationSettingsTile())),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('未开启'), findsOneWidget);
    await tester.tap(find.text('通知权限'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);
    for (final value in ['channelBlocked', 'enabled']) {
      status = value;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(value == 'enabled' ? '已开启' : '音乐播放通知已关闭'),
        findsOneWidget,
      );
    }
  });
}
