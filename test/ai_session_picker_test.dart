import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_session_picker.dart';

AiSessionTarget _target(
  String alias, {
  bool Function()? connected,
  bool telnet = false,
  String? hostId,
  String? hostname,
}) =>
    AiSessionTarget(
      alias: alias,
      label: 'Web',
      host: HostProfile.create(
        id: hostId ?? alias,
        label: 'Web',
        hostname: hostname ?? '${hostId ?? alias}.example.org',
        username: 'admin',
        protocol: telnet ? HostProtocol.telnet : HostProtocol.ssh,
        port: telnet ? 23 : 22,
      ),
      readTerminal: () => fail('Picking a session must not read its output'),
      isConnected: connected ?? () => true,
      runner: telnet ? null : SshAgentCommandRunner(() => null),
    );

void main() {
  final primary = _target('T1');
  final apply = find.byKey(const ValueKey('ai-sessions-apply'));
  Finder tile(String alias) => find.byKey(ValueKey('ai-session-$alias'));

  testWidgets('only checked sessions are returned and the primary stays locked',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final telnet = _target('T3', telnet: true);
    final result = pickAiSessions(
      tester.element(find.byType(Scaffold)),
      available: [primary, _target('T2'), telnet, _target('T4', hostId: 'T2')],
      selected: [primary, _target('T2'), _target('T5', connected: () => false)],
      mode: AiApprovalMode.confirm,
      uploadsEnabled: true,
    );
    await tester.pumpAndSettle();
    CheckboxListTile option(String alias) => tester.widget(tile(alias));
    expect(option('T1').value, isTrue);
    expect(option('T1').onChanged, isNull);
    expect(option('T2').value, isTrue);
    expect(option('T3').value, isFalse);
    expect(find.text('仅查看输出'), findsOneWidget);
    expect(find.text('每步确认'), findsWidgets);
    expect(find.text('admin@T3.example.org:23'), findsOneWidget);
    expect(find.text('提问时会将所选终端的近期输出发送给 AI。'), findsOneWidget);

    await tester.ensureVisible(tile('T2'));
    await tester.tap(tile('T2'));
    await tester.pump();
    await tester.ensureVisible(tile('T3'));
    await tester.tap(tile('T3'));
    await tester.pump();
    await tester.scrollUntilVisible(tile('T5'), 120);
    await tester.pumpAndSettle();
    expect(option('T4').value, isFalse);
    expect(option('T5').value, isFalse);
    expect(option('T5').onChanged, isNull);
    expect(find.text('已断开'), findsOneWidget);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(await result, [primary, telnet]);
  });

  testWidgets(
      'a disconnect before Done prompts review before removing a session',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    var connected = true;
    final second = _target('T2', connected: () => connected);
    final result = pickAiSessions(
      tester.element(find.byType(Scaffold)),
      available: [primary, second],
      selected: [primary],
      mode: AiApprovalMode.readOnly,
      uploadsEnabled: false,
    );
    await tester.pumpAndSettle();
    await tester.tap(tile('T2'));
    await tester.pump();
    connected = false;
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.text('分组中的终端已断开，请重新选择终端'), findsOneWidget);
    final offline = tester.widget<CheckboxListTile>(tile('T2'));
    expect(offline.value, isFalse);
    expect(offline.onChanged, isNull);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(await result, [primary]);
  });

  testWidgets('English on a small screen scrolls and Cancel discards edits',
      (tester) async {
    NetcattyLocalizations.use('en');
    addTearDown(() => NetcattyLocalizations.use('zh-CN'));
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      home: const Scaffold(),
    ));
    final selected = [primary];
    final result = pickAiSessions(
      tester.element(find.byType(Scaffold)),
      available: [
        primary,
        for (var i = 2; i < 10; i++) _target('T$i'),
        _target('T10', hostname: '2001:db8:0:1:2:3:4:5'),
      ],
      selected: selected,
      mode: AiApprovalMode.auto,
      uploadsEnabled: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('Select terminals'), findsOneWidget);
    expect(find.textContaining('Terminal sharing is off.'), findsOneWidget);
    await tester.scrollUntilVisible(tile('T10'), 200);
    await tester.pumpAndSettle();
    expect(find.text('admin@[2001:db8:0:1:2:3:4:5]:22'), findsOneWidget);
    await tester.tap(tile('T10'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(selected, [primary]);
    expect(tester.takeException(), isNull);
  });
}
