import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/settings_controller.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/http_client_provider.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

Finder _key(String name) => find.byKey(ValueKey(name));

Future<void> _tap(WidgetTester tester, String name) async {
  final target = _key(name);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 180,
        scrollable: find.byType(Scrollable).first);
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<VaultRepository> _openPermissions(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 568);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  PackageInfo.setMockInitialValues(
    appName: 'Netcatty',
    packageName: 'app.netcatty.mobile',
    version: '1.0.0',
    buildNumber: '1',
    buildSignature: '',
  );
  final repo = await VaultRepository.open();
  await repo.saveSettings(const AppSettings(aiApprovalMode: 'auto'));
  final client = MockClient((_) async => http.Response(
      '{"tag_name":"v1.0.0","html_url":"https://example.invalid"}', 200));
  addTearDown(client.close);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      vaultRepositoryProvider.overrideWithValue(repo),
      httpClientProvider.overrideWithValue(client),
    ],
    child: const MaterialApp(home: Scaffold(body: SettingsScreen())),
  ));
  await tester.pumpAndSettle();
  await _tap(tester, 'settings-agent');
  return repo;
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets(
      'custom full-auto limit is saved above the keyboard and can be removed',
      (tester) async {
    final repo = await _openPermissions(tester);
    final container = ProviderScope.containerOf(
        tester.element(find.byType(SettingsScreen)),
        listen: false);
    await _tap(tester, 'ai-limit-custom');
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pumpAndSettle();
    final input = _key('ai-limit-input');
    await tester.enterText(input, '73');
    await tester.pumpAndSettle();
    await repo.saveSettings(
        (await repo.loadSettings()).copyWith(aiReasoningEffort: 'max'));
    expect(tester.getBottomRight(_key('ai-limit-save')).dy, lessThan(308));
    await _tap(tester, 'ai-limit-save');
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    final settings = await repo.loadSettings();
    expect(settings.aiAutoCommandLimit, 73);
    expect(settings.aiReasoningEffort, 'max');
    expect(settings.aiApprovalMode, 'auto');
    expect(container.read(settingsControllerProvider).aiAutoCommandLimit, 73);
    expect(find.text('73'), findsOneWidget);
    await _tap(tester, 'ai-limit-unlimited');
    expect((await repo.loadSettings()).aiAutoCommandLimit, 0);
    expect(container.read(settingsControllerProvider).aiAutoCommandLimit, 0);
    expect(
        tester.widget<ListTile>(_key('ai-limit-unlimited')).selected, isTrue);
  }, variant: ios);

  testWidgets('invalid input and dismissing the sheet keep the prior cap',
      (tester) async {
    final repo = await _openPermissions(tester);
    await _tap(tester, 'ai-limit-custom');
    final input = _key('ai-limit-input');
    await tester.enterText(input, '34');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((await repo.loadSettings()).aiAutoCommandLimit, 34);
    await _tap(tester, 'ai-limit-custom');
    expect(
        find.descendant(of: input, matching: find.text('34')), findsOneWidget);
    tester.view.physicalSize = const Size(812, 375);
    tester.view.padding = const FakeViewPadding(left: 44, right: 44);
    tester.view.viewInsets = const FakeViewPadding(bottom: 212);
    await tester.pumpAndSettle();
    for (final text in [
      '',
      '0',
      '-2',
      '2.5',
      '3 words',
      '99999999999999999999999'
    ]) {
      await tester.enterText(input, text);
      await tester.pumpAndSettle();
      expect(
          tester.widget<TextButton>(_key('ai-limit-save')).onPressed, isNull);
      expect(tester.getBottomRight(_key('ai-limit-save')).dy,
          lessThanOrEqualTo(163));
      expect(input.hitTestable(), findsOneWidget);
    }
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect((await repo.loadSettings()).aiAutoCommandLimit, 34);
    expect(tester.takeException(), isNull);
  }, variant: ios);
}
