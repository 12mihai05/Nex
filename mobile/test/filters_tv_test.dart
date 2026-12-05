import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/core/tv_guide_time.dart';
import 'package:nex/src/widgets/catalog_filter_sheet.dart';
import 'package:nex/src/screens/tv_screen.dart';
import 'package:nex/src/screens/tv_guide_screen.dart' show publishedGuideDays;
import 'package:nex/src/state/app_controller.dart';

import 'library_restore_test.dart' show OfflineCatalogApi;

class ChannelApi extends OfflineCatalogApi {
  DateTime serverNow = DateTime.now().toUtc();
  int schedules = 0;
  final queries = <String>[];
  final save = Completer<void>();
  @override
  Future<Map<String, dynamic>> object(String path) async {
    if (!path.startsWith('/api/tv/guide')) return super.object(path);
    queries.add(path);
    final start =
        Uri.parse(path).queryParameters['start'] ?? serverNow.toIso8601String();
    return {
      'hasMore': false,
      'serverNow': serverNow.toIso8601String(),
      'start': start,
      'coverageEnd': serverNow.add(const Duration(days: 3)).toIso8601String(),
      'channels': [
        {
          'id': 'ro:test',
          'name': 'Test channel',
          'favorite': false,
          'programs': [],
        },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> tvDiscover() async {
    schedules++;
    return {'live': [], 'upcoming': []};
  }

  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    if (!path.startsWith('/api/tv/channels')) return super.list(path);
    queries.add(path);
    return [
      {
        'id': 'ro:test',
        'name': 'Test channel',
        'favorite': false,
        'available': true,
      },
    ];
  }

  @override
  Future<void> setChannelFavorite(String id, bool favorite) => save.future;
}

class PreparingTvApi extends ChannelApi {
  int preparations = 0, reads = 0;
  @override
  Future<void> prepareTv() async {
    preparations++;
  }

  @override
  Future<Map<String, dynamic>> object(String path) async {
    if (++reads > 1) return super.object(path);
    return {
      'channels': [],
      'hasMore': false,
      'preparation': {'state': 'not_loaded'},
    };
  }
}

class WindowTvApi extends ChannelApi {
  DateTime? origin;
  @override
  Future<Map<String, dynamic>> object(String path) async {
    if (path.startsWith('/api/tv/programmes/')) return {};
    if (!path.startsWith('/api/tv/guide')) return super.object(path);
    queries.add(path);
    final supplied = Uri.parse(path).queryParameters['start'];
    final begin = supplied == null
        ? DateTime.fromMillisecondsSinceEpoch(
            (serverNow.millisecondsSinceEpoch ~/ 1800000) * 1800000,
            isUtc: true,
          )
        : DateTime.parse(supplied);
    origin ??= begin;
    final window = begin.difference(origin!).inHours ~/ 6;
    return {
      'hasMore': false,
      'serverNow': serverNow.toIso8601String(),
      'start': begin.toIso8601String(),
      'coverageEnd': origin!.add(const Duration(days: 5)).toIso8601String(),
      'channels': [
        {
          'id': 'ro:test',
          'name': 'Test channel',
          'favorite': false,
          'programs': [
            {
              'id': 'p$window',
              'title': 'Window $window',
              'channel': {'id': 'ro:test', 'name': 'Test channel'},
              'startAt': begin.toIso8601String(),
              'endAt': begin.add(const Duration(hours: 6)).toIso8601String(),
            },
          ],
        },
      ],
    };
  }
}

class BusyTvApi extends ChannelApi {
  @override
  Future<Map<String, dynamic>> object(String path) async {
    final page = int.parse(Uri.parse(path).queryParameters['offset'] ?? '0');
    queries.add(path);
    return {
      'hasMore': page == 0,
      'channels': List.generate(page == 0 ? 20 : 12, (j) {
        final i = page + j;
        return {
          'id': 'c$i',
          'name': 'Channel $i',
          'favorite': i < 30,
          'programs': [
            {
              'id': 'p$i',
              'title': 'Programme $i',
              'channel': {'id': 'c$i', 'name': 'Channel $i'},
              'startAt': DateTime.now()
                  .subtract(const Duration(minutes: 20))
                  .toUtc()
                  .toIso8601String(),
              'endAt': DateTime.now()
                  .add(const Duration(minutes: 40))
                  .toUtc()
                  .toIso8601String(),
            },
          ],
        };
      }),
    };
  }

  @override
  Future<Map<String, dynamic>> tvDiscover() async => {
    'live': List.generate(
      32,
      (i) => {
        'id': 'p$i',
        'title': 'Programme $i',
        'channel': {'id': 'c$i', 'name': 'Channel $i'},
        'favorite': i < 30,
        'startAt': DateTime.now()
            .subtract(const Duration(minutes: 20))
            .toUtc()
            .toIso8601String(),
        'endAt': DateTime.now()
            .add(const Duration(minutes: 40))
            .toUtc()
            .toIso8601String(),
      },
    ),
    'upcoming': [],
  };
}

void main() {
  for (final shift in [-1, 1]) {
    testWidgets('Now uses server time with a phone clock off by $shift day', (
      tester,
    ) async {
      final api = WindowTvApi()
        ..serverNow = DateTime.now().toUtc().add(Duration(days: shift));
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        api.origin!.difference(api.serverNow).inMinutes.abs(),
        lessThan(30),
      );
      expect(Uri.parse(api.queries.first).queryParameters['start'], isNull);
      expect(find.text('Window 0'), findsOneWidget);
      await tester.tap(find.text('Window 0'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Already on air.'), findsOneWidget);
      expect(find.text('Remind me'), findsNothing);
      await tester.tapAt(const Offset(15, 15));
      await tester.pumpAndSettle();
      int initialWindowReads() =>
          api.queries.where((uri) => !uri.contains('channelIds')).length;
      final initialReads = initialWindowReads();
      await tester.tap(find.text('Now'));
      await tester.pumpAndSettle();
      expect(find.text('Window 0'), findsOneWidget);
      expect(initialWindowReads(), initialReads);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(initialWindowReads(), greaterThan(initialReads));
      expect(find.text('Window 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
  test(
    'day choices omit a final partial day and preserve the previous full day',
    () {
      final zone = TvGuideTime.forCountry('RO');
      final monday = DateTime.utc(2026, 10, 19, 12);
      for (final end in [
        DateTime.utc(2026, 10, 20, 23),
        DateTime.utc(2026, 10, 20, 21),
      ]) {
        expect(
          publishedGuideDays(monday, end, zone).map((day) => day.toUtc()),
          [DateTime.utc(2026, 10, 18, 21), DateTime.utc(2026, 10, 19, 21)],
        );
      }
      expect(
        publishedGuideDays(monday, null, zone).single.toUtc(),
        DateTime.utc(2026, 10, 18, 21),
      );
    },
  );
  test(
    'guide midnight follows the country calendar and 23/25-hour DST days',
    () {
      final bucharest = TvGuideTime.forCountry('RO');
      final london = TvGuideTime.forCountry('GB');
      final duringTravel = DateTime.utc(2026, 1, 1, 23, 45);
      expect(publishedGuideDays(duringTravel, null, bucharest).single.day, 2);
      expect(publishedGuideDays(duringTravel, null, london).single.day, 1);
      for (final (instant, expectedHours) in [
        (DateTime.utc(2026, 3, 29, 12), 23),
        (DateTime.utc(2026, 10, 25, 12), 25),
      ]) {
        final day = bucharest.at(instant);
        expect(
          bucharest
              .midnight(day, daysLater: 1)
              .difference(bucharest.midnight(day))
              .inHours,
          expectedHours,
        );
      }
      expect(TvGuideTime.forCountry('US').label, 'US Eastern time');
    },
  );
  testWidgets(
    'guide labels both repeated hours and changes country without changing the server instant',
    (tester) async {
      final api = WindowTvApi()..serverNow = DateTime.utc(2026, 10, 25, 0, 5);
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      final controller = container.read(appControllerProvider.notifier);
      await controller.restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Bucharest time (EEST)'), findsOneWidget);
      expect(find.text('03:00 EEST'), findsOneWidget);
      expect(find.text('03:00 EET'), findsOneWidget);
      await controller.updateOnboardingCountry('GB');
      await tester.pumpAndSettle();
      expect(find.textContaining('London time (BST)'), findsOneWidget);
      expect(find.text('01:00 BST'), findsOneWidget);
      expect(find.text('01:00 GMT'), findsOneWidget);
      expect(Uri.parse(api.queries.last).queryParameters['start'], isNull);
      expect(find.text('Window 0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'evicted programmes return on backward scrolling and cached Now',
    (tester) async {
      final api = WindowTvApi();
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Window 0'), findsOneWidget);
      final scroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('guide-timeline')),
          matching: find.byType(Scrollable),
        ),
      );
      scroll.position.jumpTo(5400);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('Window 5'), findsOneWidget);
      scroll.position.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('Window 0'), findsOneWidget);
      scroll.position.jumpTo(5400);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Now'));
      await tester.pumpAndSettle();
      expect(find.text('Window 0'), findsOneWidget);
      expect(find.byTooltip('Notifications'), findsOneWidget);
      expect(find.text('Favourites'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'continuous timeline fetches beyond eight hours and reuses loaded windows',
    (tester) async {
      final api = ChannelApi();
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final horizontal = find.descendant(
        of: find.byKey(const ValueKey('guide-timeline')),
        matching: find.byType(Scrollable),
      );
      final scroll = tester.state<ScrollableState>(horizontal);
      scroll.position.jumpTo(1800); // Ten hours, not a separate page.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final windows = api.queries
          .where((q) => q.contains('channelIds'))
          .toList();
      expect(windows, isNotEmpty);
      expect(Uri.parse(api.queries.first).queryParameters['start'], isNull);
      final first = api.serverNow;
      expect(
        windows.any(
          (q) =>
              DateTime.parse(Uri.parse(q).queryParameters['start']!)
                  .difference(first)
                  .inHours >=
              6,
        ),
        isTrue,
      );
      final count = api.queries.length;
      scroll.position.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 200));
      scroll.position.jumpTo(1800);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(api.queries.length, count);
      expect(find.byTooltip('Refresh guide'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('cold country prepares once and guide appears after polling', (
    tester,
  ) async {
    final api = PreparingTvApi();
    final container = ProviderContainer(
      overrides: [nexApiClientProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    await container.read(appControllerProvider.notifier).restoreSession();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TvScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(api.preparations, 1);
    expect(find.textContaining('Preparing your country'), findsOneWidget);
    expect(find.textContaining('No channels match'), findsNothing);
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('Test channel'), findsOneWidget);
    expect(api.preparations, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'unified guide lazily loads thirty favorites and other channels in batches',
    (tester) async {
      final api = BusyTvApi();
      final c = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(c.dispose);
      await c.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Channel 0'), findsOneWidget);
      expect(find.text('Channel 31'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Channel 31'),
        500,
        scrollable: find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is ListView && w.scrollDirection == Axis.vertical,
          ),
          matching: find.byType(Scrollable),
        ),
        maxScrolls: 40,
      );
      expect(find.text('Channel 31'), findsOneWidget);
      final scrolling = tester.state<ScrollableState>(
        find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is ListView && w.scrollDirection == Axis.vertical,
          ),
          matching: find.byType(Scrollable),
        ),
      );
      final position = scrolling.position.pixels;
      final requests = api.queries
          .where((q) => !q.contains('channelIds'))
          .length;
      await tester.tap(find.byTooltip('Favourite channel').last);
      api.save.complete();
      await tester.pumpAndSettle();
      expect(
        api.queries.where((q) => !q.contains('channelIds')).length,
        requests,
      );
      expect(scrolling.position.pixels, position);
      expect(find.text('Channel 31'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'guide retains input and favorites update before save, then roll back on failure',
    (tester) async {
      final api = ChannelApi();
      final container = ProviderContainer(
        overrides: [nexApiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(appControllerProvider.notifier).restoreSession();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: NexTheme.light, home: const TvScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final before = api.schedules;
      await tester.enterText(find.byType(TextField), 'Test');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Test',
      );
      expect(api.schedules, before);
      await tester.tap(find.byTooltip('Favourite channel'));
      await tester.pump();
      expect(find.byTooltip('Remove favourite'), findsOneWidget);
      expect(api.schedules, before);
      api.save.completeError(Exception('offline'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Favourite channel'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Test',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'duration accepts exact minutes and shows validation for reversed bounds',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: NexTheme.light,
          home: Scaffold(body: CatalogFilterSheet(type: 'movie')),
        ),
      );
      await tester.enterText(find.widgetWithText(TextField, 'Minimum'), '91');
      await tester.enterText(find.widgetWithText(TextField, 'Maximum'), '70');
      await tester.tap(find.text('Show titles'));
      await tester.pump();
      expect(
        find.text('Use 1–1440 minutes, with minimum no greater than maximum.'),
        findsOneWidget,
      );
    },
  );
  test('system bars contrast with the selected appearance', () {
    expect(
      NexTheme.light.appBarTheme.systemOverlayStyle!.statusBarIconBrightness,
      Brightness.dark,
    );
    expect(
      NexTheme.dark.appBarTheme.systemOverlayStyle!.statusBarIconBrightness,
      Brightness.light,
    );
    expect(
      NexTheme.light.colorScheme.surface.computeLuminance(),
      lessThan(.85),
    );
  });
}
