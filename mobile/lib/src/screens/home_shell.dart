import 'package:flutter/material.dart';

import 'browse_screen.dart';
import 'chat_screen.dart';
import 'tv_screen.dart';
import 'upcoming_movies.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';
import '../services/release_notification_service.dart';
import '../widgets/top_bar.dart';

import 'package:go_router/go_router.dart';

enum _HomeSurface { home, tv, cinemas }

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({
    super.key,
    this.openTv = false,
    this.openCinemas = false,
    this.openChat = false,
  });
  final bool openTv, openCinemas, openChat;
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  static const _launcherClearance = 76.0;
  var _draft = TextEditingValue.empty;
  final _chatScroll = PageStorageBucket();
  LocalHistoryEntry? _surfaceHistory;
  var _surface = _HomeSurface.home;
  bool _chatOpen = false;
  bool _visitedCinemas = false;

  bool get _isHome => _surface == _HomeSurface.home;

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
        (!oldWidget.openCinemas && widget.openCinemas) ||
        (!oldWidget.openChat && widget.openChat)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openRequestedSurface();
      });
    }
  }

  void _openRequestedSurface() {
    if (widget.openCinemas) {
      _show(_HomeSurface.cinemas);
    } else if (widget.openTv) {
      _show(_HomeSurface.tv);
    }
    if (widget.openChat) _openChat();
  }

  void _clearEntryRoute() {
    // Let the modal or local Navigator history finish popping before
    // replacing a deep-link query. The Home page keeps the same route key.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (widget.openTv || widget.openCinemas || widget.openChat)) {
        context.replace('/home');
      }
    });
  }

  void _show(_HomeSurface surface) {
    if (surface == _surface) return;
    FocusScope.of(context).unfocus();
    if (surface == _HomeSurface.home) {
      _surfaceHistory?.remove();
      return;
    }
    setState(() {
      _surface = surface;
      if (surface == _HomeSurface.cinemas) _visitedCinemas = true;
    });
    if (_surfaceHistory != null) return;
    final history = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (!mounted || _surfaceHistory == null) return;
        setState(() {
          _surfaceHistory = null;
          _surface = _HomeSurface.home;
        });
        ref.read(appControllerProvider.notifier).refreshIfStale();
        if (widget.openTv || widget.openCinemas) _clearEntryRoute();
      },
    );
    _surfaceHistory = history;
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
    _surfaceHistory = null;
    ReleaseNotificationService.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = !_chatOpen && (ModalRoute.isCurrentOf(context) ?? true);
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: NexTopBar(
        automaticallyImplyLeading: false,
        title: switch (_surface) {
          _HomeSurface.home => 'Nex',
          _HomeSurface.tv => 'TV Guide',
          _HomeSurface.cinemas => 'Coming to cinemas',
        },
        showMark: _isHome,
        showSearch: _isHome,
        showNotifications: true,
        leading: _isHome
            ? null
            : IconButton(
                tooltip: 'Back to Home',
                icon: const BackButtonIcon(),
                onPressed: () => _show(_HomeSurface.home),
              ),
      ),
      body: Builder(
        builder: (context) => MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: IndexedStack(
            index: _surface.index,
            children: [
              TickerMode(
                enabled: _isHome && visible,
                child: BrowseScreen(
                  showHeader: false,
                  bottomClearance: _launcherClearance,
                  secondaryActions: _HomeLinks(
                    onTv: () => _show(_HomeSurface.tv),
                    onCinemas: () => _show(_HomeSurface.cinemas),
                  ),
                ),
              ),
              TickerMode(
                enabled: _surface == _HomeSurface.tv && visible,
                child: TvScreen(
                  showHeader: false,
                  bottomClearance: _launcherClearance,
                  active: _surface == _HomeSurface.tv && visible,
                ),
              ),
              if (_visitedCinemas)
                TickerMode(
                  enabled: _surface == _HomeSurface.cinemas && visible,
                  child: UpcomingMovies(
                    key: ValueKey(
                      ref.watch(
                        appControllerProvider.select((state) => state.country),
                      ),
                    ),
                    active: _surface == _HomeSurface.cinemas && visible,
                    showHeading: false,
                    bottomClearance: _launcherClearance,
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
}

class _HomeLinks extends StatelessWidget {
  const _HomeLinks({required this.onTv, required this.onCinemas});
  final VoidCallback onTv, onCinemas;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = TextButton.styleFrom(
      foregroundColor: theme.colorScheme.onSurfaceVariant,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      iconSize: 16,
      textStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Wrap(
        spacing: 4,
        children: [
          TextButton.icon(
            style: style,
            onPressed: onTv,
            icon: const Icon(Icons.live_tv_outlined),
            label: const Text('TV Guide'),
          ),
          TextButton.icon(
            style: style,
            onPressed: onCinemas,
            icon: const Icon(Icons.event_outlined),
            label: const Text('Coming to cinemas'),
          ),
        ],
      ),
    );
  }
}
