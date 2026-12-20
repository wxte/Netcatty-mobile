import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/widgets/host_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'iPhone Next moves through the connection fields and number pad can be dismissed',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: const HostEditor(),
      ),
    ));
    await tester.pumpAndSettle();
    final inputs = find.byType(EditableText);
    await tester.tap(inputs.first);
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      expect(tester.widget<EditableText>(inputs.at(i)).textInputAction,
          TextInputAction.next);
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(inputs.at(i + 1)).focusNode.hasFocus,
          isTrue);
    }
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起键盘'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<EditableText>(inputs.at(3)).focusNode.hasFocus, isFalse);
  });

  testWidgets('saving at the bottom of a narrow sheet reveals an invalid port',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final host = HostProfile.create(
        id: 'demo',
        label: 'Host',
        hostname: 'server.example',
        username: 'root');
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(home: HostEditor(host: host)),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).at(3), '99999');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final scroll =
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(EditableText).at(3)).dy, lessThan(0));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('端口无效'), findsOneWidget);
    expect(tester.getTopLeft(find.text('端口无效')).dy, greaterThan(56));
    expect(tester.getBottomLeft(find.text('端口无效')).dy, lessThan(568));
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing a label preserves the exact saved password',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final host = HostProfile.create(
            id: 'demo',
            label: 'First',
            hostname: 'example.invalid',
            username: 'root')
        .copyWith(password: '  example  ');
    HostProfile? saved;
    await tester.pumpWidget(ProviderScope(
      overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
          home: Builder(
              builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () async {
                          saved = await showModalBottomSheet<HostProfile>(
                            context: context,
                            isScrollControlled: true,
                            builder: (_) => HostEditor(host: host),
                          );
                        },
                        child: const Text('Edit')),
                  ))),
    ));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, 'Second');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved?.label, 'Second');
    expect(saved?.password, '  example  ');
  });

  testWidgets('host editor keeps full sheet height when keyboard is visible',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: 300)),
            child: HostEditor(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.getSize(find.byType(Scaffold)).height, greaterThan(800));
    expect(find.byType(ListView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('advanced timeout descriptions use complete responsive rows',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(home: HostEditor()),
      ),
    );
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('Keepalive 间隔'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();

    expect(find.text('Keepalive 间隔'), findsOneWidget);
    expect(find.text('连接超时'), findsOneWidget);
    expect(find.text('认证超时'), findsOneWidget);
    expect(find.text('每隔多少秒发送一次保活消息'), findsOneWidget);
    expect(find.text('建立 TCP 连接的最长等待时间'), findsOneWidget);
    expect(find.text('SSH 身份认证的最长等待时间'), findsOneWidget);
    expect(
      tester.getCenter(find.text('Keepalive 间隔')).dy,
      lessThan(tester.getCenter(find.text('连接超时')).dy),
    );
    expect(
      tester.getCenter(find.text('连接超时')).dy,
      lessThan(tester.getCenter(find.text('认证超时')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('existing host exposes delete action with callback',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    var deleted = false;
    final host = HostProfile.create(
      id: 'host-1',
      label: 'Example',
      hostname: 'example.com',
      username: 'root',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          home: HostEditor(
            host: host,
            onDelete: () async {
              deleted = true;
              return false;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('delete-host-from-editor')),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-host-from-editor')));
    await tester.pump();

    expect(deleted, isTrue);
  });

  testWidgets('successful host deletion closes the editor sheet',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final host = HostProfile.create(
      id: 'host-1',
      label: 'Example',
      hostname: 'example.com',
      username: 'root',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => HostEditor(
                    host: host,
                    onDelete: () async => true,
                  ),
                ),
                child: const Text('Edit'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('delete-host-from-editor')),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-host-from-editor')));
    await tester.pumpAndSettle();

    expect(find.byType(HostEditor), findsNothing);
    expect(find.text('Edit'), findsOneWidget);
  });
}
