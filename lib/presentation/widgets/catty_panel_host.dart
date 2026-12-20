import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../localization/localized_widgets.dart';

/// One panel above all home tabs. Minimizing keeps the same widget tree and
/// request alive. Only closing (or leaving HomeShell) releases the caller.
class CattyPanelHost extends StatefulWidget {
  const CattyPanelHost({
    super.key,
    required this.child,
    this.canPop = true,
    this.onPopInvokedWithResult,
  });

  final Widget child;
  final bool canPop;
  final PopInvokedWithResultCallback<Object?>? onPopInvokedWithResult;

  static CattyPanelHostState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<CattyPanelHostState>();

  @override
  State<CattyPanelHost> createState() => CattyPanelHostState();
}

class CattyPanelHostState extends State<CattyPanelHost> {
  Widget? _panel;
  Completer<void>? _closed;
  bool _expanded = false;
  String _status = 'idle';
  Offset? _position;

  Future<void> open(Widget panel) {
    if (_panel == null) {
      _panel = panel;
      _closed = Completer<void>();
      _status = 'idle';
    }
    restore();
    return _closed!.future;
  }

  void minimize() {
    if (!mounted || !_expanded) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _expanded = false);
  }

  void restore() {
    if (!mounted || _panel == null || _expanded) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _expanded = true);
  }

  void status(String kind) {
    if (!mounted || _panel == null || _status == kind) return;
    setState(() => _status = kind);
  }

  void close() {
    if (!mounted || _panel == null) return;
    if (_expanded) FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _panel = null;
      _expanded = false;
    });
    _closed?.complete();
    _closed = null;
  }

  @override
  void dispose() {
    _closed?.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
        canPop: !_expanded && widget.canPop,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && _expanded) {
            minimize();
            return;
          }
          widget.onPopInvokedWithResult?.call(didPop, result);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            ExcludeFocus(
              excluding: _expanded,
              child:
                  ExcludeSemantics(excluding: _expanded, child: widget.child),
            ),
            if (_panel != null)
              Offstage(
                offstage: !_expanded,
                child: ExcludeFocus(
                  excluding: !_expanded,
                  child: TickerMode(
                    enabled: _expanded,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ModalBarrier(
                          color: Colors.black54,
                          semanticsLabel: localized('收起 Catty'),
                          onDismiss: minimize,
                        ),
                        SafeArea(bottom: false, child: _panel!),
                      ],
                    ),
                  ),
                ),
              ),
            if (_panel != null && !_expanded) _restoreButton(context),
          ],
        ),
      );

  Widget _restoreButton(BuildContext context) {
    final media = MediaQuery.of(context);
    final colors = Theme.of(context).colorScheme;
    const width = 118.0, height = 46.0;
    final left = media.padding.left + 8;
    final top = media.padding.top + 8;
    final right =
        math.max(left, media.size.width - media.padding.right - width - 8);
    final bottom = math.max(
        top,
        media.size.height -
            height -
            8 -
            math.max(media.viewInsets.bottom, media.padding.bottom + 72));
    final position = Offset(
      (_position?.dx ?? right).clamp(left, right),
      (_position?.dy ?? bottom - 64).clamp(top, bottom),
    );
    final (icon, label) = switch (_status) {
      'running' => (Icons.hourglass_top, localized('处理中')),
      'approval' => (Icons.pan_tool_outlined, localized('待确认')),
      'done' => (Icons.check_circle_outline, localized('已回答')),
      'failed' => (Icons.error_outline, localized('出错')),
      _ => (Icons.auto_awesome, 'Catty'),
    };
    return Positioned(
      left: position.dx,
      top: position.dy,
      width: width,
      height: height,
      child: GestureDetector(
        onPanUpdate: (d) => setState(() => _position = position + d.delta),
        child: Material(
          elevation: 5,
          color: colors.primaryContainer,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: Tooltip(
            message: localized('恢复 Catty'),
            child: InkWell(
              key: const ValueKey('ai-chat-restore'),
              onTap: restore,
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: colors.onPrimaryContainer),
                const SizedBox(width: 6),
                Flexible(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .labelLarge
                            ?.copyWith(color: colors.onPrimaryContainer))),
                Icon(Icons.expand_less,
                    size: 18, color: colors.onPrimaryContainer),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
