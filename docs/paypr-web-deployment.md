# Deploy Paypr Web

Paypr Web shares the Flutter application, Drift schema, Supabase authentication, and workspace synchronization protocol used by the mobile apps. The desktop layout starts at 900 logical pixels. Ledger retains its existing **Coming Soon** release restriction.

## Connect Vercel and GitHub

1. Create or select a Vercel project for the GitHub repository. Use the repository root, the **Other** framework preset, and Node.js 22. Keep automatic Git deployments disabled. The checked-in Vercel configuration sets the build command and output directory, and GitHub Actions supplies Flutter 3.41.6.
2. In Vercel, set `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` under **Settings → Environment Variables**. Set the existing Paypr project origin and its `sb_publishable_` key in Production. Use a separate approved test project or an empty test account for Preview verification. Create a separate Vercel project for Preview if its credentials or team access need to be isolated.
3. Create GitHub environments named `preview` and `production`. In each environment, add `VERCEL_TOKEN` as a secret and `VERCEL_ORG_ID` and `VERCEL_PROJECT_ID` as variables. Obtain the IDs from Vercel project settings or from the project link configuration. Restrict production deployments to `main` and enable a required reviewer.
4. In **Supabase → Authentication → URL Configuration**, add the exact public web origin and `https://<web-domain>/auth/callback` to Redirect URLs. Add those same two URLs for an approved stable preview domain and for a localhost port if needed. Retain the mobile redirect and existing Site URL unless you intend to change its default behavior. Keep the signup confirmation and password recovery templates configured for Paypr’s existing email code flow using `{{ .Token }}`. If Google is enabled, keep its provider redirect pointed to the existing Supabase callback. [Supabase redirect documentation](https://supabase.com/docs/guides/auth/redirect-urls)
5. To deploy a preview before the workflow is available on the default branch, set the repository variable `PAYPR_ENABLE_WEB_PREVIEW` to `true` and push `feature/web-desktop`. Once the workflow is on the default branch, you can also use **GitHub → Actions → Paypr web → Run workflow** and select `preview`. Pull requests run validation without deployment credentials. Assign your stable preview domain to the preview deployment and verify authentication from that origin.
6. Verify the preview checklist below. After approval, run the same workflow on `main` with `production`. The workflow uses Vercel’s prebuilt deployment flow and passes `--prod` for production. [Vercel CLI deployment documentation](https://vercel.com/docs/cli/deploy)

## Local build and browser tests

```sh
node tool/build_paypr_web.mjs --guest-smoke
cd tool/web_test
npm ci
npx playwright install chrome msedge firefox webkit
npx playwright test
```

Set the two Supabase environment variables and omit `--guest-smoke` to build with cloud authentication. Serve `build/web` from the origin root over HTTPS or localhost. Browser storage and installed apps are scoped to the hostname, so use one stable origin per environment during offline testing.

The release build uses the pinned Drift worker and SQLite WebAssembly assets from Drift 2.35.3. The existing Flutter toolchain still uses the Drift 2.34.0 Dart runtime and generator. The worker contains the IndexedDB transaction durability fix. Keep the browser tests passing when updating the runtime or worker. [Drift web storage documentation](https://drift.simonbinder.eu/platforms/web/)

## Preview checklist

- Complete signup and email-code verification, sign in, request a password recovery code, and sign in with the new password. Check logout and account switching with two browser tabs open. Exercise the existing RLS policies with two test accounts and separate workspaces before opening production access.
- Add transactions and a receipt as a guest. Reload offline, then transfer the guest workspace to an approved test account. Verify CSV, PDF, and JSON downloads. Repeat browser install and offline reload on Safari and a mobile browser.
- In two browser tabs and a mobile test device, edit the same test workspace, then reconnect and sync. Check recurring runs, conflict handling, balances, and account/workspace deletion using disposable test records.
- Deploy a second preview version and verify the update prompt. Close all Paypr tabs and installed windows before reopening. The service worker stores hashed release files only. Browser data stays in the account-specific database and the app uses the existing Supabase session storage.

Browser storage can be cleared by the user or evicted by the browser. Existing unsynced or guest-only data on a different origin does not move with a deployment URL. Private browsing and browser modes without safe persistent Drift storage cannot open a local workspace. Web receipt attachments use file selection, and receipts already synced by another device require online access. Native widget features stay on supported mobile devices.
