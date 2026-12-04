import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nex/src/data/api_client.dart';
import 'package:nex/src/state/app_controller.dart';
import 'package:nex/src/screens/home_shell.dart';
import 'package:nex/src/screens/upcoming_movies.dart';
import 'package:nex/src/core/date_labels.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/widgets/content_card.dart';

// Real HTTP and image-cache timers need the live clock, not a fake-async widget
// clock. Ordinary offline widget tests retain the automated binding.
// The opt-in tests write to a disposable, onboarded Romanian QA account.
class LiveHttpBinding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  LiveHttpBinding();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => Directory('build/verification/cache').absolute.path,
      );
  test(
    'Flutter client authenticates and uses the real backend over HTTP',
    () async {
      try {
        FlutterSecureStorage.setMockInitialValues({});
        final api = NexApiClient();
        await api.signIn(
          email: Platform.environment['NEX_TEST_EMAIL']!,
          password: Platform.environment['NEX_TEST_PASSWORD']!,
        );
        final settings = await api.settings();
        expect((settings['profile'] as Map)['country'], 'RO');
        final results = await api.search('Arrival');
        final arrival = results.firstWhere((i) => i.id == 329865);
        await api.saveWatchlist(arrival);
        expect(
          (await api.list('/api/me/watchlist'))
              .any((r) => r['tmdbId'] == 329865),
          isTrue,
        );
        await api.react(arrival, 'super_like');
        expect(
          (await api.list('/api/me/history'))
              .any((r) => r['tmdbId'] == arrival.id),
          isFalse,
        );
        await api.markWatched(arrival);
        expect((await api.list('/api/me/taste')).isNotEmpty, isTrue);
        final recommendations = await api.recommend();
        expect(recommendations, isNotEmpty);
        expect(recommendations.first['reason'], isA<String>());
        expect((await api.list('/api/tv/upcoming')).isNotEmpty, isTrue);
        final directory = await api.list('/api/tv/channels');
        expect(directory, isNotEmpty);
        final channelId = directory.first['id'] as String;
        await api.setChannelFavorite(channelId, true);
        expect(
          (await api.list('/api/tv/channels?favorites=true'))
              .any((c) => c['id'] == channelId && c['favorite'] == true),
          isTrue,
        );
        final tv = await api.tvDiscover();
        expect(tv['live'], isA<List>());
        expect(tv['upcoming'], isA<List>());
        await api.setChannelFavorite(channelId, false);
        final chat = await api.chat(
          'Where can I watch Arrival (2016), the Denis Villeneuve film with '
          'Amy Adams (TMDB movie ID 329865), in Romania?',
        );
        final blocks = (chat['blocks'] as List).cast<Map>();
        final availabilityAnswer = blocks
            .where((block) => block['type'] == 'text')
            .map((block) => block['content'] as String? ?? '')
            .join(' ')
            .toLowerCase();
        expect(
          blocks.any(
                (block) => switch (block['type']) {
                  'availability_block' => block['item']?['id'] == arrival.id,
                  'movie_carousel' => (block['items'] as List).any(
                    (item) => item['id'] == arrival.id,
                  ),
                  _ => false,
                },
              ) ||
              (availabilityAnswer.contains('arrival') &&
                  RegExp(r'availab|stream|watch|rent|buy|offer')
                      .hasMatch(availabilityAnswer)),
          isTrue,
          reason: 'Availability can be grounded in a title card or in text.',
        );
        await api.removeWatchlist(arrival);
        bool arrivalSaved(List<Map<String, dynamic>> rows) => rows.any(
          (row) => row['mediaType'] == 'movie' && row['tmdbId'] == arrival.id,
        );
        expect(arrivalSaved(await api.list('/api/me/watchlist')), isFalse);
        final action = await api.chat(
          'Add the movie Arrival (2016, TMDB ID 329865) to my watchlist.',
          sessionId: chat['sessionId'] as String,
        );
        expect(
          (action['blocks'] as List).any(
            (b) =>
                b['type'] == 'library_changes' &&
                b['status'] == 'preview' &&
                (b['items'] as List).any((item) => item['id'] == arrival.id),
          ),
          isTrue,
        );
        expect(arrivalSaved(await api.list('/api/me/watchlist')), isFalse);
        final confirmation = (action['blocks'] as List)
            .where((b) => b['type'] == 'quick_actions')
            .expand((b) => b['actions'] as List)
            .cast<String>()
            .firstWhere((s) => s.startsWith('Confirm changes '));
        final saved = await api.chat(
          confirmation,
          sessionId: chat['sessionId'] as String,
        );
        expect(
          (saved['blocks'] as List).any(
            (b) => b['type'] == 'library_changes' && b['status'] == 'saved',
          ),
          isTrue,
        );
        expect(arrivalSaved(await api.list('/api/me/watchlist')), isTrue);
        await api.removeWatchlist(arrival);
        expect(arrivalSaved(await api.list('/api/me/watchlist')), isFalse);
        final restoredContainer = ProviderContainer();
        try {
          expect(
            await restoredContainer
                .read(appControllerProvider.notifier)
                .restoreSession(),
            isTrue,
          );
          expect(
            restoredContainer.read(appControllerProvider).demoMode,
            isFalse,
          );
          expect(
            restoredContainer
                .read(appControllerProvider)
                .reactions[arrival.key],
            'super_like',
          );
          expect(
            restoredContainer.read(appControllerProvider).watched,
            contains(arrival.key),
          );
          await restoredContainer
              .read(appControllerProvider.notifier)
              .react(arrival, 'meh');
          await restoredContainer
              .read(appControllerProvider.notifier)
              .refreshLive();
          expect(
            restoredContainer
                .read(appControllerProvider)
                .reactions[arrival.key],
            'meh',
          );
          await restoredContainer
              .read(appControllerProvider.notifier)
              .react(arrival, null);
          expect(
            (await api.list('/api/me/history'))
                .any((r) => r['tmdbId'] == arrival.id),
            isTrue,
          );
          await api.removeWatched(arrival);
          expect(
            (await api.list('/api/me/feedback'))
                .any((r) => r['tmdbId'] == arrival.id),
            isFalse,
          );
        } finally {
          restoredContainer.dispose();
        }
        await api.signOut();
        await expectLater(api.settings(), throwsA(anything));
      } on DioException catch (error) {
        // Report route/status only, never auth headers, private prompts or bodies.
        final data = error.response?.data;
        final code = data is Map && data['error'] is Map
            ? data['error']['code']
            : null;
        fail(
          'Live HTTP failed: ${error.requestOptions.method} ${error.requestOptions.uri.path}; status=${error.response?.statusCode}; code=${code is String && RegExp(r"^[A-Z_]+$").hasMatch(code) ? code : "withheld"}',
        );
      }
    },
    skip: Platform.environment['NEX_TEST_PASSWORD'] == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
  testWidgets(
    'live Browse renders real backend recommendations',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(appControllerProvider.notifier);
      final ok = await tester.runAsync(
        () => controller.authenticate(
          create: false,
          name: '',
          email: Platform.environment['NEX_TEST_EMAIL']!,
          password: Platform.environment['NEX_TEST_PASSWORD']!,
        ),
      );
      expect(ok, isTrue);
      expect(container.read(appControllerProvider).demoMode, isFalse);
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundaryKey = GlobalKey();
      await tester.runAsync(() async {
        final font = File('C:/Windows/Fonts/arial.ttf');
        if (await font.exists()) {
          final loader = FontLoader('sans-serif')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b)));
          await loader.load();
        }
        final icons = FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: NexTheme.dark,
            home: RepaintBoundary(key: boundaryKey, child: const HomeShell()),
          ),
        ),
      );
      for (
        var attempt = 0;
        attempt < 60 && controller.browseHero == null;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 1)),
        );
        await tester.pump();
      }
      expect(controller.browseHero, isNotNull);
      await tester.pump(const Duration(seconds: 2));
      // The catalog includes library titles, including Seen titles intentionally
      // excluded from the Home hero. Assert the actual presentation selection.
      final homeTitle = controller.browseHero!.title;
      expect(find.text(homeTitle), findsWidgets);
      Future<void> capture(String name) => tester.runAsync(() async {
        final image =
            await (boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/verification').create(recursive: true);
        await File('build/verification/live-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await capture('browse');
      await tester.tap(find.text('TV Guide').hitTestable());
      await tester.pump();
      for (var attempt = 0; attempt < 45; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 1)),
        );
        await tester.pump();
        if (find.byTooltip('Favourite channel').evaluate().isNotEmpty) break;
      }
      expect(find.text('Find a channel'), findsOneWidget);
      expect(find.byTooltip('Favourite channel'), findsWidgets);
      expect(tester.takeException(), isNull);
      await capture('tv');
      await tester.tap(find.byTooltip('Back to Home'));
      await tester.pump();
      expect(find.text(homeTitle), findsWidgets);

      final api = container.read(nexApiClientProvider);
      final cinemaPage = (await tester.runAsync(() => api.upcoming(1)))!;
      final cinemaTitles = (cinemaPage['data'] as List).cast<Map>();
      expect(
        cinemaTitles,
        isNotEmpty,
        reason: 'The cinema smoke test needs a populated country feed',
      );
      final expectedTitles = {
        for (final title in cinemaTitles) title['id']: title,
      };
      await tester.tap(find.text('Coming to cinemas').hitTestable());
      await tester.pump();
      final cinemaCards = find.descendant(
        of: find.byType(UpcomingMovies),
        matching: find.byType(ContentCard),
      );
      for (
        var attempt = 0;
        attempt < 45 && cinemaCards.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 1)),
        );
        await tester.pump();
      }
      expect(cinemaCards, findsWidgets);
      final cinemaTitle = tester.widget<ContentCard>(cinemaCards.first).item;
      expect(expectedTitles, contains(cinemaTitle.id));
      final expected = expectedTitles[cinemaTitle.id]!;
      expect(cinemaTitle.title, expected['title']);
      expect(cinemaTitle.releaseDate, expected['releaseDate']);
      final date = calendarDateLabel(cinemaTitle.releaseDate, shortMonth: true);
      expect(date, isNotNull);
      expect(
        find.descendant(
          of: cinemaCards.first,
          matching: find.textContaining(date!),
        ),
        findsOneWidget,
      );
      await capture('cinemas');
      await tester.tap(find.byTooltip('Back to Home'));
      await tester.pump();
      expect(find.text(homeTitle), findsWidgets);
      expect(find.byType(UpcomingMovies), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: Platform.environment['NEX_TEST_PASSWORD'] == null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
