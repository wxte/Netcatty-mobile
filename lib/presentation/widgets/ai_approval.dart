import 'package:flutter/material.dart';

import '../../infrastructure/ai/ai_agent_step.dart';
import '../localization/localized_widgets.dart';

Future<bool> confirmFullAuto(BuildContext context, {required int limit}) async {
  final label = localized('完全自动的命令上限');
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          icon: const Icon(Icons.bolt),
          title: const LText('切换到完全自动？'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const LText(
                  'Catty 会自己执行修改系统的命令（安装、重启服务、修改配置等），只有删除、格式化、重启机器等高危命令才会先问你。建议只在你清楚任务内容时使用。'),
              const SizedBox(height: 12),
              if (limit == 0)
                const LText('当前不限命令次数，可能增加用量和费用。可在执行权限设置中自定义。')
              else
                Text('$label · $limit'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const LText('切换'),
            ),
          ],
        ),
      ) ??
      false;
}

/// Labels and visuals for Catty Agent permission modes, shared by the chat
/// and the settings page.
extension AiApprovalModeLabels on AiApprovalMode {
  String get label => switch (this) {
        AiApprovalMode.suggest => '仅建议',
        AiApprovalMode.confirm => '每步确认',
        AiApprovalMode.readOnly => '只读自动',
        AiApprovalMode.auto => '完全自动',
      };

  /// Two characters for the compact chip next to the input field.
  String get shortLabel => switch (this) {
        AiApprovalMode.suggest => '建议',
        AiApprovalMode.confirm => '确认',
        AiApprovalMode.readOnly => '只读',
        AiApprovalMode.auto => '自动',
      };

  String get description => switch (this) {
        AiApprovalMode.suggest => '只给出命令建议，由你粘贴或执行',
        AiApprovalMode.confirm => '自己执行命令，每条命令都先问你',
        AiApprovalMode.readOnly => '查看类命令自动执行，修改系统的命令先问你',
        AiApprovalMode.auto => '自动执行，只有删除、重启等高危命令先问你',
      };

  IconData get icon => switch (this) {
        AiApprovalMode.suggest => Icons.lightbulb_outline,
        AiApprovalMode.confirm => Icons.back_hand_outlined,
        AiApprovalMode.readOnly => Icons.shield_outlined,
        AiApprovalMode.auto => Icons.bolt,
      };

  Color color(ColorScheme scheme) => switch (this) {
        AiApprovalMode.suggest => scheme.onSurfaceVariant,
        AiApprovalMode.confirm => scheme.primary,
        AiApprovalMode.readOnly => const Color(0xff2e9e5b),
        AiApprovalMode.auto => const Color(0xffd9822b),
      };
}
