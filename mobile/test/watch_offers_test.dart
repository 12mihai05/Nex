import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/core/theme.dart';
import 'package:nex/src/models/content.dart';
import 'package:nex/src/screens/title_loader.dart';
import 'package:nex/src/state/app_controller.dart';

import 'release_features_test.dart' show ReleaseApi, viewer;

class WatchOffersApi extends ReleaseApi {
  final requests = <Completer<ContentItem>>[];
  String country = 'RO';

  @override
  Future<Map<String, dynamic>> object(String path) async =>
      path.endsWith('/extras') ? <String, dynamic>{} : super.object(path);

  @override
  Future<Map<String, dynamic>> settings() async {
    final settings = await super.settings();
    (settings['profile'] as Map)['country'] = country;
    return settings;
  }

  @override
  Future<void> saveSettings(Map<String, dynamic> data) async {
    country = data['country'] as String;
  }

  @override
  Future<ContentItem> title(String type, int id) {
    final request = Completer<ContentItem>();
    requests.add(request);
    return request.future;
  }
}

ContentItem title({String? status, bool hasOffers = false}) =>
    ContentItem.fromJson({
      'id': 42,
      'title': 'Shared title',
      'overview': 'Cached premise.',
      'availabilityStatus': status,
      'availabilityLink': hasOffers
          ? 'https://www.themoviedb.org/movie/42/watch?locale=RO'
          : null,
      'availability': [
        if (hasOffers)
          for (final (index, access) in [
            'included',
            'free',
            'ads',
            'rent',
            'buy',
          ].indexed)
            {
              'providerId': index < 3 ? 8 : 9,
              'providerName': index < 3 ? 'Example Stream' : 'Example Store',
              'access': access,
              'owned': index < 3,
            },
      ],
    });

void main() {
  final visual = Platform.environment['NEX_VISUAL_QA'] == '1';
  if (visual) LiveTestWidgetsFlutterBinding();
  testWidgets('warm details revalidate offers and discard a prior country', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(450, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = WatchOffersApi();
    final container = await viewer(api);
    addTearDown(container.dispose);
    final capture = GlobalKey();
    if (visual) {
      await (FontLoader('sans-serif')..addFont(
            File('C:/Windows/Fonts/arial.ttf')
                .readAsBytes()
                .then(ByteData.sublistView),
          ))
          .load();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: NexTheme.dark,
          home: RepaintBoundary(
            key: capture,
            child: TitleLoader(
              id: 42,
              mediaType: 'movie',
              preview: title(hasOffers: true, status: 'reported'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.requests, hasLength(1));
    expect(find.text('Cached premise.'), findsOneWidget);
    expect(find.text('Checking watch availability…'), findsOneWidget);
    expect(find.text('Example Stream'), findsNothing);

    api.requests.first.complete(title(hasOffers: true, status: 'reported'));
    await tester.pumpAndSettle();
    expect(find.text('Example Stream'), findsNWidgets(3));
    expect(find.text('Example Store'), findsNWidgets(2));
    for (final label in [
      'Subscription',
      'Free',
      'Free with ads',
      'Rent',
      'Buy',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byTooltip('Your service'), findsNWidgets(3));
    expect(find.text('Availability data by JustWatch'), findsOneWidget);
    expect(find.text('Where to watch on TMDB'), findsOneWidget);
    if (visual) {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        find.text('Watch now').evaluate().single,
        alignment: .08,
      );
      await tester.pumpAndSettle();
      final boundary =
          capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('build/verification').create(recursive: true);
      await File('build/verification/watch-offers.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
      await tester.binding.setSurfaceSize(const Size(450, 1800));
    }

    await container.read(appControllerProvider.notifier).updateCountry('GB');
    await tester.pumpAndSettle();
    expect(api.requests, hasLength(2));
    expect(find.text('Example Stream'), findsNothing);
    expect(find.text('Where to watch on TMDB'), findsNothing);

    api.requests.last.completeError(TimeoutException('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Cached premise.'), findsOneWidget);
    expect(
      find.text('Could not check watch availability in GB.'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, 'Retry').first);
    await tester.pump();
    api.requests.last.complete(title(status: 'reported'));
    await tester.pumpAndSettle();
    expect(find.text('No watch offers reported in GB.'), findsOneWidget);
    expect(find.text('Example Stream'), findsNothing);
  });

  testWidgets(
    'a publisher edition has a named link without claiming a subscription',
    (tester) async {
      final api = WatchOffersApi();
      final container = await viewer(api);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: TitleLoader(id: 395991, mediaType: 'movie'),
          ),
        ),
      );
      api.requests.single.complete(
        ContentItem.fromJson({
          'id': 395991,
          'title': 'Only the Brave',
          'availabilityStatus': 'reported',
          'providerEdition': {
            'region': 'RO',
            'title': 'Line of Fire',
            'provider': 'Prime Video',
            'url':
                'https://www.primevideo.com/detail/0F73LV3KDS1BP0XH3DM2Q1189X',
          },
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Check Line of Fire on Prime Video'), findsOneWidget);
      expect(
        find.text('Subscription availability is unconfirmed in RO.'),
        findsOneWidget,
      );
      expect(find.text('Subscription'), findsNothing);
      await container.read(appControllerProvider.notifier).updateCountry('GB');
      await tester.pump();
      expect(find.text('Check Line of Fire on Prime Video'), findsNothing);
      api.requests.last.complete(title(status: 'reported'));
      await tester.pumpAndSettle();
      expect(find.text('Check Line of Fire on Prime Video'), findsNothing);
    },
  );

  testWidgets('cold details retain title when only the provider lookup fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(450, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = WatchOffersApi();
    final container = await viewer(api);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: TitleLoader(id: 42, mediaType: 'movie')),
      ),
    );
    expect(find.text('Shared title'), findsNothing);
    api.requests.single.complete(title(status: 'unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Cached premise.'), findsOneWidget);
    expect(
      find.text('Could not check watch availability in RO.'),
      findsOneWidget,
    );
    expect(find.text('No watch offers reported in RO.'), findsNothing);
  });
}
