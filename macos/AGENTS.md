# macOS build rule

- In C sources, declare Darwin's rusage_info_v2 as `struct rusage_info_v2`, not as a bare typedef. Check all declarations when changing resource readers.
- For macOS source changes, run `swift test --package-path macos` from the repository root before committing. Report build or test failures.

