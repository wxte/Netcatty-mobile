import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';

void main() {
  test('full auto has no command cap by default, including old settings', () {
    expect(const AppSettings().aiAutoCommandLimit, 0);
    final legacy = AppSettings.fromJson({'aiApprovalMode': 'auto'});
    expect(legacy.aiAutoCommandLimit, 0);
    expect(legacy.aiApprovalMode, 'auto');
  });

  test('full auto limit persists independently of mode and other fields', () {
    for (final limit in [0, 1, 15, 80, 200000]) {
      final settings = const AppSettings(aiReasoningEffort: 'max')
          .copyWith(aiAutoCommandLimit: limit)
          .copyWith(aiApprovalMode: 'confirm');
      final saved = AppSettings.fromJson(settings.toJson());
      expect(saved.aiApprovalMode, 'confirm');
      expect(saved.aiReasoningEffort, 'max');
      expect(saved.aiAutoCommandLimit, limit);
    }
  });

  test('corrupt saved command limits do not imply unlimited permission', () {
    for (final value in [-4, '0', null, true, 1.5, '']) {
      final settings = AppSettings.fromJson({'aiAutoCommandLimit': value});
      expect(settings.aiAutoCommandLimit, defaultLimitedAiCommands);
    }
  });

  test('legacy single AI model migrates into the model list', () {
    final settings = AppSettings.fromJson({
      'aiModel': 'custom-model',
    });

    expect(settings.aiModel, 'custom-model');
    expect(settings.aiModels, ['custom-model']);
    expect(settings.aiIncludeTerminalContext, isFalse);
    expect(settings.aiReasoningEffort, defaultAiReasoningEffort);
  });

  test('AI model list is normalized and privacy choice round-trips', () {
    final settings = AppSettings.fromJson({
      'aiModel': 'model-b',
      'aiModels': ['model-a', 'model-b', 'model-a', '  '],
      'aiIncludeTerminalContext': true,
      'aiReasoningEffort': 'high',
    });
    final restored = AppSettings.fromJson(settings.toJson());

    expect(restored.aiModels, ['model-a', 'model-b']);
    expect(restored.aiModel, 'model-b');
    expect(restored.aiIncludeTerminalContext, isTrue);
    expect(restored.aiReasoningEffort, 'high');
  });

  test('all reasoning levels and Ultra survive saving and reopening', () {
    for (final value in [
      'default',
      'minimal',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
      'ultra'
    ]) {
      final settings = AppSettings(aiReasoningEffort: value);
      expect(AppSettings.fromJson(settings.toJson()).aiReasoningEffort, value);
    }
  });

  test('unsupported reasoning effort falls back to provider default', () {
    final settings = AppSettings.fromJson({
      'aiReasoningEffort': 'ultra-unknown',
    });

    expect(settings.aiReasoningEffort, defaultAiReasoningEffort);
  });
}
