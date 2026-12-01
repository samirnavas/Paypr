# Paypr

Paypr is an offline-first Flutter personal finance and accounting app. Profile type is fixed at creation.

- **Expense tracker** provides wallets, expense and income transactions, transfers, categories, budgets, recurring rules, receipt attachments, and reports.
- **Guest mode & account migration**: Users can start offline as a guest without an account and later sign in to migrate their guest workspaces, transactions, wallets, budgets, recurring rules, and local receipt attachments into their authenticated account in a single local transaction with cross-account isolation and retryable sync.
- **Business ledger (Coming Soon)**: Ledger profile creation is gated behind Coming Soon in release builds (`kDebugMode` only during development). Legacy ledger accounting code and tables preserve compatibility for existing/development data. ERP screens, modes, and licensing are outside the release scope.

Drift stores records locally. The sync outbox and workspace command engine synchronize profile-scoped changes to Supabase. Ledger postings use integer minor units, internal double-entry journals, and an audit trail.

## Local checks

```sh
flutter pub get
flutter analyze
flutter test
```

Flutter tests use local Drift or simulated remotes for most workflows. Verify live authentication delivery, authenticated Supabase policy enforcement, native receipt and share behavior, and device layouts in staging before release.

- **Receipt synchronization**: Offline and guest receipts are saved locally in app documents. When signed in and synced, receipts are uploaded to the private `ledgerpulse-private` Supabase Storage bucket (`workspaces/<workspace_id>/<receipt_id>`) and cached locally. Guest/offline receipts remain device-local until the user signs in and completes sync.

The GitHub Actions workflow runs Flutter analysis, selected financial and sync tests, and unsigned Android and iOS release builds. Store distribution still requires platform signing.

See the [Paypr identity rollout](docs/paypr-identity.md) for package IDs, signing setup, and how to protect data in legacy development installs.

## Android release builds

Use an ignored `android/key.properties` file with `storeFile`, `storePassword`, `keyAlias`, and `keyPassword` to sign a production build. Resolve relative keystore paths from the Android project directory. Keep the signing file and private key outside version control. A checkout without that file can compile an unsigned release artifact.

Configure hosted legal URLs at build time when building for store distribution:

```sh
flutter build apk --release --split-per-abi \
  --dart-define=PRIVACY_POLICY_URL=https://... \
  --dart-define=TERMS_OF_SERVICE_URL=https://...
flutter build appbundle --release \
  --dart-define=PRIVACY_POLICY_URL=https://... \
  --dart-define=TERMS_OF_SERVICE_URL=https://...
```

APKs are written to `build/app/outputs/flutter-apk/`. Verify the signing certificate on the distribution artifact. Build and sign the iOS release on macOS with Xcode and the intended provisioning profile.

## Ledger schema rollout

The app adds two nullable columns when upgrading a Drift database to version 13. Back up local databases and pending outboxes before a staged rollout. Apply the corresponding additive Supabase migration on staging before testing sync, then obtain approval before applying it to production. Install the server migration before distributing clients that write structured ledger fields. Existing notes and journals are retained. Clients read the legacy payment prefix when the structured method is absent. Older client builds cannot display the structured method or classify refunds and adjustments correctly, so validate mixed-version sync and coordinate the client upgrade. Restore a pre-upgrade backup if an in-place rollback is required.

## Release gate

Run the [read-only ledger reconciliation](scripts/reconcile_ledger_postings.sql) on an approved snapshot before preparing or applying a data repair. Verify profile-mode enforcement, stale-write protection, and the role matrix on staging. The [architecture specification](docs/architecture/target-architecture.md) distinguishes the release implementation from future infrastructure work.
