# Live purchase smoke test

The test reads one page of an app’s in-app purchases with a limit of one and fetches the first product’s details when present. An empty catalog exercises only the list endpoint. It makes no writes.

## GitHub Actions

On a trusted repository, open **Settings → Secrets and variables → Actions → New repository secret**. Set `ASC_APP_ID` to the app’s numeric Apple ID. Choose one credential option.

- For a temporary test, set `ASC_TOKEN` to a fresh raw JWT without the Bearer prefix. Allow time for the build. The token needs access to both GET operations and takes precedence over any signing key.
- For native signing, remove `ASC_TOKEN`, set `ASC_KEY_ID` and paste the full multiline .p8 PEM into `ASC_PRIVATE_KEY`. Set `ASC_ISSUER_ID` for a team key. Omit it for an individual key. The test signs a two-minute scoped token for each GET.

Use the least privileged key with access to the app. Restrict who can modify workflow files and remove secrets after testing. Keep keys, tokens and API responses out of issues, logs and source control.

Select **Actions → Live App Store Connect reads → Run workflow** and choose `main`. Only manual runs on `main` can start the job. It builds before loading secrets and discards the temporary key file on exit. The workflow suppresses response details and fails if the selected test does not pass. For troubleshooting, run on a trusted Mac.

## Local Mac

Use Xcode 26 or newer. Build without credentials first. Supply the numeric `ASC_APP_ID` and either `ASC_TOKEN` or `ASC_KEY_ID` with `ASC_KEY_PATH` pointing to a protected .p8 file outside the checkout. Set `ASC_ISSUER_ID` only for team keys. Load secrets through your secret manager and unset unused variables.

```sh
swift build --build-tests --force-resolved-versions
# Load credentials now.
APPSTORETOOLS_LIVE=1 swift test --skip-build --force-resolved-versions --filter liveInAppPurchaseReads
```
