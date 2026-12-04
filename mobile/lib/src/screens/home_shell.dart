import 'package:flutter/material.dart';

import 'browse_screen.dart';
import 'chat_screen.dart';
import 'tv_screen.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';
import '../services/release_notification_service.dart';
import '../widgets/top_bar.dart';

import 'package:go_router/go_router.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, this.openTv = false, this.openChat = false});
  final bool openTv, openChat;
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  static const _launcherClearance = 76.0;
  var _draft = TextEditingValue.empty;
  final _chatScroll = PageStorageBucket();
  LocalHistoryEntry? _tvHistory;
  bool _chatOpen = false;

  bool get _showTv => _tvHistory != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !ref.read(appControllerProvider).demoMode) {
        ReleaseNotificationService.instance.start(
          ref.read(nexApiClientProvider),
          (path) {
            if (mounted) context.push(path);
          },
        );
      }
      if (mounted) _openRequestedSurface();
    });
  }

  @override
  void didUpdateWidget(HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!oldWidget.openTv && widget.openTv) ||
        (!oldWidget.openChat && widget.openChat)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openRequestedSurface();
      });
    }
  }

  void _openRequestedSurface() {
    if (widget.openTv) _switchTv(true);
    if (widget.openChat) _openChat();
  }

  void _clearEntryRoute() {
    // Let the modal or local Navigator history finish popping before
    // replacing a deep-link query. The Home page keeps the same route key.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (widget.openTv || widget.openChat)) {
        context.replace('/home');
      }
    });
  }

  void _switchTv(bool showTv) {
    if (showTv == _showTv) return;
    FocusScope.of(context).unfocus();
    if (!showTv) {
      _tvHistory!.remove();
      return;
    }
    final history = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (!mounted || _tvHistory == null) return;
        setState(() => _tvHistory = null);
        ref.read(appControllerProvider.notifier).refreshIfStale();
        if (widget.openTv) _clearEntryRoute();
      },
    );
    setState(() => _tvHistory = history);
    ModalRoute.of(context)!.addLocalHistoryEntry(history);
  }

  Future<void> _openChat() async {
    if (_chatOpen) return;
    FocusScope.of(context).unfocus();
    setState(() => _chatOpen = true);
    var expanded = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      requestFocus: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      clipBehavior: Clip.antiAlias,
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
          final fullHeight = expanded || keyboardOpen;
          return FractionallySizedBox(
            heightFactor: fullHeight ? 1 : .82,
            child: PageStorage(
              bucket: _chatScroll,
              child: ChatScreen(
                initialDraft: _draft,
                onDraftChanged: (value) => _draft = value,
                expanded: fullHeight,
                onResize: () {
                  if (keyboardOpen) FocusScope.of(context).unfocus();
                  update(() => expanded = !fullHeight);
                },
                onClose: () {
                  FocusScope.of(context).unfocus();
                  Navigator.of(context).pop();
                },
              ),
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    setState(() => _chatOpen = false);
    if (widget.openChat) _clearEntryRoute();
  }

  @override
  void dispose() {
    _tvHistory = null;
    ReleaseNotificationService.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: false,
    appBar: NexTopBar(
      automaticallyImplyLeading: false,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(55),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 7),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.movie_filter_outlined, size: 18),
                label: Text('Streaming'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.live_tv_outlined, size: 18),
                label: Text('TV'),
              ),
            ],
            selected: {_showTv},
            showSelectedIcon: false,
            expandedInsets: EdgeInsets.zero,
            onSelectionChanged: (selection) => _switchTv(selection.single),
          ),
        ),
      ),
    ),
    body: Builder(
      builder: (context) => MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: IndexedStack(
          index: _showTv ? 1 : 0,
          children: [
            TickerMode(
              enabled: !_showTv && !_chatOpen,
              child: const BrowseScreen(
                showHeader: false,
                bottomClearance: _launcherClearance,
              ),
            ),
            TickerMode(
              enabled: _showTv && !_chatOpen,
              child: TvScreen(
                showHeader: false,
                bottomClearance: _launcherClearance,
                active:
                    _showTv &&
                    !_chatOpen &&
                    (ModalRoute.isCurrentOf(context) ?? true),
              ),
            ),
          ],
        ),
      ),
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _openChat,
      tooltip: 'Open Chat',
      icon: const Icon(Icons.chat_bubble_outline),
      label: const Text('Chat'),
    ),
  );
}
