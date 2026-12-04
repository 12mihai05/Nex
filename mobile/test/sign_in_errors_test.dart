import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nex/src/data/api_client.dart';

class SignInAdapter implements HttpClientAdapter {
  SignInAdapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => respond(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  NexApiClient api(Future<ResponseBody> Function(RequestOptions) respond) {
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
      ..httpClientAdapter = SignInAdapter(respond);
    addTearDown(dio.close);
    return NexApiClient(client: dio);
  }

  Future<void> signIn(NexApiClient client) => client.signIn(
    email: 'synthetic@example.test',
    password: 'synthetic-password',
  );

  for (final (label, status, body, message) in [
    (
      'unknown email',
      401,
      '{"code":"INVALID_EMAIL_OR_PASSWORD"}',
      'Email or password is incorrect.',
    ),
    (
      'wrong password',
      401,
      '{"code":"INVALID_EMAIL_OR_PASSWORD"}',
      'Email or password is incorrect.',
    ),
    (
      'invalid input',
      400,
      '{"code":"INVALID_EMAIL"}',
      'Enter a valid email address and password.',
    ),
    (
      'rate limit',
      429,
      'Too many requests',
      'Too many sign-in attempts. Please try again later.',
    ),
    (
      'HTML gateway',
      502,
      '<html>Bad gateway</html>',
      'Nex sign-in is temporarily unavailable. Please try again later.',
    ),
    (
      'service error',
      503,
      '{"error":{"code":"UNAVAILABLE"}}',
      'Nex sign-in is temporarily unavailable. Please try again later.',
    ),
    (
      'expired session',
      401,
      '{"code":"SESSION_EXPIRED"}',
      'Your session expired. Please sign in again.',
    ),
  ]) {
    test('sign-in explains $label', () async {
      final client = api((request) async {
        expect(request.path, '/api/auth/sign-in/email');
        return ResponseBody.fromString(
          body,
          status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });
      await expectLater(
        signIn(client),
        throwsA(
          isA<SignInException>().having(readableApiError, 'message', message),
        ),
      );
    });
  }

  for (final (type, message) in [
    (
      DioExceptionType.connectionError,
      'Could not connect to Nex. Check your connection and try again.',
    ),
    (DioExceptionType.receiveTimeout, 'Sign-in timed out. Please try again.'),
  ]) {
    test('sign-in explains ${type.name}', () async {
      final client = api((request) async {
        throw DioException(requestOptions: request, type: type);
      });
      await expectLater(
        signIn(client),
        throwsA(
          isA<SignInException>().having(readableApiError, 'message', message),
        ),
      );
    });
  }

  test(
    'a valid retry captures the bearer after rejected credentials',
    () async {
      var requests = 0;
      final client = api((_) async {
        if (++requests == 1) {
          return ResponseBody.fromString(
            '{"code":"INVALID_EMAIL_OR_PASSWORD"}',
            401,
          );
        }
        return ResponseBody.fromString(
          '{}',
          200,
          headers: {
            'set-auth-token': ['synthetic-bearer'],
          },
        );
      });
      await expectLater(signIn(client), throwsA(isA<SignInException>()));
      expect(await client.hasStoredSession(), isFalse);
      await signIn(client);
      expect(await client.hasStoredSession(), isTrue);
    },
  );
}
