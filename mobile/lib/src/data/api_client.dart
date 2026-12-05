import 'package:dio/dio.dart';

import 'dart:convert';
import 'dart:math';

import 'chat_stream.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/content.dart';
import '../models/cast_credit.dart';
import '../models/people.dart';
import '../models/tv_program.dart';
import '../services/release_notification_service.dart';

typedef TitleSearchPage = ({List<ContentItem> items, bool hasMore});
typedef PeopleSearchPage = ({List<PersonSummary> people, bool hasMore});
typedef TitleAirings = ({List<TvProgram> programs, DateTime serverNow});

class NexApiClient {
  NexApiClient({FlutterSecureStorage? storage, Dio? client})
    : _storage = storage ?? const FlutterSecureStorage() {
    _dio =
        client ??
        Dio(
          BaseOptions(
            baseUrl: baseUrl,
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 120),
            // Native clients do not add Origin automatically. Better Auth requires
            // a trusted origin for production credential/session mutations.
            headers: {
              'Accept': 'application/json',
              'Origin': Uri.parse(baseUrl).origin,
            },
          ),
        );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final token = await _storage.read(key: _tokenKey);
          if (token != null) options.headers['Authorization'] = 'Bearer $token';
          handler.next(options);
        },
        onResponse: (response, handler) async {
          final renewed = response.headers.value('set-auth-token');
          if (renewed != null && renewed.isNotEmpty) {
            await _storage.write(key: _tokenKey, value: renewed);
          }
          handler.next(response);
        },
      ),
    );
  }

  static const baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8787',
  );
  static const _tokenKey = 'nex.auth.bearer';
  final FlutterSecureStorage _storage;
  late final Dio _dio;
  CancelToken? _searchCancel;
  void cancelSearch() {
    _searchCancel?.cancel();
  }

  Future<bool> hasStoredSession() async =>
      (await _storage.read(key: _tokenKey))?.isNotEmpty ?? false;

  Future<void> signUp({
    required String name,
    required String email,
    required String password,
    required String inviteCode,
  }) async {
    _resetHomePlans();
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/auth/sign-up/email',
      data: {
        'name': name,
        'email': email,
        'password': password,
        'inviteCode': inviteCode,
      },
    );
    await _captureToken(response);
  }

  Future<void> signIn({required String email, required String password}) async {
    _resetHomePlans();
    try {
      final response = await _dio.post<String>(
        '/api/auth/sign-in/email',
        data: {'email': email, 'password': password},
        options: Options(responseType: ResponseType.plain),
      );
      await _captureToken(response);
    } on DioException catch (error) {
      throw SignInException(_signInErrorMessage(error));
    }
  }

  Future<void> signOut() async {
    await ReleaseNotificationService.instance.stop();
    try {
      await _dio.post<void>('/api/auth/sign-out', data: <String, dynamic>{});
    } finally {
      _resetHomePlans();
      await _storage.delete(key: _tokenKey);
    }
  }

  Future<void> deleteAccount({String? password}) async {
    await _dio.post<void>(
      '/api/auth/delete-user',
      data: <String, dynamic>{'password': ?password},
    );
    _resetHomePlans();
    await _storage.delete(key: _tokenKey);
    await ReleaseNotificationService.instance.stop();
  }

  Future<List<ContentItem>> search(String query) async =>
      (await searchPage(query, 1)).items;
  Future<TitleSearchPage> searchPage(String query, int page) =>
      _searchTitles(query, 'title', page);
  Future<List<ContentItem>> searchOnboarding(String query) async =>
      (await _searchTitles(query, 'onboarding', 1)).items;
  Future<TitleSearchPage> _searchTitles(
    String query,
    String mode,
    int page,
  ) async {
    cancelSearch();
    _searchCancel = CancelToken();
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/search',
      queryParameters: {'q': query, 'mode': mode, 'page': page},
      cancelToken: _searchCancel,
    );
    final items = ((response.data?['data'] as List?) ?? [])
        .map(
          (item) => ContentItem.fromJson((item as Map).cast<String, dynamic>()),
        )
        .toList();
    return (items: items, hasMore: response.data?['meta']?['hasMore'] == true);
  }

  Future<List<Map<String, dynamic>>> recommend() async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/recommend',
      data: {'filter': <String, dynamic>{}},
    );
    return ((response.data?['data'] as List?) ?? [])
        .map((item) => (item as Map).cast<String, dynamic>())
        .toList();
  }

  Future<Map<String, dynamic>> filteredCatalog(
    Map<String, dynamic> filters,
  ) async => (await _dio.get<Map<String, dynamic>>(
    '/api/catalog',
    queryParameters: filters,
  )).data!;

  Future<void> clearChat() => _dio.delete<void>('/api/chat');
  Future<Map<String, dynamic>> upcoming(int page) async =>
      (await _dio.get<Map<String, dynamic>>(
        '/api/upcoming',
        queryParameters: {'page': page},
      )).data!;
  Future<void> setReleaseFollow(ContentItem item, String kind, bool enabled) =>
      _dio.post<void>(
        '/api/me/release-subscriptions',
        data: {
          'mediaType': item.mediaType.name,
          'tmdbId': item.id,
          'kind': kind,
          'enabled': enabled,
        },
      );
  Future<void> setSeriesAlerts(bool enabled) => _dio.post<void>(
    '/api/me/release-settings',
    data: {'followSeenSeries': enabled},
  );
  Future<Map<String, dynamic>> releaseNotifications({
    int offset = 0,
    bool pending = false,
  }) => object('/api/me/notifications?offset=$offset&pending=$pending');
  Future<void> acknowledgeNotifications(List<String> ids, String kind) =>
      _dio.post<void>(
        '/api/me/notifications/ack',
        data: {'ids': ids, 'kind': kind},
      );

  Future<Map<String, dynamic>> chat(
    String message, {
    String? sessionId,
    void Function(String)? onProgress,
  }) async {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final requestId =
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    final data = <String, dynamic>{'message': message, 'requestId': requestId};
    if (sessionId case final value?) data['sessionId'] = value;
    late final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        '/api/chat',
        data: data,
        options: Options(
          responseType: ResponseType.stream,
          headers: {'Accept': 'text/event-stream'},
        ),
      );
    } on DioException catch (error) {
      final errorBody = error.response?.data;
      if (errorBody is ResponseBody) {
        try {
          error.response?.data = jsonDecode(
            await utf8.decoder.bind(errorBody.stream).join(),
          );
        } catch (_) {
          // An HTML gateway failure is not a trusted server error message.
        }
      }
      rethrow;
    }
    final body = response.data!;
    // Backwards-compatible with the existing deployment and replayed receipts.
    if (!(response.headers.value('content-type') ?? '').contains(
      'text/event-stream',
    )) {
      final payload =
          jsonDecode(await utf8.decoder.bind(body.stream).join()) as Map;
      return (payload['data'] as Map).cast<String, dynamic>();
    }
    try {
      await for (final event in decodeChatEvents(body.stream)) {
        final payload = (event['data'] as Map).cast<String, dynamic>();
        if (event['event'] == 'progress') {
          onProgress?.call(
            chatProgressLabel(payload['phase'] as String? ?? ''),
          );
        }
        if (event['event'] == 'result') {
          return (payload['data'] as Map).cast<String, dynamic>();
        }
        if (event['event'] == 'error') {
          throw const ChatDeliveryException(
            'Chat could not finish. Check your conversation and saved changes before retrying.',
          );
        }
      }
    } on ChatDeliveryException {
      rethrow;
    } catch (_) {
      throw const ChatDeliveryException(
        'Chat disconnected. Check the saved reply before sending the request again.',
      );
    }
    // Never automatically repeat an uncertain write after a broken stream.
    throw const ChatDeliveryException(
      'Chat disconnected. Reopen Chat to check the saved reply before retrying.',
    );
  }

  Future<void> saveWatchlist(ContentItem item) => _dio.post<void>(
    '/api/me/watchlist',
    data: {
      'tmdbId': item.id,
      'mediaType': item.mediaType.name,
      'title': item.title,
      'posterUrl': item.posterUrl,
    },
  );
  Future<void> removeWatchlist(ContentItem item) =>
      _dio.delete<void>('/api/me/watchlist/${item.mediaType.name}/${item.id}');
  Future<void> markWatched(ContentItem item) => _dio.post<void>(
    '/api/me/history',
    data: {
      'tmdbId': item.id,
      'mediaType': item.mediaType.name,
      'title': item.title,
      'posterUrl': item.posterUrl,
    },
  );
  Future<void> removeWatched(ContentItem item) =>
      _dio.delete<void>('/api/me/history/${item.mediaType.name}/${item.id}');
  Future<void> clearReaction(ContentItem item) =>
      _dio.delete<void>('/api/me/feedback/${item.mediaType.name}/${item.id}');
  Future<void> react(ContentItem item, String reaction) => _dio.put<void>(
    '/api/me/feedback',
    data: {
      'tmdbId': item.id,
      'mediaType': item.mediaType.name,
      'reaction': reaction,
    },
  );
  Future<void> saveSettings(Map<String, dynamic> data) =>
      _dio.put<void>('/api/me/settings', data: data);
  Future<void> saveTasteSignals(List<Map<String, dynamic>> signals) =>
      _dio.put<void>('/api/me/taste', data: {'signals': signals});
  Future<void> resetTaste() => _dio.delete<void>('/api/me/taste');
  Future<void> removeTaste(String dimension, String key) => _dio.delete<void>(
    '/api/me/taste/entry',
    queryParameters: {'dimension': dimension, 'key': key},
  );
  Future<Map<String, dynamic>> saveReminder(
    String epgProgramId,
    int offsetMinutes,
  ) async =>
      ((await _dio.post<Map<String, dynamic>>(
                '/api/me/reminders',
                data: {
                  'epgProgramId': epgProgramId,
                  'offsetMinutes': offsetMinutes,
                },
              )).data!['data']
              as Map)
          .cast<String, dynamic>();
  Future<void> cancelReminder(String id) =>
      _dio.delete<void>('/api/me/reminders/$id');
  Future<Map<String, dynamic>> settings() async =>
      ((await _dio.get<Map<String, dynamic>>('/api/me/settings')).data!['data']
              as Map)
          .cast<String, dynamic>();
  final _homePlans = <String, String>{};
  final _homeSeen = <String, Set<String>>{};
  final _planVersions = <String, int>{};
  int _planSerial = 0, _planEpoch = 0;
  void _resetHomePlans() {
    _homePlans.clear();
    _homeSeen.clear();
    _planVersions.clear();
    _planEpoch++;
  }

  Future<void> prepareTv() => _dio.post<void>('/api/tv/prepare');

  Future<TitleAirings> titleAirings(String type, int id) async {
    final response = (await _dio.get<Map<String, dynamic>>(
      '/api/title/$type/$id/broadcasts',
    )).data!;
    final meta = response['meta'] as Map?;
    return (
      programs: (response['data'] as List)
          .map(
            (row) => TvProgram.fromJson((row as Map).cast<String, dynamic>()),
          )
          .toList(),
      serverNow:
          DateTime.tryParse(meta?['serverNow'] as String? ?? '')?.toUtc() ??
          DateTime.now().toUtc(),
    );
  }

  Future<Map<String, dynamic>> object(String path) async =>
      ((await _dio.get<Map<String, dynamic>>(path)).data!['data'] as Map)
          .cast<String, dynamic>();
  Future<Map<String, dynamic>> generateTasteSummary() async =>
      ((await _dio.post<Map<String, dynamic>>('/api/me/taste-summary'))
                  .data!['data']
              as Map)
          .cast<String, dynamic>();
  Future<List<Map<String, dynamic>>> list(String path) async {
    final epoch = _planEpoch;
    var uri = Uri.parse(path);
    final params = Map<String, String>.from(uri.queryParameters);
    final discovery = uri.path == '/api/discovery';
    if (discovery) {
      params['firstRows'] = '3';
      params['compact'] = 'true';
      uri = uri.replace(queryParameters: params);
    }
    final keyEntries = params.entries.where((e) => e.key != 'batch').toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final key = keyEntries.map((e) => '${e.key}=${e.value}').join('&');
    final version = discovery && params['batch'] == '0' ? ++_planSerial : null;
    if (version != null) _planVersions[key] = version;
    if (discovery && params['batch'] != '0' && _homePlans.containsKey(key)) {
      params['plan'] = _homePlans[key]!;
      uri = uri.replace(queryParameters: params);
    }
    final capturedVersion = _planVersions[key];
    final response = discovery && params['batch'] != '0'
        ? (await _dio.post<Map<String, dynamic>>(
            '/api/discovery',
            data: {...params, 'seen': (_homeSeen[key] ?? {}).toList()},
          )).data!
        : (await _dio.get<Map<String, dynamic>>(uri.toString())).data!;
    if (discovery &&
        epoch == _planEpoch &&
        capturedVersion == _planVersions[key]) {
      if (params['batch'] == '0') _homeSeen[key] = {};
      final seen = _homeSeen.putIfAbsent(key, () => {});
      for (final row in response['data'] as List) {
        for (final ranked in row['items'] as List) {
          final item = ranked['item'];
          seen.add('${item['mediaType']}:${item['id']}');
        }
      }
    }
    if (discovery &&
        epoch == _planEpoch &&
        _planVersions[key] == version &&
        params['batch'] == '0' &&
        response['meta']?['plan'] is List) {
      if (_homePlans.length >= 16 && !_homePlans.containsKey(key)) {
        final oldest = _homePlans.keys.first;
        _homePlans.remove(oldest);
        _homeSeen.remove(oldest);
        _planVersions.remove(oldest);
      }
      _homePlans[key] = jsonEncode(response['meta']['plan']);
    }
    return (response['data'] as List)
        .map((r) => (r as Map).cast<String, dynamic>())
        .toList();
  }

  Future<Map<String, dynamic>> tvDiscover() async =>
      ((await _dio.get<Map<String, dynamic>>('/api/tv/discover')).data!['data']
              as Map)
          .cast<String, dynamic>();
  Future<void> setChannelFavorite(String channelId, bool favorite) =>
      _dio.put<void>(
        '/api/me/channel-favorites',
        data: {'channelId': channelId, 'favorite': favorite},
      );
  Future<ContentItem> title(String type, int id) async => ContentItem.fromJson(
    ((await _dio.get<Map<String, dynamic>>('/api/title/$type/$id'))
                .data!['data']
            as Map)
        .cast<String, dynamic>(),
  );
  Future<List<CastCredit>> titleCast(String type, int id) async =>
      (await list('/api/title/$type/$id/cast'))
          .map(CastCredit.fromJson)
          .toList();

  Future<PeopleSearchPage> searchPeople(String query, {int page = 1}) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/people/search',
      queryParameters: {'q': query, 'page': page},
    );
    final body = response.data!;
    return (
      people: (body['data'] as List)
          .map(
            (data) =>
                PersonSummary.fromJson((data as Map).cast<String, dynamic>()),
          )
          .toList(),
      hasMore: (body['meta'] as Map?)?['hasMore'] == true,
    );
  }

  Future<FilmographyPage> filmography(
    int id, {
    String mediaType = 'any',
    int? genre,
    int? coStar,
    Iterable<int> coStars = const [],
    String? query,
    String? after,
  }) async {
    final url = Uri(
      path: '/api/people/$id/filmography',
      queryParameters: {
        'mediaType': mediaType,
        if (genre != null) 'genre': '$genre',
        if (coStar != null) 'coStar': '$coStar',
        if (coStars.isNotEmpty) 'coStars': coStars.join(','),
        if (query != null && query.isNotEmpty) 'q': query,
        'after': ?after,
      },
    );
    return FilmographyPage.fromJson(await object(url.toString()));
  }

  Future<Map<String, dynamic>> surprise({
    int? maxMinutes,
    int? minMinutes,
    String mediaType = 'any',
    String? genre,
    String? mood,
    Set<int> excluded = const {},
    Set<int>? providers,
    String watchStatus = 'new',
  }) async =>
      ((await _dio.post<Map<String, dynamic>>(
                '/api/surprise',
                data: {
                  'maxRuntimeMinutes': maxMinutes,
                  'minRuntimeMinutes': minMinutes,
                  'mediaType': mediaType,
                  'genres': [?genre],
                  'mood': mood,
                  'excludedIds': excluded.toList(),
                  if (providers != null)
                    'providerIds': providers.toList()..sort(),
                  'watchStatus': watchStatus,
                },
              )).data!['data']
              as Map)
          .cast<String, dynamic>();
  Future<void> reject(ContentItem item) => _dio.post<void>(
    '/api/me/rejections',
    data: {'mediaType': item.mediaType.name, 'tmdbId': item.id},
  );
  Future<Map<String, dynamic>> analyzeTaste(Map<String, dynamic> data) async =>
      ((await _dio.post<Map<String, dynamic>>(
                '/api/onboarding/analyze',
                data: data,
              )).data?['data']
              as Map)
          .cast<String, dynamic>();

  Future<void> _captureToken(Response<dynamic> response) async {
    final token = response.headers.value('set-auth-token');
    if (token == null || token.isEmpty) {
      throw StateError('The backend did not return a mobile bearer token.');
    }
    await _storage.write(key: _tokenKey, value: token);
  }
}

