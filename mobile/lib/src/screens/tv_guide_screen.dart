import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../widgets/nex_search_field.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/tv_guide_time.dart';
import '../data/api_client.dart';
import '../data/demo_data.dart';
import '../models/tv_program.dart';
import '../state/app_controller.dart';
import '../state/channel_favorites.dart';
import '../widgets/programme_sheet.dart';
import '../widgets/nex_notice.dart';
import '../widgets/skeleton.dart';
import '../widgets/top_bar.dart';

List<DateTime> publishedGuideDays(
  DateTime now,
  DateTime? coverageEnd,
  TvGuideTime guideTime,
) {
  final today = guideTime.at(now);
  return [
    for (var i = 0; i < 14; i++)
      if (i == 0 ||
          (coverageEnd != null &&
              !guideTime
                  .midnight(today, daysLater: i + 1)
                  .isAfter(coverageEnd)))
        guideTime.midnight(today, daysLater: i),
  ];
}

class TvGuideScreen extends ConsumerStatefulWidget {
  const TvGuideScreen({
    super.key,
    this.active = true,
    this.showHeader = true,
    this.bottomClearance = 0,
  });
  final bool active;
  final bool showHeader;
  final double bottomClearance;
  @override
  ConsumerState<TvGuideScreen> createState() => _TvGuideScreenState();
}

class _TvGuideScreenState extends ConsumerState<TvGuideScreen> {
  static const channelWidth = 112.0, pixelsPerMinute = 3.0;
  final loadedWindows = <String, Set<int>>{};
  bool windowLoading = false;
  Timer? windowDebounce;
  double get rowHeight =>
      100 * (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1, 2);
  final search = TextEditingController(),
      vertical = ScrollController(),
      horizontal = ScrollController();
  final offset = ValueNotifier<double>(0);
  final cache = <String, ({Duration at, Map<String, dynamic> data})>{};
  final elapsed = Stopwatch()..start();
  late final AppLifecycleListener lifecycle;
  ({DateTime utc, Duration at})? serverClock;
  final saving = <String>{};
  // Freeze ordering until the next deliberate reload, not the displayed stars.
  final orderOverrides = <String, bool>{};
  List<Map<String, dynamic>> channels = [];
  DateTime start = _halfHour(DateTime.now().toUtc());
  DateTime? coverageEnd;
  bool syncStale = false;
  String query = '', scope = '';
  String visibleKey = '';
  String? error;
  bool loading = false, hasMore = false, favorites = false;
  bool reloadWhenActive = false;
  int generation = 0;
  Timer? debounce, clock, preparationPoll;
  String preparation = 'ready';
  Duration? preparationStarted;
  TvGuideTime get guideTime =>
      TvGuideTime.forCountry(ref.read(appControllerProvider).country);

  DateTime get now {
    final server = serverClock;
    return server == null
        ? DateTime.now().toUtc()
        : server.utc.add(elapsed.elapsed - server.at);
  }

  static DateTime _halfHour(DateTime time) => time.subtract(
    Duration(
      minutes: time.minute % 30,
      seconds: time.second,
      milliseconds: time.millisecond,
      microseconds: time.microsecond,
    ),
  );

  void refreshClock() {
    if (!mounted) return;
    if (!widget.active) {
      reloadWhenActive = true;
      return;
    }
    load(force: true, jumpNow: _timelineNeedsReanchor);
  }

