import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paypr/data/mock/mock_auth_repository.dart';
import 'package:paypr/data/repositories/supabase_auth_repository.dart';
import 'package:paypr/domain/repositories/i_auth_repository.dart';
import 'package:paypr/presentation/auth/phone_input_screen.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _endpoint = 'https://auth.example.invalid';
const _email = 'account@example.com';
const _newEmail = 'updated@example.com';
const _id = '11111111-2222-4333-8444-555555555555';
const _createdAt = '2026-01-01T00:00:00.000Z';
const _password = ' passphrase with spaces ';
const _code = '123456';

Map<String, Object?> _user({
  String email = _email,
  String? newEmail,
  bool confirmed = true,
}) => {
  'id': _id,
  'aud': 'authenticated',
  'role': 'authenticated',
  'email': email,
  'new_email': ?newEmail,
  'email_confirmed_at': confirmed ? _createdAt : null,
  'created_at': _createdAt,
};

Map<String, Object?> _session({String email = _email, String? newEmail}) {
  String encode(Map<String, Object> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final header = encode({'alg': 'HS256', 'typ': 'JWT'});
  final claims = encode({
    'sub': _id,
    'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
  });
  return {
    'access_token': '$header.$claims.fixture',
    'refresh_token': 'fixture-refresh-token',
    'expires_in': 3600,
    'token_type': 'bearer',
    'user': _user(email: email, newEmail: newEmail),
  };
}

http.Response _json(Map<String, Object?> value, [int status = 200]) =>
    http.Response(
      jsonEncode(value),
      status,
      headers: {'content-type': 'application/json'},
    );

http.Response _authError(String code, [int status = 400]) =>
    _json({'code': status, 'error_code': code, 'msg': code}, status);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SupabaseAuthRepository repository;
  late SupabaseClient client;
  late List<String> requests;

  Future<void> setUpAuth(
    http.Response Function(String path, Map<String, dynamic> body) handle,
  ) async {
    SharedPreferences.setMockInitialValues({});
    requests = [];
    final transport = MockClient((request) async {
      final path = request.url.pathSegments.last;
      requests.add(path);
      final body = request.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(request.body) as Map<String, dynamic>;
      return handle(path, body);
    });
    client = SupabaseClient(
      _endpoint,
      'fixture-key',
      httpClient: transport,
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );
    repository = SupabaseAuthRepository(
      client: client,
      prefs: await SharedPreferences.getInstance(),
      codeClientFactory: () => GoTrueClient(
        url: '$_endpoint/auth/v1',
        httpClient: transport,
        flowType: AuthFlowType.implicit,
        autoRefreshToken: false,
      ),
    );
    addTearDown(() async {
      repository.dispose();
      await client.dispose();
    });
  }

  test(
    'signup waits for its code and resend uses the signup endpoint',
    () async {
      var verifyAttempts = 0;
      var resendAttempts = 0;
      await setUpAuth((path, body) {
        switch (path) {
          case 'signup':
            expect(body['password'], _password);
            expect(body['data'], {'full_name': 'Example User'});
            return _json(_user(confirmed: false));
          case 'resend':
            expect(body['email'], _email);
            expect(body['type'], 'signup');
            return ++resendAttempts == 1
                ? _authError('over_email_send_rate_limit', 429)
                : _json({});
          case 'verify':
            expect(body['type'], 'signup');
            expect(body['email'], _email);
            return ++verifyAttempts <= 2
                ? _authError('otp_expired', 403)
                : _json(_session());
          case 'logout':
            return _json({});
        }
        fail('Unexpected request $path');
      });
      final result = await repository.signUpWithEmailAndPassword(
        email: _email,
        password: _password,
        name: 'Example User',
      );
      expect(result.requiresEmailConfirmation, isTrue);
      expect(result.userId, isNull);
      expect(repository.currentSessionToken, isNull);
      expect(repository.isAuthenticated, isFalse);

      await expectLater(
        repository.sendEmailCode(_email, EmailCodePurpose.signup),
        throwsA(
          isA<AuthException>().having(
            (e) => e.code,
            'code',
            'over_email_send_rate_limit',
          ),
        ),
      );
      await repository.sendEmailCode(_email, EmailCodePurpose.signup);
      for (final code in ['111111', _code]) {
        await expectLater(
          repository.verifySignupCode(_email, code),
          throwsA(
            isA<AuthException>().having((e) => e.code, 'code', 'otp_expired'),
          ),
        );
        expect(repository.isAuthenticated, isFalse);
      }
      await repository.verifySignupCode(_email, _code);
      expect(repository.currentUserId, _id);
      expect(repository.isCurrentEmailVerified, isTrue);
      await repository.logout();
      expect(repository.isAuthenticated, isFalse);
      expect(requests, [
        'signup',
        'resend',
        'resend',
        'verify',
        'verify',
        'verify',
        'logout',
      ]);
    },
  );

  test('duplicate signup uses the generic verification response', () async {
    await setUpAuth((path, _) {
      expect(path, 'signup');
      return _authError('user_already_exists', 422);
    });
    final result = await repository.signUpWithEmailAndPassword(
      email: _email,
      password: _password,
      name: 'Example User',
    );
    expect(result.isSuccess, isTrue);
    expect(result.requiresEmailConfirmation, isTrue);
    expect(result.userId, isNull);
    expect(repository.isAuthenticated, isFalse);
  });

  test(
    'signup reports a confirmation email error as a service failure',
    () async {
      await setUpAuth((path, _) {
        expect(path, 'signup');
        return _json({'msg': 'Error sending confirmation email'}, 500);
      });
      final container = ProviderContainer(
        overrides: [authRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);

      final result = await container
          .read(authControllerProvider.notifier)
          .signUpWithEmailAndPassword(
            email: _email,
            password: _password,
            name: 'Example User',
          );
      expect(result.isSuccess, isFalse);
      expect(
        result.message,
        'Could not send the verification email. Try again later.',
      );
      expect(repository.isAuthenticated, isFalse);
    },
  );

  test(
    'other server failures and transport failures have different messages',
    () {
      expect(
        emailAuthError(
          AuthRetryableFetchException(
            message: 'Bad gateway',
            statusCode: '502',
          ),
        ),
        'The authentication service is temporarily unavailable. Try again later.',
      );
      expect(
        emailAuthError(
          AuthRetryableFetchException(message: 'Connection reset'),
        ),
        'Check your internet connection and try again.',
      );
    },
  );

  test(
    'signup with confirmation disabled cannot set the app session',
    () async {
      await setUpAuth(
        (path, _) => switch (path) {
          'signup' => _json(_session()),
          'logout' => _json({}),
          _ => fail('Unexpected request $path'),
        },
      );
      await expectLater(
        repository.signUpWithEmailAndPassword(
          email: _email,
          password: _password,
          name: 'Example User',
        ),
        throwsA(
          isA<AuthException>().having(
            (e) => e.code,
            'code',
            'email_confirmation_required',
          ),
        ),
      );
      expect(client.auth.currentSession, isNull);
      expect(repository.isAuthenticated, isFalse);
    },
  );

  test('password sign-in sends only a password grant', () async {
    var attempts = 0;
    await setUpAuth((path, body) {
      expect(path, 'token');
      expect(body['email'], _email);
      expect(body['password'], _password);
      return switch (++attempts) {
        1 => _authError('invalid_credentials'),
        2 => _authError('email_not_confirmed'),
        _ => _json(_session()),
      };
    });
    for (final code in ['invalid_credentials', 'email_not_confirmed']) {
      await expectLater(
        repository.signInWithEmailAndPassword(
          email: _email,
          password: _password,
        ),
        throwsA(
          isA<AuthException>().having((error) => error.code, 'code', code),
        ),
      );
      expect(repository.isAuthenticated, isFalse);
    }
    expect(
      await repository.signInWithEmailAndPassword(
        email: _email,
        password: _password,
      ),
      isTrue,
    );
    expect(requests, ['token', 'token', 'token']);
    expect(repository.currentUserId, _id);
  });

  test(
    'recovery stays isolated, retries a failed update and returns to sign-in',
    () async {
      var verified = false;
      var failedUpdate = false;
      var changed = false;
      await setUpAuth((path, body) {
        switch (path) {
          case 'recover':
            expect(body['email'], _email);
            return _json({});
          case 'verify':
            expect(body['type'], 'recovery');
            if (verified || body['token'] != _code) {
              return _authError('otp_expired', 403);
            }
            verified = true;
            return _json(_session());
          case 'user':
            expect(body['password'], _password);
            if (!failedUpdate) {
              failedUpdate = true;
              throw http.ClientException('Fixture network interruption');
            }
            changed = true;
            return _json(_user());
          case 'logout':
            return _json({});
          case 'token':
            expect(changed, isTrue);
            expect(body['password'], _password);
            return _json(_session());
        }
        fail('Unexpected request $path');
      });
      await repository.sendEmailCode(_email, EmailCodePurpose.recovery);
      await expectLater(
        repository.verifyRecoveryCode(_email, '000000'),
        throwsA(isA<AuthException>()),
      );
      await repository.verifyRecoveryCode(_email, _code);
      expect(client.auth.currentSession, isNull);
      expect(repository.isAuthenticated, isFalse);
      await expectLater(repository.resetPassword(_password), throwsA(anything));
      await repository.resetPassword(_password);
      expect(repository.isAuthenticated, isFalse);
      await expectLater(
        repository.verifyRecoveryCode(_email, _code),
        throwsA(isA<AuthException>()),
      );
      await expectLater(
        repository.resetPassword(_password),
        throwsA(isA<AuthSessionMissingException>()),
      );
      expect(
        await repository.signInWithEmailAndPassword(
          email: _email,
          password: _password,
        ),
        isTrue,
      );
      expect(repository.currentUserId, _id);
    },
  );

  test(
    'secure email change confirms both inboxes and keeps the same ID',
    () async {
      var pending = false;
      var changed = false;
      await setUpAuth((path, body) {
        switch (path) {
          case 'token':
            return _json(_session(email: changed ? _newEmail : _email));
          case 'user':
            if (body.containsKey('email')) {
              expect(body['email'], _newEmail);
              pending = true;
            }
            return _json(
              _user(
                email: changed ? _newEmail : _email,
                newEmail: pending ? _newEmail : null,
              ),
            );
          case 'resend':
            expect(body['type'], 'email_change');
            expect(body['email'], _email);
            return _json({});
          case 'verify':
            expect(body['type'], 'email_change');
            if (body['email'] == _email) {
              return _json({'msg': 'Confirmation accepted', 'code': '200'});
            }
            expect(body['email'], _newEmail);
            changed = true;
            pending = false;
            return _json(_session(email: _newEmail));
          case 'logout':
            return _json({});
        }
        fail('Unexpected request $path');
      });
      await repository.signInWithEmailAndPassword(
        email: _email,
        password: _password,
      );
      await repository.requestEmailChange(_newEmail);
      await repository.resendEmailChange(_newEmail);
      expect(
        await repository.verifyEmailChange(
          destination: _email,
          newEmail: _newEmail,
          code: _code,
        ),
        isFalse,
      );
      expect(repository.currentUserEmail, _email);
      expect(
        await repository.verifyEmailChange(
          destination: _newEmail,
          newEmail: _newEmail,
          code: _code,
        ),
        isTrue,
      );
      expect(repository.currentUserEmail, _newEmail);
      expect(repository.currentUserId, _id);
    },
  );

  test(
    'a phone account adds a verified email before setting a password',
    () async {
      var pending = false;
      var verified = false;
      var passwordSet = false;
      const phone = '+919876543210';
      await setUpAuth((path, body) {
        switch (path) {
          case 'otp':
            expect(body['phone'], phone);
            expect(body['create_user'], isFalse);
            return _json({});
          case 'verify':
            if (body['type'] == 'sms') {
              expect(body['phone'], phone);
              final session = _session(email: '');
              session['user'] = {
                ..._user(email: '', confirmed: false),
                'phone': phone,
              };
              return _json(session);
            }
            expect(body['type'], 'email_change');
            expect(body['email'], _newEmail);
            verified = true;
            pending = false;
            return _json(_session(email: _newEmail));
          case 'user':
            if (body['email'] == _newEmail) pending = true;
            if (body['password'] == _password) passwordSet = true;
            return _json({
              ..._user(
                email: verified ? _newEmail : '',
                newEmail: pending ? _newEmail : null,
                confirmed: verified,
              ),
              'phone': phone,
            });
          case 'token':
            final session = _session(email: _newEmail);
            session['user'] = {..._user(email: _newEmail), 'phone': phone};
            return _json(session);
          case 'logout':
            return _json({});
        }
        fail('Unexpected request $path');
      });
      await repository.sendOtp(phone);
      expect(await repository.verifyOtp(phone, _code), isTrue);
      final id = repository.currentUserId;
      await expectLater(
        repository.changePassword(_password),
        throwsA(isA<AuthException>()),
      );
      await repository.requestEmailChange(_newEmail);
      expect(
        await repository.verifyEmailChange(
          destination: _newEmail,
          newEmail: _newEmail,
          code: _code,
        ),
        isTrue,
      );
      await repository.changePassword(_password);
      expect(passwordSet, isTrue);
      expect(repository.currentUserId, id);
      expect(repository.currentUserEmail, _newEmail);
      expect(repository.currentPhoneNumber, phone);
    },
  );

  test(
    'an SDK-restored session makes its existing identity available',
    () async {
      await setUpAuth((path, _) => fail('Unexpected request $path'));
      await client.auth.setInitialSession(jsonEncode(_session()));
      expect(repository.isAuthenticated, isTrue);
      expect(repository.currentUserId, _id);
      expect(repository.isCurrentEmailVerified, isTrue);
      expect(requests, isEmpty);
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('recovery returns to sign-in on ${platform.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(380, 730);
      tester.view.devicePixelRatio = 1;
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        final auth = MockAuthRepository(isAuthenticated: false);
        addTearDown(auth.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [authRepositoryProvider.overrideWithValue(auth)],
            child: MaterialApp(
              theme: ThemeData(platform: platform),
              home: const PhoneInputScreen(initialMode: AuthMode.login),
            ),
          ),
        );
        expect(find.text('Sign in with phone'), findsNothing);
        expect(find.text('Continue with Google'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('auth_email_field')),
          _email,
        );
        await tester.ensureVisible(find.text('Forgot password?'));
        await tester.tap(find.text('Forgot password?'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Send code'));
        await tester.pumpAndSettle();
        expect(find.text('Verify recovery code'), findsOneWidget);
        final input = find.byKey(const Key('verification_code_field'));
        expect(
          platform == TargetPlatform.iOS
              ? tester
                    .widget<CupertinoTextField>(
                      find.descendant(
                        of: input,
                        matching: find.byType(CupertinoTextField),
                      ),
                    )
                    .autofillHints
              : tester
                    .widget<TextField>(
                      find.descendant(
                        of: input,
                        matching: find.byType(TextField),
                      ),
                    )
                    .autofillHints,
          [AutofillHints.oneTimeCode],
        );
        await tester.enterText(input, _code);
        await tester.ensureVisible(find.text('Verify'));
        await tester.tap(find.text('Verify'));
        await tester.pumpAndSettle();
        expect(find.text('Reset password'), findsOneWidget);
        expect(auth.isAuthenticated, isFalse);
        await tester.enterText(
          find.byKey(const Key('new_password_field')),
          'New password',
        );
        await tester.enterText(
          find.byKey(const Key('confirm_new_password_field')),
          'New password',
        );
        await tester.ensureVisible(find.text('Save password'));
        await tester.tap(find.text('Save password'));
        await tester.pumpAndSettle();
        expect(
          find.text('Password updated. Sign in with your new password.'),
          findsOneWidget,
        );
        expect(auth.isAuthenticated, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
