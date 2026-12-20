import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/vault_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'iPhone landscape vault search clears filters and keeps results usable with keyboard up',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(812, 375);
    tester.view.padding =
        const FakeViewPadding(left: 44, right: 44, bottom: 21);
    addTearDown(tester.view.reset);
    const channel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'demo',
            'label': 'Server',
            'hostname': 'demo.example',
            'username': 'root',
            'group': 'Main'
          },
        ],
        'customGroups': ['Main'],
      }),
    });
    final repository = await VaultRepository.open();
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: const Scaffold(body: VaultScreen())),
    ));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('vault-search'));
    await tester.enterText(search, '  ROOT@demo.example:22  ');
    tester.view.viewInsets = const FakeViewPadding(bottom: 212);
    await tester.pumpAndSettle();
    expect(find.text('Server'), findsOneWidget);
    expect(tester.getTopLeft(search).dx, greaterThanOrEqualTo(44));
    await tester.enterText(search, 'missing');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的主机'), findsOneWidget);
    expect(find.text('还没有服务器'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('vault-clear-search')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(find.text('Server'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    tester.view.physicalSize = const Size(320, 568);
    tester.view.padding = const FakeViewPadding(top: 20);
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vault-add-host')).hitTestable(),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vault-group-chip-Main')));
    await tester.enterText(search, 'missing');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('清除筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(find.text('Server'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.byType(ChoiceChip).first).selected,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vault group labels are centered inside a stable chip area',
      (tester) async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Server',
            'hostname': '192.0.2.10',
            'username': 'root',
            'group': '生产',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': ['生产'],
      }),
    });
    final repository = await VaultRepository.open();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(
          home: Scaffold(body: VaultScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final chip = find.byKey(const ValueKey('vault-group-chip-all'));
    final label = find.text('全部');
    expect(chip, findsOneWidget);
    expect(label, findsOneWidget);
    final chipCenter = tester.getCenter(chip);
    final labelCenter = tester.getCenter(label);
    expect((chipCenter.dx - labelCenter.dx).abs(), lessThan(1));
    expect((chipCenter.dy - labelCenter.dy).abs(), lessThan(1));
    expect(tester.getSize(chip).height, 36);
  });

  testWidgets(
      'landscape host menu respects the notch and scrolls above the keyboard',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(812, 375);
    tester.view.padding =
        const FakeViewPadding(left: 44, right: 44, bottom: 21);
    addTearDown(tester.view.reset);
    const channel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'example',
            'label': 'Server',
            'hostname': 'demo.example',
            'username': 'root'
          },
        ],
      }),
    });
    final repository = await VaultRepository.open();
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: const Scaffold(body: VaultScreen())),
    ));
    await tester.pumpAndSettle();
    final delete = find.text('删除');
    final action =
        find.ancestor(of: delete, matching: find.byType(InkWell)).first;
    for (final keyboard in [0.0, 212.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Server'));
      await tester.pumpAndSettle();
      if (keyboard > 0) {
        expect(delete.hitTestable(), findsNothing);
        await tester.drag(find.text('复制 IP'), const Offset(0, -150));
        await tester.pumpAndSettle();
      }
      expect(delete.hitTestable(), findsOneWidget);
      final rect = tester.getRect(action);
      expect(rect.left, greaterThanOrEqualTo(44));
      expect(rect.right, lessThanOrEqualTo(812 - 44));
      expect(rect.bottom,
          lessThanOrEqualTo(375 - (keyboard == 0 ? 21 : keyboard)));
      // The menu should return a selection. Never confirm the deletion.
      tester.view.viewInsets = const FakeViewPadding();
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text('删除服务器？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('Server'), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press opens a context menu that copies the IP',
      (tester) async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(secureStorageChannel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Server',
            'hostname': '192.0.2.10',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': const [],
      }),
    });
    final repository = await VaultRepository.open();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(
          home: Scaffold(body: VaultScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Server').first);
    await tester.pumpAndSettle();
    // iOS-style context menu with the actions and a lifted preview.
    expect(find.text('查看详情'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('root@192.0.2.10:22'), findsWidgets);

    await tester.tap(find.text('复制 IP'));
    await tester.pumpAndSettle();
    expect(copied, '192.0.2.10');
    expect(find.text('查看详情'), findsNothing);
    expect(find.text('已复制 IP'), findsOneWidget);
  });
}
