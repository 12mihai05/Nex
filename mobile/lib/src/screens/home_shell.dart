import 'package:flutter/material.dart';

import 'browse_screen.dart';
import 'tv_screen.dart';
import 'upcoming_movies.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';
import '../services/release_notification_service.dart';
import '../widgets/top_bar.dart';
import '../widgets/chat_island.dart';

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
  final _chatLauncher = GlobalKey();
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
    // Let the modal or system Back callback finish before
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
    setState(() {
      _surface = surface;
      if (surface == _HomeSurface.cinemas) _visitedCinemas = true;
    });
    if (surface == _HomeSurface.home) {
      ref.read(appControllerProvider.notifier).refreshIfStale();
      if (widget.openTv || widget.openCinemas) _clearEntryRoute();
    }
  }

  Future<void> _openChat() async {
    if (_chatOpen) return;
    final navigator = Navigator.of(context);
    final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
    final launcher =
        _chatLauncher.currentContext!.findRenderObject()! as RenderBox;
    final origin = launcher.localToGlobal(Offset.zero, ancestor: overlay);
    final bounds = origin & launcher.size;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    FocusScope.of(context).unfocus();
    setState(() => _chatOpen = true);
    final route = RawDialogRoute<void>(
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      requestFocus: false,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 320),
      transitionBuilder: (_, _, _, child) => child,
      pageBuilder: (context, animation, _) => ChatIsland(
        launcher: bounds,
        animation: animation,
        initialDraft: _draft,
        onDraftChanged: (value) => _draft = value,
        scrollStorage: _chatScroll,
      ),
    );
    await navigator.push(route);
    await route.completed;
    if (!mounted) return;
    setState(() => _chatOpen = false);
    if (widget.openChat) _clearEntryRoute();
  }

  @override
  void dispose() {
    ReleaseNotificationService.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = !_chatOpen && (ModalRoute.isCurrentOf(context) ?? true);
    // A secondary surface shares Home's route. PopScope advertises that it
    // handles Back to Android even when this is the Navigator's first page.
    return PopScope<Object?>(
      canPop: _isHome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_isHome) _show(_HomeSurface.home);
      },
      child: Scaffold(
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
                          appControllerProvider.select(
                            (state) => state.country,
                          ),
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
        floatingActionButton: Opacity(
          opacity: _chatOpen ? 0 : 1,
          child: FloatingActionButton.extended(
            key: _chatLauncher,
            onPressed: _chatOpen ? null : _openChat,
            tooltip: 'Open Chat',
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Chat'),
          ),
        ),
      ),
    );
  }
}

class _HomeLinks extends StatelessWidget {
  const _HomeLinks({required this.onTv, required this.onCinemas});
  final VoidCallback onTv, onCinemas;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 20,
          child: VerticalDivider(
            width: 12,
            color: Theme.of(context).dividerColor,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 48),
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          onPressed: onTv,
          child: const Text('TV'),
        ),
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          onPressed: onCinemas,
          child: const Text('Cinema'),
        ),
      ],
    );
  }
}
