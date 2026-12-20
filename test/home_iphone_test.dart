import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/home_navigation.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/http_client_provider.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/home_shell.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/glass.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

class _OfflineSessions extends SessionController {
  _OfflineSessions(Ref ref)
      : super(SshService(), ref.read(vaultControllerProvider.notifier), ref) {
    state = SessionState(sessions: [
      ActiveTerminalSession(
        id: 'terminal',
        host: HostProfile.create(
          id: 'test',
          label: 'Terminal',
          hostname: 'example.invalid',
          username: 'user',
        ),
        terminal: Terminal(),
        verifyHostKey: (_, __, ___) async => false,
        keyboardInteractive: null,
      ),
    ]);
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));
Finder _tab(String label) =>
    find.descendant(of: find.byType(GlassTabBar), matching: find.text(label));

Future<ProviderContainer> _mount(WidgetTester tester, Size size,
    {FakeViewPadding padding = const FakeViewPadding(),
    bool reduceMotion = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewPadding = padding;
  tester.view.padding = padding;
  addTearDown(tester.view.reset);
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({});
  PackageInfo.setMockInitialValues(
      appName: 'Netcatty',
      packageName: 'app.netcatty.mobile',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '');
  final repository = await VaultRepository.open();
  final client = MockClient((request) async => http.Response(
      '{"tag_name":"v1.0.0","html_url":"https://example.invalid"}', 200));
  addTearDown(client.close);
  await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        httpClientProvider.overrideWithValue(client),
        sessionControllerProvider.overrideWith(_OfflineSessions.new),
      ],
      child: MaterialApp(
        theme: NetcattyTheme.build(Brightness.light, NetcattyTheme.defaultId),
        builder: (context, child) => MediaQuery(
          data:
              MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: const HomeShell(),
      )));
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(HomeShell)),
      listen: false);
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets(
      'iPhone SE navigation preserves search and excludes hidden terminal input',
      (tester) async {
    final container = await _mount(tester, const Size(320, 568),
        padding: const FakeViewPadding(top: 20));
    final hidden = find.byType(TerminalView, skipOffstage: false);
    final original = tester.state<TerminalViewState>(hidden);
    expect(tester.widget<TerminalView>(hidden).focusNode!.canRequestFocus,
        isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    final search = find.byType(TextField).first;
    await tester.enterText(search, 'server');
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(_tab('终端'));
    await tester.pumpAndSettle();
    expect(container.read(homeTabProvider), 1);
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView));
    if (!terminal.focusNode!.hasFocus) {
      await tester.tap(_key('terminal-action-hide-keyboard'));
      await tester.pumpAndSettle();
    }
    expect(terminal.focusNode!.hasFocus, isTrue);
    await tester.tap(_tab('设置'));
    await tester.pumpAndSettle();
    expect(container.read(homeTabProvider), 4);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(terminal.focusNode!.hasFocus, isFalse);
    expect(find.text('Netcatty Mobile'), findsOneWidget);
    await tester.ensureVisible(_key('settings-terminal'));
    await tester.tap(_key('settings-terminal'));
    await tester.pumpAndSettle();
    expect(_key('terminal-ime-suggestions'), findsOneWidget);
    await tester.dragFrom(const Offset(1, 200), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(_key('settings-terminal').hitTestable(), findsOneWidget);
    await tester.tap(_tab('保险库'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, 'server');
    expect(tester.state<TerminalViewState>(hidden), same(original));
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets(
      'VoiceOver tab actions can dismiss terminal input and change pages at larger type',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = await _mount(tester, const Size(320, 568),
        padding: const FakeViewPadding(top: 20));
    tester.semantics.tap(find.semantics.byLabel('终端'));
    await tester.pumpAndSettle();
    expect(container.read(homeTabProvider), 1);
    final pane = tester.widget<TerminalView>(find.byType(TerminalView));
    if (!pane.focusNode!.hasFocus) {
      await tester.tap(_key('terminal-action-hide-keyboard'));
      await tester.pumpAndSettle();
    }
    expect(tester.testTextInput.isVisible, isTrue);
    tester.semantics.tap(find.semantics.byLabel('终端'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(container.read(homeTabProvider), 1);
    tester.semantics.tap(find.semantics.byLabel('片段'));
    await tester.pumpAndSettle();
    expect(container.read(homeTabProvider), 3);
    expect(find.text('命令片段'), findsOneWidget);
    tester.semantics.tap(find.semantics.byLabel('设置'));
    await tester.pumpAndSettle();
    expect(find.text('Netcatty Mobile'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets(
      'iPhone landscape respects notch insets, keyboard, and reduced motion',
      (tester) async {
    final container = await _mount(tester, const Size(852, 393),
        padding: const FakeViewPadding(left: 59, right: 59, bottom: 21),
        reduceMotion: true);
    final indicator = _key('glass-tab-indicator');
    expect(tester.getRect(indicator).left, greaterThanOrEqualTo(59));
    await tester.tap(_tab('设置'));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(indicator).right, lessThanOrEqualTo(852 - 59));
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(_tab('设置')).dx, 1));
    await tester.tap(_tab('终端'));
    await tester.pumpAndSettle();
    tester.view.padding = const FakeViewPadding(left: 59, right: 59);
    tester.view.viewInsets = const FakeViewPadding(bottom: 195);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(homeTabProvider), 1);
    expect(_key('terminal-action-hide-keyboard').hitTestable(), findsOneWidget);
    final pane = tester.getRect(find.byType(TerminalView));
    expect(pane.left, greaterThanOrEqualTo(59));
    expect(pane.right, lessThanOrEqualTo(852 - 59));
    expect(pane.height, greaterThan(80));
    expect(tester.getRect(_key('terminal-action-hide-keyboard')).bottom,
        lessThanOrEqualTo(393 - 195));
    expect(tester.takeException(), isNull);
  }, variant: ios);
}
