import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';

import '../screens/title_loader.dart';
import '../models/content.dart';
import '../models/people.dart';
import '../screens/person_filmography_screen.dart';
import '../screens/auth_screen.dart';
import '../screens/home_shell.dart';
import '../screens/library_screen.dart';
import '../screens/onboarding_screen.dart';
import '../screens/profile_screen.dart';
import '../screens/notifications_screen.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/taste_screen.dart';

final router = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(path: '/', builder: (_, _) => const AuthScreen()),
    GoRoute(path: '/onboarding', builder: (_, _) => const OnboardingScreen()),
    GoRoute(
      path: '/home',
      builder: (_, state) => HomeShell(
        openTv: state.uri.queryParameters['tv'] == '1',
        openCinemas: state.uri.queryParameters['cinemas'] == '1',
        openChat: state.uri.queryParameters['chat'] == '1',
      ),
    ),
    GoRoute(path: '/chat', redirect: (_, _) => '/home?chat=1'),
    GoRoute(path: '/search', builder: (_, _) => const SearchScreen()),
    GoRoute(
      path: '/person/:id',
      builder: (_, state) {
        final id = int.tryParse(state.pathParameters['id'] ?? '') ?? 0;
        final extra = state.extra;
        return PersonFilmographyScreen(
          key: ValueKey(id),
          id: id,
          preview: extra is PersonSummary && extra.id == id ? extra : null,
        );
      },
    ),
    GoRoute(path: '/catalog', redirect: (_, _) => '/home'),
    GoRoute(path: '/channels', redirect: (_, _) => '/home?tv=1'),
    GoRoute(path: '/cinemas', redirect: (_, _) => '/home?cinemas=1'),
    GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen()),
    GoRoute(
      path: '/notifications',
      builder: (_, _) => const NotificationsScreen(),
    ),
    GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
    GoRoute(path: '/taste', builder: (_, _) => const TasteScreen()),
    GoRoute(
      path: '/watchlist',
      builder: (_, _) => const LibraryScreen(watched: false),
    ),
    GoRoute(
      path: '/history',
      builder: (_, _) => const LibraryScreen(watched: true),
    ),
    GoRoute(
      path: '/title/:type/:id',
      builder: (_, state) {
        final extra = state.extra;
        final item = switch (extra) {
          TitleRecommendation(:final item) => item,
          ContentItem() => extra,
          _ => null,
        };
        final id = int.tryParse(state.pathParameters['id'] ?? '');
        final mediaType = state.pathParameters['type'] ?? 'movie';
        final matching =
            item != null && item.id == id && item.mediaType.name == mediaType;
        return TitleLoader(
          key: ValueKey('$mediaType:$id'),
          id: id ?? 0,
          mediaType: mediaType,
          preview: matching && !item.metadataOnly ? item : null,
          recommendationExplanation: matching && extra is TitleRecommendation
              ? item.recommendationExplanation
              : null,
        );
      },
    ),
  ],
);
