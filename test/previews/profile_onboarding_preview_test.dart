import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/presentation/auth/profile_onboarding_screen.dart';
import 'package:paypr/presentation/providers/auth_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/golden_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Preview Profile Onboarding (Workspace Creation Page)', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'development_allow_ledger_creation': false,
    });
    final prefs = await SharedPreferences.getInstance();
    await expectPageGolden(
      tester,
      page: const ProfileOnboardingScreen(userId: 'preview_user_123'),
      goldenName: 'profile_onboarding_page',
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
  });
}