  bool get _timelineNeedsReanchor =>
      now.difference(start) >= const Duration(hours: 23);

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onResume: refreshClock);
    horizontal.addListener(() {
      offset.value = horizontal.offset;
      scheduleWindow();
    });
    vertical.addListener(() {
      if (vertical.position.extentAfter < 500 && !loading && hasMore) {
        load(next: true);
      }
      scheduleWindow();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) load();
    });
    if (widget.active) _startClock();
  }

  void _startClock() {
    clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && widget.active) setState(() {});
    });
  }

  String _scopeFor(AppState state) =>
      '${state.country}:${state.authenticated}:${state.demoMode}';

  @override
  void didUpdateWidget(TvGuideScreen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _startClock();
      if (reloadWhenActive ||
          _timelineNeedsReanchor ||
          scope != _scopeFor(ref.read(appControllerProvider))) {
        reloadWhenActive = false;
        refreshClock();
      } else {
        scheduleWindow();
      }
    }
    if (!widget.active && old.active) {
      reloadWhenActive =
          reloadWhenActive ||
          loading ||
          (debounce?.isActive ?? false) ||
          preparation != 'ready';
      generation++;
      loading = false;
      clock?.cancel();
      debounce?.cancel();
      windowDebounce?.cancel();
      preparationPoll?.cancel();
    }
  }

  @override
  void dispose() {
    generation++;
    lifecycle.dispose();
    windowDebounce?.cancel();
    debounce?.cancel();
    clock?.cancel();
    preparationPoll?.cancel();
    search.dispose();
    vertical.dispose();
    horizontal.dispose();
    offset.dispose();
    super.dispose();
  }

  Future<void> load({
    bool next = false,
    bool force = false,
    bool jumpNow = false,
  }) async {
    if (!widget.active || (next && loading)) return;
    final ticket = ++generation, state = ref.read(appControllerProvider);
    final nextScope = _scopeFor(state);
    final scopeChanged = scope != nextScope;
    if (scopeChanged) {
      scope = nextScope;
      cache.clear();
      preparationPoll?.cancel();
      preparation = 'ready';
      preparationStarted = null;
      coverageEnd = null;
      syncStale = false;
      channels = [];
      next = false;
      query = '';
      search.clear();
    }
    if (state.demoMode) serverClock = null;
    final useServerStart =
        !state.demoMode && !next && (serverClock == null || scopeChanged);
    if (jumpNow || scopeChanged) {
      start = _halfHour(now);
      if (horizontal.hasClients) horizontal.jumpTo(0);
    }
    final page = next ? channels.length : 0;
    if (!next) orderOverrides.clear();
    if (!next) loadedWindows.clear();
    String currentViewKey() =>
        '$scope:${start.toUtc().toIso8601String()}:$query:$favorites';
    final viewKey = currentViewKey();
    setState(() {
      loading = true;
      error = null;
      if (!next && visibleKey != viewKey) channels = [];
      visibleKey = viewKey;
    });
    final key =
        '$scope:${start.toUtc().toIso8601String()}:$query:$favorites:$page';
    try {
      Map<String, dynamic> data;
      final hit = cache[key];
      final requestStarted = elapsed.elapsed;
      var fetched = false;
      if (!force &&
          !useServerStart &&
          hit != null &&
          elapsed.elapsed - hit.at < const Duration(minutes: 2)) {
        data = hit.data;
      } else if (state.demoMode) {
        final programs = demoTvPrograms();
        data = {
          'hasMore': false,
          'channels': [
            for (final name
                in programs
                    .map((p) => p.channel)
                    .toSet()
                    .where(
                      (n) => n.toLowerCase().contains(query.toLowerCase()),
                    ))
              {
                'id': name,
                'name': name,
                'favorite': ref.read(channelOverridesProvider)[name] ?? false,
                'demoPrograms': programs
                    .where((p) => p.channel == name)
                    .toList(),
              },
          ],
        };
      } else {
        fetched = true;
        data = await ref
            .read(nexApiClientProvider)
            .object(
              Uri(
                path: '/api/tv/guide',
                queryParameters: {
                  if (!useServerStart) 'start': start.toUtc().toIso8601String(),
                  'q': query,
                  'favorites': '$favorites',
                  'offset': '$page',
                  if (orderOverrides.isNotEmpty)
                    'orderOverrides': jsonEncode(orderOverrides),
                },
              ).toString(),
            );
      }
      if (!mounted || ticket != generation) return;
      if (fetched) {
        final returnedNow = DateTime.tryParse(
          data['serverNow'] as String? ?? '',
        );
        if (returnedNow != null) {
          serverClock = (utc: returnedNow.toUtc(), at: requestStarted);
        }
        if (useServerStart) {
          final returnedStart = DateTime.tryParse(
            data['start'] as String? ?? '',
          );
          start = returnedStart?.toUtc() ?? _halfHour(now);
          visibleKey = currentViewKey();
        }
      }
      if (cache.length >= 40) cache.remove(cache.keys.first);
      final preparationState =
          (data['preparation'] as Map?)?['state'] as String? ?? 'ready';
      if (fetched && preparationState == 'ready') {
        cache['${currentViewKey()}:$page'] = (at: elapsed.elapsed, data: data);
      }
      preparation = preparationState;
      if (!state.demoMode && preparationState == 'not_loaded') {
        await ref.read(nexApiClientProvider).prepareTv();
        if (!mounted || ticket != generation) return;
        preparation = 'preparing';
      }
      if (preparation == 'preparing') {
        preparationStarted ??= elapsed.elapsed;
        if (elapsed.elapsed - preparationStarted! >
            const Duration(minutes: 6)) {
          preparation = 'unavailable';
        } else {
          preparationPoll?.cancel();
          preparationPoll = Timer(const Duration(seconds: 10), () {
            if (mounted && widget.active) load(force: true);
          });
        }
      } else {
        preparationPoll?.cancel();
        if (preparation == 'ready') preparationStarted = null;
      }
      if (data.containsKey('coverageEnd')) {
        coverageEnd = DateTime.tryParse(data['coverageEnd'] as String? ?? '')
            ?.toUtc();
        syncStale = (data['coverage'] as Map?)?['syncStale'] == true;
      }
      // Never mutate the cached initial window while merging/evicting later ones.
      final incoming = (data['channels'] as List)
          .map((c) => Map<String, dynamic>.from(c as Map))
          .where((c) => !state.demoMode || !favorites || c['favorite'] == true)
          .toList();
      if (state.demoMode) {
        incoming.sort(
          (a, b) => (b['favorite'] == true ? 1 : 0).compareTo(
            a['favorite'] == true ? 1 : 0,
          ),
        );
      }
      setState(() {
        channels = next ? [...channels, ...incoming] : incoming;
        hasMore = data['hasMore'] == true;
        for (final c in incoming) {
          loadedWindows[c['id'] as String] = {0};
        }
      });
      scheduleWindow();
    } catch (e) {
      if (mounted && ticket == generation) {
        setState(() => error = readableApiError(e));
      }
    } finally {
      if (mounted && ticket == generation) setState(() => loading = false);
    }
  }

  void scheduleWindow() {
    if (!widget.active) return;
    windowDebounce?.cancel();
    windowDebounce = Timer(
      const Duration(milliseconds: 120),
      loadVisibleWindow,
    );
  }

  Future<void> loadVisibleWindow() async {
    if (!mounted ||
        !widget.active ||
        loading ||
        windowLoading ||
        channels.isEmpty ||
        ref.read(appControllerProvider).demoMode) {
      return;
    }
    final ticket = generation;
    final first = (vertical.hasClients ? vertical.offset / rowHeight : 0)
        .floor()
        .clamp(0, channels.length);
    final visible = channels.skip(first).take(12).toList();
    final window = (offset.value / 1080).floor();
    // Include the adjoining window before its boundary reaches the viewport.
    final lastWindow =
        ((offset.value + MediaQuery.sizeOf(context).width + 360) / 1080)
            .floor()
            .clamp(window, math.max(window, (timelineSteps - 1) ~/ 12));
    setState(() => windowLoading = true);
    try {
      for (var w = window; w <= lastWindow; w++) {
        final ids = visible
            .where((c) => !(loadedWindows[c['id']]?.contains(w) ?? false))
            .map((c) => c['id'] as String)
            .toList();
        if (ids.isEmpty) continue;
        final data = await ref
            .read(nexApiClientProvider)
            .object(
              Uri(
                path: '/api/tv/guide',
                queryParameters: {
                  'start': start
                      .add(Duration(hours: w * 6))
                      .toUtc()
                      .toIso8601String(),
                  'channelIds': jsonEncode(ids),
                },
              ).toString(),
            );
        if (!mounted || ticket != generation) return;
        final incoming = {for (final c in data['channels'] as List) c['id']: c};
        setState(() {
          for (final c in channels.where((c) => ids.contains(c['id']))) {
            final id = c['id'] as String;
            final windows = loadedWindows[id] ??= {};
            windows.add(w);
            // Bound memory to five nearby windows per encountered channel.
            windows.removeWhere((n) => (n - w).abs() > 2);
            final merged = <String, dynamic>{};
            for (final p in [
              ...(c['programs'] as List? ?? []),
              ...(incoming[id]?['programs'] as List? ?? []),
            ]) {
              if (DateTime.parse(p['endAt'] as String)
                      .isAfter(start.add(Duration(hours: (w - 2) * 6))) &&
                  DateTime.parse(p['startAt'] as String)
                      .isBefore(start.add(Duration(hours: (w + 3) * 6)))) {
                merged[p['id'] as String] = p;
              }
            }
            c['programs'] = merged.values.toList();
          }
        });
      }
    } catch (_) {
      if (mounted && ticket == generation) {
        setState(() => error = 'Could not load this time. Tap to retry.');
      }
    } finally {
      if (mounted) {
        setState(() => windowLoading = false);
        final currentFirst =
            (vertical.hasClients ? vertical.offset / rowHeight : 0).floor();
        if (ticket != generation ||
            window != (offset.value / 1080).floor() ||
            currentFirst != first) {
          scheduleWindow();
        }
      }
    }
  }

  Future<void> favorite(Map<String, dynamic> channel) async {
    final id = channel['id'] as String;
    if (saving.contains(id)) return;
    final overrides = ref.read(channelOverridesProvider.notifier),
        before =
            ref.read(channelOverridesProvider)[id] ??
            channel['favorite'] == true;
    final savedScope = scope;
    orderOverrides.putIfAbsent(id, () => channel['favorite'] == true);
    overrides.set(id, !before);
    setState(() => saving.add(id));
    try {
      if (!ref.read(appControllerProvider).demoMode) {
        await ref.read(nexApiClientProvider).setChannelFavorite(id, !before);
      }
      if (mounted && savedScope == scope) {
        cache.clear();
      }
    } catch (_) {
      if (mounted && savedScope == scope) {
        overrides.set(id, before);
        showNexNotice(
          context,
          'Could not update this favourite. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => saving.remove(id));
    }
  }

  Widget dayStrip() => ValueListenableBuilder<double>(
    valueListenable: offset,
    builder: (context, x, _) {
      final zone = guideTime;
      final current = zone.at(
        start.add(Duration(minutes: (x / pixelsPerMinute).floor())),
      );
      final days = publishedGuideDays(now, coverageEnd, zone);
      return SizedBox(
        height: 48,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: days.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final d = days[i];
            return ChoiceChip(
              label: Text(
                i == 0
                    ? 'Today'
                    : i == 1
                    ? 'Tomorrow'
                    : zone.weekday(d),
              ),
              selected: DateUtils.isSameDay(d, current),
              onSelected: (_) {
                final target = i == 0 ? _halfHour(now) : d;
                final position =
                    target.difference(start).inMinutes * pixelsPerMinute;
                if (horizontal.hasClients) {
                  horizontal.jumpTo(
                    position.clamp(0, horizontal.position.maxScrollExtent),
                  );
                }
                scheduleWindow();
              },
            );
          },
        ),
      );
    },
  );

  int get timelineSteps {
    final zone = guideTime;
    final day = publishedGuideDays(now, coverageEnd, zone).last;
    final boundary = zone.midnight(day, daysLater: 1);
    return (boundary.difference(start).inMinutes / 30).ceil().clamp(1, 14 * 50);
  }

  Future<void> openProgram(TvProgram p) async {
    final saved = ref
        .read(appControllerProvider)
        .reminderProgramIds
        .contains(p.id);
    final minutes = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => ProgrammeSheet(
        program: p,
        saved: saved,
        currentTime: () => now,
        guideTime: guideTime,
      ),
    );
    if (minutes == null || !mounted) return;
    try {
      final controller = ref.read(appControllerProvider.notifier);
      if (minutes < 0) {
        await controller.cancelReminder(p.id);
      } else {
        await controller.setReminder(p, minutes);
      }
      if (mounted) {
        showNexNotice(
          context,
          minutes < 0
              ? 'Reminder cancelled.'
              : 'Reminder scheduled on ${p.channel}.',
        );
      }
    } catch (_) {
      if (mounted) {
        showNexNotice(
          context,
          'Could not update the reminder. Check its time and notification permissions.',
        );
      }
    }
  }

  Widget timeline(Map<String, dynamic> c, double x, double width) {
    final zone = guideTime;
    final programs =
        (c['demoPrograms'] as List<TvProgram>?) ??
        (c['programs'] as List? ?? [])
            .map((p) => TvProgram.fromJson((p as Map).cast<String, dynamic>()))
            .toList();
    final scheme = Theme.of(context).colorScheme;
    final current = now;
    final nowPosition =
        current.difference(start).inSeconds / 60 * pixelsPerMinute - x;
    bool live(TvProgram program) => program.isLiveAt(current);
    return ClipRect(
      child: Stack(
        children: [
          for (var i = (x / 90).floor(); i <= ((x + width) / 90).ceil(); i++)
            if (i * 90 - x >= 0 && i * 90 - x < width)
              Positioned(
                left: i * 90 - x,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 1,
                  color: scheme.outlineVariant.withValues(alpha: .4),
                ),
              ),
          if (!programs.any(
                (p) =>
                    p.endsAt.difference(start).inSeconds /
                            60 *
                            pixelsPerMinute >
                        x &&
                    p.startsAt.difference(start).inSeconds /
                            60 *
                            pixelsPerMinute <
                        x + width,
              ) &&
              !windowLoading)
            const Positioned(
              left: 12,
              top: 32,
              child: Text('No published listing'),
            ),
          for (final p in programs)
            if (p.endsAt.difference(start).inSeconds / 60 * pixelsPerMinute >
                    x &&
                p.startsAt.difference(start).inSeconds / 60 * pixelsPerMinute <
                    x + width)
              Positioned(
                left:
                    math.max(
                      0,
                      p.startsAt.difference(start).inSeconds /
                              60 *
                              pixelsPerMinute -
                          x,
                    ) +
                    2,
                top: 5,
                bottom: 5,
                width: math.max(
                  1,
                  math.min(
                        width,
                        p.endsAt.difference(start).inSeconds /
                                60 *
                                pixelsPerMinute -
                            x,
                      ) -
                      math.max(
                        0,
                        p.startsAt.difference(start).inSeconds /
                                60 *
                                pixelsPerMinute -
                            x,
                      ) -
                      4,
                ),
                child: Material(
                  color: live(p)
                      ? scheme.primaryContainer
                      : Theme.of(context).brightness == Brightness.light
                      ? Theme.of(context).cardTheme.color
                      : scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => openProgram(p),
                    child: Padding(
                      padding: const EdgeInsets.all(9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: live(p)
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSurface,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '${zone.time(p.startsAt)} – ${zone.time(p.endsAt)}',
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: live(p)
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurface,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          if (nowPosition >= 0 && nowPosition < width)
            Positioned(
              left: nowPosition,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Container(width: 2, color: scheme.primary),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appControllerProvider),
        overrides = ref.watch(channelOverridesProvider);
    final zone = TvGuideTime.forCountry(state.country);
    final currentScope = _scopeFor(state);
    if (widget.active && scope.isNotEmpty && scope != currentScope) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scope != currentScope) load();
      });
    }
    return Scaffold(
      appBar: widget.showHeader
          ? const NexTopBar(
              title: 'TV guide',
              showSearch: false,
              showNotifications: true,
            )
          : null,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: NexSearchField(
                controller: search,
                hintText: 'Find a channel',
                onChanged: (v) {
                  debounce?.cancel();
                  generation++;
                  query = v.trim();
                  if (query.isEmpty) {
                    load();
                    return;
                  }
                  setState(() {});
                  debounce = Timer(const Duration(milliseconds: 300), load);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  IconButton.filledTonal(
                    style: IconButton.styleFrom(
                      backgroundColor: favorites
                          ? Theme.of(context).colorScheme.primaryContainer
                          : Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                      foregroundColor: favorites
                          ? Theme.of(context).colorScheme.onPrimaryContainer
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                    tooltip: favorites
                        ? 'Show all channels'
                        : 'Show favourite channels only',
                    icon: Icon(
                      favorites
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                    ),
                    isSelected: favorites,
                    onPressed: () {
                      setState(() => favorites = !favorites);
                      load();
                    },
                  ),
                  const Spacer(),
                  Expanded(flex: 12, child: dayStrip()),
                  TextButton(
                    onPressed: () => load(jumpNow: true),
                    child: const Text('Now'),
                  ),
                ],
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 16, bottom: 8),
                child: ValueListenableBuilder<double>(
                  valueListenable: offset,
                  builder: (_, x, _) {
                    final time = start.add(
                      Duration(minutes: (x / pixelsPerMinute).floor()),
                    );
                    return Text(
                      '${zone.weekday(time)} · ${zone.label} (${zone.at(time).timeZoneName})',
                      style: Theme.of(context).textTheme.labelSmall,
                    );
                  },
                ),
              ),
            ),
            if (preparation == 'ready' &&
                !loading &&
                (syncStale || coverageEnd != null))
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  syncStale
                      ? 'The guide is waiting for an update. Some listings may be missing.'
                      : 'Listings through ${zone.dateTime(coverageEnd!)}. Coverage varies by channel.',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            if (error != null)
              TextButton(
                onPressed: () {
                  setState(() => error = null);
                  if (channels.isEmpty) {
                    load(force: true);
                  } else {
                    loadVisibleWindow();
                  }
                },
                child: Text(error!),
              ),
            SizedBox(
              height: 36,
              child: Row(
                children: [
                  const SizedBox(width: channelWidth),
                  Expanded(
                    child: ListView.builder(
                      key: const ValueKey('guide-timeline'),
                      controller: horizontal,
                      scrollDirection: Axis.horizontal,
                      itemCount: timelineSteps,
                      itemExtent: 90,
                      itemBuilder: (_, i) => SizedBox(
                        width: 90,
                        child: Text(
                          zone.time(
                            start.add(Duration(minutes: i * 30)),
                            withZone: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (windowLoading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  onHorizontalDragEnd: (d) {
                    if (horizontal.hasClients) {
                      horizontal.animateTo(
                        (horizontal.offset - (d.primaryVelocity ?? 0) * .15)
                            .clamp(0, horizontal.position.maxScrollExtent),
                        duration: const Duration(milliseconds: 250),
                        curve: Curves.decelerate,
                      );
                    }
                  },
                  onHorizontalDragUpdate: (d) {
                    if (horizontal.hasClients) {
                      horizontal.jumpTo(
                        (horizontal.offset - d.delta.dx).clamp(
                          0,
                          horizontal.position.maxScrollExtent,
                        ),
                      );
                    }
                  },
                  child: ListView.builder(
                    controller: vertical,
                    padding: EdgeInsets.only(bottom: widget.bottomClearance),
                    itemExtent: rowHeight,
                    itemCount:
                        channels.length +
                        (loading || preparation == 'preparing'
                            ? (constraints.maxHeight / rowHeight).ceil()
                            : hasMore
                            ? 1
                            : 0),
                    itemBuilder: (context, index) {
                      if (index >= channels.length) {
                        if (!loading && preparation != 'preparing') {
                          return TextButton(
                            onPressed: () => load(next: true),
                            child: const Text('More channels'),
                          );
                        }
                        return const NexSkeleton(
                          child: Row(
                            children: [
                              SizedBox(
                                width: channelWidth,
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SkeletonBlock(height: 70, radius: 12),
                                ),
                              ),
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.all(5),
                                  child: SkeletonBlock(height: 90, radius: 12),
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      final c = channels[index],
                          id = c['id'] as String,
                          isFavorite = overrides[id] ?? c['favorite'] == true;
                      return Row(
                        key: ValueKey(id),
                        children: [
                          SizedBox(
                            width: channelWidth,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    c['name'] as String,
                                    maxLines: 2,
                                    textAlign: TextAlign.center,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge,
                                  ),
                                  IconButton(
                                    tooltip: isFavorite
                                        ? 'Remove favourite'
                                        : 'Favourite channel',
                                    onPressed: saving.contains(id)
                                        ? null
                                        : () => favorite(c),
                                    icon: Icon(
                                      isFavorite
                                          ? Icons.star_rounded
                                          : Icons.star_outline_rounded,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: ValueListenableBuilder<double>(
                              valueListenable: offset,
                              builder: (_, x, _) => timeline(
                                c,
                                x,
                                constraints.maxWidth - channelWidth,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            if (preparation == 'preparing' && error == null)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Preparing your country’s TV guide. You can keep using Nex while it loads.',
                ),
              ),
            if (preparation == 'unavailable' && error == null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text(
                      'The TV guide is not ready yet. Please try again in a few minutes.',
                    ),
                    TextButton(
                      onPressed: loading
                          ? null
                          : () async {
                              try {
                                await ref
                                    .read(nexApiClientProvider)
                                    .prepareTv();
                                if (mounted) {
                                  preparationStarted = null;
                                  load(force: true);
                                }
                              } catch (_) {
                                if (context.mounted) {
                                  showNexNotice(
                                    context,
                                    'Could not prepare the guide. Please try again.',
                                  );
                                }
                              }
                            },
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            if (!loading &&
                preparation == 'ready' &&
                channels.isEmpty &&
                error == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No channels match. Try another search or turn off Favourites.',
                ),
              ),
          ],
        ),
      ),
    );
  }
}
