import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paypr/data/mock/mock_auth_repository.dart';
import 'package:paypr/presentation/auth/phone_input_screen.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Google Sign-In Linking Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('Tapping Continue with Google triggers Google Sign-In', (tester) async {
      final mockAuth = MockAuthRepository(isAuthenticated: false, userId: null);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(mockAuth),
          ],
          child: const MaterialApp(
            home: PhoneInputScreen(initialMode: AuthMode.signUp),
          ),
        ),
      );

      await tester.pumpAndSettle();

      final googleButton = find.widgetWithText(OutlinedButton, 'Continue with Google');
      expect(googleButton, findsOneWidget);

      await tester.ensureVisible(googleButton);
      await tester.tap(googleButton);
      await tester.pump(const Duration(milliseconds: 100));

      expect(mockAuth.isAuthenticated, isTrue);
    });

    test('AuthController signInWithGoogle updates state correctly', () async {
      final mockAuth = MockAuthRepository(isAuthenticated: false, userId: null);
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(mockAuth),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(authControllerProvider.notifier);
      final result = await controller.signInWithGoogle();

      expect(result, isTrue);
      final authState = container.read(authControllerProvider);
      expect(authState.isAuthenticated, isTrue);
      expect(authState.userId, equals(MockAuthRepository.validMockUuid));
    });
  });
}
