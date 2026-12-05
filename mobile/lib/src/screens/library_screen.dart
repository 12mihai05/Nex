import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';
import '../models/content.dart';
import '../widgets/content_card.dart';
import '../widgets/content_row.dart';
import '../widgets/catalog_filter_sheet.dart';
import '../widgets/skeleton.dart';
import '../widgets/nex_search_field.dart';

bool libraryMatches(
  ContentItem item, {
  String type = 'any',
  String query = '',
  String? genre,
  int? minimum,
  int? maximum,
  Set<int>? providers,
}) {
  if (type != 'any' && item.mediaType.name != type) return false;
  final text = query.trim().toLowerCase();
  if (text.isNotEmpty &&
      !item.title.toLowerCase().contains(text) &&
      !(item.originalTitle?.toLowerCase().contains(text) ?? false)) {
    return false;
  }
  if (genre != null &&
      !item.genres.any((g) => g.toLowerCase() == genre.toLowerCase())) {
    return false;
  }
  if (minimum != null || maximum != null) {
    if (item.mediaType != MediaType.movie || item.runtimeMinutes == null) {
      return false;
    }
    if (minimum != null && item.runtimeMinutes! < minimum) return false;
    if (maximum != null && item.runtimeMinutes! > maximum) return false;
  }
  if (providers != null &&
      !item.availability.any(
        (a) => providers.contains(a.providerId) && a.isStreaming,
      )) {
    return false;
  }
  return true;
}

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, required this.watched});
  final bool watched;
  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  static const pageSize = 20;
  final search = TextEditingController();
  final scroll = ScrollController();
  final items = <ContentItem>[];
  final visitedCursors = <String>{};
  Timer? debounce;
  String? cursor;
  bool loading = false, hasMore = true, failed = false;
  bool moreCheckScheduled = false;
  int generation = 0, unavailable = 0;
  int? total;

  @override
  void initState() {
    super.initState();
    scroll.addListener(scheduleMoreCheck);
    ref.listenManual(appControllerProvider.select(scope), (_, _) {
      reset();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) reset();
    });
  }

  Object scope(AppState state) => (
    state.authenticated,
    state.demoMode,
    state.country,
    state.providers,
    widget.watched ? state.watched : state.watchlist,
  );

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.watched != oldWidget.watched) reset();
  }

  @override
  void dispose() {
    generation++;
    debounce?.cancel();
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  String type = 'any', query = '';
  String? genre;
  int? minimum, maximum;
  Set<int>? providers;
  bool get metadataFilter =>
      genre != null || minimum != null || maximum != null || providers != null;
  bool get hasFilters => type != 'any' || metadataFilter || query.isNotEmpty;
  List<ContentItem> get saved {
    final state = ref.read(appControllerProvider);
    final keys = widget.watched ? state.watched : state.watchlist;
    return ref
        .read(appControllerProvider.notifier)
        .catalog
        .where((i) => keys.contains(i.key))
        .toList();
  }

  void reset({VoidCallback? update, bool waitForTyping = false}) {
    debounce?.cancel();
    generation++;
    setState(() {
      update?.call();
      items.clear();
      visitedCursors.clear();
      cursor = null;
      total = null;
      unavailable = 0;
      hasMore = true;
      failed = false;
      loading = waitForTyping;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    if (waitForTyping) {
      debounce = Timer(const Duration(milliseconds: 250), () {
        loading = false;
        loadPage();
      });
    } else {
      loadPage();
    }
  }

  void scheduleMoreCheck() {
    if (moreCheckScheduled || loading || failed || !hasMore) return;
    moreCheckScheduled = true;
    // Measure the laid-out results even when a batch was empty and the
    // scroll position did not change.
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      moreCheckScheduled = false;
      if (!mounted || loading || failed || !hasMore || !scroll.hasClients) {
        return;
      }
      final position = scroll.position;
      if (position.hasContentDimensions && position.extentAfter < 400) {
        loadPage();
      }
    });
    binding.ensureVisualUpdate();
  }

  Future<void> loadPage() async {
    if (loading || !hasMore || ref.read(appControllerProvider).demoMode) return;
    final ticket = generation;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final response = await ref
          .read(nexApiClientProvider)
          .object(
            Uri(
              path: '/api/me/library',
              queryParameters: {
                'shelf': widget.watched ? 'seen' : 'watchlist',
                'type': type,
                if (query.trim().isNotEmpty) 'q': query.trim(),
                'genre': ?genre,
                if (minimum != null) 'min': '$minimum',
                if (maximum != null) 'max': '$maximum',
                if (providers != null) 'providers': providers!.join(','),
                'cursor': ?cursor,
                'limit': '$pageSize',
              },
            ).toString(),
          );
      if (!mounted || ticket != generation) return;
      final next = response['nextCursor'] as String?;
      final more = response['hasMore'] == true;
      if (more &&
          (next == null || next.isEmpty || visitedCursors.contains(next))) {
        throw const FormatException('Library page did not advance');
      }
      final page = (response['items'] as List)
          .map(
            (row) => ContentItem.fromJson((row as Map).cast<String, dynamic>()),
          )
          .toList();
      final shelfTotal = response['total'] as int?;
      final unavailableTitles = response['unavailable'] as int? ?? 0;
      items.addAll(page);
      total ??= shelfTotal;
      unavailable += unavailableTitles;
      cursor = next;
      if (more) visitedCursors.add(next!);
      hasMore = more;
    } catch (_) {
      if (mounted && ticket == generation) failed = true;
    } finally {
      if (mounted && ticket == generation) {
        setState(() => loading = false);
        scheduleMoreCheck();
      }
    }
  }

  Future<void> editFilters() async {
    final state = ref.read(appControllerProvider);
    final value = await showModalBottomSheet<CatalogFilters>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => CatalogFilterSheet(
        type: type,
        genre: genre,
        min: minimum,
        max: maximum,
        providers: providers,
        libraryMode: true,
        services: {
          for (final id in state.providers)
            id:
                ref
                    .read(appControllerProvider.notifier)
                    .availableServices[id] ??
                'Service $id',
        },
      ),
    );
    if (value == null || !mounted) return;
    reset(
      update: () {
        genre = value.genre;
        minimum = value.min;
        maximum = value.max;
        providers = value.providers;
        if (minimum != null || maximum != null) type = 'movie';
      },
    );
  }

  void clear() => reset(
    update: () {
      query = '';
      search.clear();
      type = 'any';
      genre = null;
      minimum = null;
      maximum = null;
      providers = null;
    },
  );
  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appControllerProvider);
    final local = state.demoMode || (failed && !hasFilters && items.isEmpty);
    final matches = local
        ? saved
              .where(
                (i) => libraryMatches(
                  i,
                  type: type,
                  query: query,
                  genre: genre,
                  minimum: minimum,
                  maximum: maximum,
                  providers: providers,
                ),
              )
              .toList()
        : items;
    final emptyLibrary =
        (total ?? (widget.watched ? state.watched : state.watchlist).length) ==
        0;
    final canContinue = !state.demoMode && hasMore && !failed;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.watched ? 'Seen library' : 'Want to see'),
      ),
      body: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) scheduleMoreCheck();
          return false;
        },
        child: CustomScrollView(
          controller: scroll,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  children: [
                    NexSearchField(
                      controller: search,
                      onChanged: (value) => reset(
                        update: () => query = value,
                        waitForTyping: !state.demoMode,
                      ),
                      hintText: 'Search your library',
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final option in [
                            ('any', 'All'),
                            ('movie', 'Movies'),
                            ('series', 'Series'),
                          ])
                            ChoiceChip(
                              label: Text(option.$2),
                              selected: type == option.$1,
                              onSelected: (_) {
                                reset(
                                  update: () {
                                    type = option.$1;
                                    genre = null;
                                    minimum = null;
                                    maximum = null;
                                  },
                                );
                              },
                            ),
                          ActionChip(
                            avatar: const Icon(Icons.tune, size: 18),
                            label: const Text('Filters'),
                            onPressed: editFilters,
                          ),
                          if (genre != null)
                            InputChip(
                              label: Text(genre!),
                              onDeleted: () =>
                                  reset(update: () => genre = null),
                            ),
                          if (minimum != null || maximum != null)
                            InputChip(
                              label: Text(
                                '${minimum ?? 0}–${maximum ?? 'Any'} min',
                              ),
                              onDeleted: () => reset(
                                update: () {
                                  minimum = null;
                                  maximum = null;
                                },
                              ),
                            ),
                          if (providers != null)
                            InputChip(
                              label: const Text('Selected services'),
                              onDeleted: () =>
                                  reset(update: () => providers = null),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (matches.isEmpty &&
                !loading &&
                !canContinue &&
                !failed &&
                unavailable == 0)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    children: [
                      Icon(
                        widget.watched ? Icons.history : Icons.bookmark_outline,
                        size: 42,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        emptyLibrary
                            ? (widget.watched
                                  ? 'Nothing marked watched yet.'
                                  : 'Save movies and series you want to see.')
                            : 'No matching titles in your library.',
                        textAlign: TextAlign.center,
                      ),
                      if (hasFilters && !emptyLibrary)
                        TextButton(
                          onPressed: clear,
                          child: const Text('Clear filters'),
                        ),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  childAspectRatio: ContentCard.gridAspectRatio,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 18,
                ),
                itemCount: matches.length,
                itemBuilder: (_, index) => ContentCard(
                  item: matches[index],
                  width: 160,
                  onLongPress: () =>
                      showQuickActions(context, ref, matches[index]),
                ),
              ),
            ),
            if (loading && matches.isEmpty)
              const SliverToBoxAdapter(
                child: SizedBox(height: 380, child: PosterSkeletons()),
              ),
            if (loading && matches.isNotEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: 'Loading more titles',
                    ),
                  ),
                ),
              ),
            if (failed || (!canContinue && unavailable > 0))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Text(
                        failed ? 'Could not load your library.' : 'Some saved titles could not be checked for these filters.',
                      ),
                      TextButton(
                        onPressed: loading ? null : (failed ? loadPage : reset),
                        child: const Text('Try again'),
                      ),
                    ],
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }
}
