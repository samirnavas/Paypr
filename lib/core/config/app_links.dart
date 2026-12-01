/// Centralized external legal and support URLs for Paypr.
/// Defaults can be overridden at build time via `--dart-define`.
abstract final class AppLinks {
  static const String websiteUrl = String.fromEnvironment(
    'WEBSITE_URL',
    defaultValue: 'https://samirnavas.github.io/paypr-website/',
  );

  static const String privacyPolicyUrl = String.fromEnvironment(
    'PRIVACY_POLICY_URL',
    defaultValue: 'https://samirnavas.github.io/paypr-website/privacy.html',
  );

  static const String termsOfServiceUrl = String.fromEnvironment(
    'TERMS_OF_SERVICE_URL',
    defaultValue: 'https://samirnavas.github.io/paypr-website/terms.html',
  );

  static const String accountDeletionUrl = String.fromEnvironment(
    'ACCOUNT_DELETION_URL',
    defaultValue:
        'https://samirnavas.github.io/paypr-website/delete-account.html',
  );

  static const String supportUrl = String.fromEnvironment(
    'SUPPORT_URL',
    defaultValue: 'https://samirnavas.github.io/paypr-website/support.html',
  );

  static Uri? get websiteUri => _parseHttpsUri(websiteUrl);
  static Uri? get privacyPolicyUri => _parseHttpsUri(privacyPolicyUrl);
  static Uri? get termsOfServiceUri => _parseHttpsUri(termsOfServiceUrl);
  static Uri? get accountDeletionUri => _parseHttpsUri(accountDeletionUrl);
  static Uri? get supportUri => _parseHttpsUri(supportUrl);

  static Uri? _parseHttpsUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        uri.scheme != 'https' ||
        !uri.hasAuthority) {
      return null;
    }
    return uri;
  }
}
