class SupabaseConfig {
  static const String url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://awzxwsmfyrbnnuqkxuxu.supabase.co',
  );
  static const String anonKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImF3enh3c21meXJibm51cWt4dXh1Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTAxNzkyNzQsImV4cCI6MjEwNTc1NTI3NH0.v0awSgnhtbCLEOPGwbh8jpky_C1uRTRT5x5gL3AHlbo',
  );
  static const String publishableKey = anonKey;
  static const String authCallbackUrl = 'paypr://login-callback';
  // Web OAuth client ID from Google Cloud. Android uses this to request an ID token.
  static const String googleServerClientId =
      '292039016697-dkar4dnoannj72vdocntoe42ema6771k.apps.googleusercontent.com';

  static bool get isConfigured =>
      url.isNotEmpty &&
      anonKey.isNotEmpty &&
      !url.contains('mock') &&
      !anonKey.contains('mock');
}
