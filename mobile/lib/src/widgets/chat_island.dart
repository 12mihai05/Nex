import 'package:flutter/material.dart';

import '../screens/chat_screen.dart';

class ChatIsland extends StatefulWidget {
  const ChatIsland({
    super.key,
    required this.launcher,
    required this.animation,
    required this.initialDraft,
    required this.onDraftChanged,
    required this.scrollStorage,
  });

  final Rect launcher;
  final Animation<double> animation;
  final TextEditingValue initialDraft;
  final ValueChanged<TextEditingValue> onDraftChanged;
  final PageStorageBucket scrollStorage;

  @override
  State<ChatIsland> createState() => _ChatIslandState();
}

class _ChatIslandState extends State<ChatIsland> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboardOpen = media.viewInsets.bottom > 0;
    final fullscreen = _expanded || keyboardOpen;
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final viewport = Offset.zero & size;
        final unobscured = Rect.fromLTRB(
          0,
          0,
          size.width,
          size.height - media.viewInsets.bottom,
        );
        final safe = media.viewPadding;
        final safeRect = Rect.fromLTRB(
          safe.left,
          safe.top,
          size.width - safe.right,
          size.height - safe.bottom,
        );
        final island = Rect.fromCenter(
          center: safeRect.center,
          width: safeRect.width * .88,
          height: safeRect.height * .88,
        );
        return TweenAnimationBuilder<double>(
          tween: Tween(end: fullscreen ? 1 : 0),
          duration: media.disableAnimations || keyboardOpen
              ? Duration.zero
              : const Duration(milliseconds: 240),
          curve: Curves.easeInOutCubic,
          builder: (context, fill, child) {
            final panel = Rect.lerp(island, unobscured, fill)!;
            final padding = EdgeInsets.fromLTRB(
              (safe.left - panel.left).clamp(0, safe.left),
              (safe.top - panel.top).clamp(0, safe.top),
              (panel.right - viewport.right + safe.right).clamp(0, safe.right),
              (panel.bottom - viewport.bottom + media.padding.bottom).clamp(
                0,
                media.padding.bottom,
              ),
            );
            final chat = MediaQuery(
              data: media.copyWith(
                padding: padding,
                viewPadding: padding,
                viewInsets: EdgeInsets.zero,
              ),
              child: PageStorage(
                bucket: widget.scrollStorage,
                child: ChatScreen(
                  initialDraft: widget.initialDraft,
                  onDraftChanged: widget.onDraftChanged,
                  expanded: fullscreen,
                  onResize: () {
                    if (keyboardOpen) FocusScope.of(context).unfocus();
                    setState(() => _expanded = !fullscreen);
                  },
                  onClose: () {
                    FocusScope.of(context).unfocus();
                    Navigator.of(context).pop();
                  },
                ),
              ),
            );
            return PopScope<void>(
              canPop: !keyboardOpen,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && keyboardOpen) {
                  FocusManager.instance.primaryFocus?.unfocus();
                }
              },
              child: AnimatedBuilder(
                animation: widget.animation,
                child: chat,
                builder: (context, child) {
                  final progress = Curves.easeInOutCubic.transform(
                    widget.animation.value,
                  );
                  final frame = Rect.lerp(widget.launcher, panel, progress)!;
                  final contentOpacity = const Interval(
                    .3,
                    .92,
                  ).transform(progress);
                  final radius = BorderRadius.circular(26 * (1 - fill));
                  return Stack(
                    children: [
                      Positioned.fromRect(
                        rect: frame,
                        child: Material(
                          color: Color.lerp(
                            colors.primaryContainer,
                            colors.surface,
                            progress,
                          ),
                          elevation: 18 * (1 - fill),
                          borderRadius: radius,
                          clipBehavior: Clip.antiAlias,
                          child: IgnorePointer(
                            ignoring:
                                widget.animation.status !=
                                AnimationStatus.completed,
                            child: Opacity(
                              opacity: contentOpacity,
                              child: FittedBox(
                                fit: BoxFit.fill,
                                child: SizedBox(
                                  width: panel.width,
                                  height: panel.height,
                                  child: child,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        );
      },
    );
  }
}