class SignInException implements Exception {
  const SignInException(this.message);

  final String message;
}

String _signInErrorMessage(DioException error) {
  final status = error.response?.statusCode;
  if (status == 429) {
    return 'Too many sign-in attempts. Please try again later.';
  }
  if (status != null && status >= 500) {
    return 'Nex sign-in is temporarily unavailable. Please try again later.';
  }
  switch (error.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return 'Sign-in timed out. Please try again.';
    case DioExceptionType.connectionError:
      return 'Could not connect to Nex. Check your connection and try again.';
    default:
      break;
  }
  Object? body = error.response?.data;
  if (body is String) {
    try {
      body = jsonDecode(body);
    } on FormatException {
      body = null;
    }
  }
  final nested = body is Map ? body['error'] : null;
  final code = body is Map ? body['code'] : null;
  switch (code ?? (nested is Map ? nested['code'] : null)) {
    case 'INVALID_EMAIL_OR_PASSWORD':
    case 'USER_NOT_FOUND':
    case 'INVALID_PASSWORD':
      return 'Email or password is incorrect.';
    case 'INVALID_EMAIL':
    case 'VALIDATION_ERROR':
      return 'Enter a valid email address and password.';
    case 'SESSION_EXPIRED':
      return 'Your session expired. Please sign in again.';
  }
  if (status == 400 || status == 422) {
    return 'Enter a valid email address and password.';
  }
  return 'Could not sign in. Please try again.';
}

String readableApiError(Object error) {
  if (error is SignInException) return error.message;
  if (error is ChatDeliveryException) return error.message;
  if (error is DioException) {
    final body = error.response?.data;
    if (body is Map && body['error'] is Map) {
      return (body['error']['message'] as String?) ??
          'Nex could not complete that request.';
    }
    if (body is Map && body['code'] == 'INVALID_PASSWORD') {
      return 'That password is incorrect. Your account has not been deleted.';
    }
    if (body is Map && body['code'] == 'SESSION_EXPIRED') {
      return 'Please confirm your current password or sign in again to delete your account.';
    }
    if (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout) {
      return 'The Nex service is unavailable. Check your connection and try again.';
    }
  }
  return 'Something went wrong. Please try again.';
}
