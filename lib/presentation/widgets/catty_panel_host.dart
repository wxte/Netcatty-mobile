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
  // Fractions of the usable viewport survive keyboard changes and rotation.
  Offset _dock = const Offset(1, .55);
  bool _dragging = false;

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
    setState(() {
      _expanded = true;
      _dragging = false;
    });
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
              // Typing in Catty should not resize the SSH pty behind it.
              child: MediaQuery(
                data: _expanded
                    ? MediaQuery.of(context).copyWith(
                        padding: MediaQuery.viewPaddingOf(context),
                        viewInsets: EdgeInsets.zero)
                    : MediaQuery.of(context),
                child:
                    ExcludeSemantics(excluding: _expanded, child: widget.child),
              ),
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
    final width =
        (media.textScaler.scale(13) * 6.2 + 44).clamp(118.0, 180.0).toDouble();
    const height = 46.0;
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
    final dx = right - left;
    final dy = bottom - top;
    void snapToEdge() {
      setState(() {
        _dock = Offset(_dock.dx < .5 ? 0 : 1, _dock.dy);
        _dragging = false;
      });
    }

    final (icon, label) = switch (_status) {
      'running' => (Icons.hourglass_top, localized('处理中')),
      'approval' => (Icons.pan_tool_outlined, localized('待确认')),
      'done' => (Icons.check_circle_outline, localized('已回答')),
      'failed' => (Icons.error_outline, localized('出错')),
      _ => (Icons.auto_awesome, 'Catty'),
    };
    return AnimatedPositioned(
      duration:
          _dragging || media.disableAnimations || media.viewInsets.bottom > 0
              ? Duration.zero
              : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      left: left + _dock.dx * dx,
      top: top + _dock.dy * dy,
      width: width,
      height: height,
      child: GestureDetector(
        onPanStart: (_) => setState(() => _dragging = true),
        onPanUpdate: (d) => setState(() {
          _dock = Offset(
            dx == 0 ? _dock.dx : (_dock.dx + d.delta.dx / dx).clamp(0.0, 1.0),
            dy == 0 ? _dock.dy : (_dock.dy + d.delta.dy / dy).clamp(0.0, 1.0),
          );
        }),
        onPanEnd: (_) => snapToEdge(),
        onPanCancel: snapToEdge,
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
