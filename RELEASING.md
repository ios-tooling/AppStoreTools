# Release policy

Install the SwiftPM product `AppStoreTools` from the repository URL and an immutable `MAJOR.MINOR.PATCH` tag. The tag and matching changelog entry define the package version.

- **Patch** releases fix defects without breaking public API or changing the supported toolchain or platforms.
- **Minor** releases add backward-compatible functionality, including additive generated endpoints and deprecations.
- **Major** releases contain source or behavior breaks, including renamed or removed generated methods, new required arguments, changes that break exhaustive switches and increases to minimum OS or Swift versions.

These compatibility commitments cover the library, including generated public Swift declarations. StoreDesk, generator internals and testing scripts are development tools. Apple can change server behavior independently of the SDK. Keep deprecated routes available where feasible and document server-side removals.

## Monitor Apple changes

[Apple specification](https://github.com/ios-tooling/AppStoreTools/actions/workflows/specification.yml) checks the current archive on Mondays at 12:23 UTC, on main pushes, on pull requests and on manual dispatch. Failures surface in Actions. The check does not modify the repository, publish code or use Apple credentials.

```sh
curl -fsSL https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip -o /tmp/apple.zip
python3 -B Scripts/audit.py /tmp/apple.zip
```

The audit verifies the complete extracted file hash and reports differences by operation and schema, including same-version edits. The operation hash covers the operation and path parameters. Referenced schemas have separate hashes. The full hash also catches formatting or metadata changes. Network errors and incompatible input fail the check independently of a detected change.

1. Inspect the inventory diff, including unbound routes and deprecated operations. Review new endpoint families against the generator selection rules.
2. Extract `openapi.oas.json` from the archive. Review new enum values, request requirements, relationships, media types and status codes. Adjust the generator, then run `python3 Scripts/purchases.py /tmp/openapi.oas.json`.
3. Review the generated source, tests and operation indexes. Update examples and docs for any changes. Only after review, run `python3 -B Scripts/audit.py /tmp/apple.zip --update` and inspect the API directory diff. Run the normal audit again. It regenerates into a temporary directory and checks for byte-for-byte agreement.

## Publish a version

1. Compare the public symbol graph and documented behavior with the last stable tag. Choose a version using the policy above. Update the changelog, installation snippet and release notes.
2. Run the specification check, `swift test`, `swift test -c release`, `Scripts/test-apple.sh` and `Scripts/documentation.sh`. Confirm both StoreDesk builds in CI. Live checks require separate credentials and explicit opt-in.
3. On a clean, reviewed main commit, confirm the exact SHA passed both workflows and the proposed tag does not exist. Create a new annotated version tag at that SHA. Push only the new tag. Never move an existing version.
4. Publish the GitHub release for that tag. The Attach release documentation workflow builds the tagged catalog and uploads the DocC ZIP without overwriting existing files. If necessary, run the workflow manually on main with the stable release tag. Verify the published page, downloadable archive and SwiftPM resolution from a clean consumer package.
