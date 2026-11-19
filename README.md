# Convex Dart

Flutter/Dart packages for using [Convex](https://convex.dev) from Flutter apps.

## Workspace

This repository contains:

- [convex_dart](./convex_dart/) - Flutter runtime package
- [convex_dart_cli](./convex_dart_cli/) - code generator for Convex function specs
- [example](./example/readme.md) - working Flutter example and integration tests

## Development Setup

Use [Flutter 3.50.0](https://docs.flutter.dev/install/archive), which includes Dart 3.14.0. The repository pins Flutter in [`.fvmrc`](./.fvmrc), and CI uses the same version.

Native builds require Android API 24 or later, iOS 15 or later, or macOS 12 or later. Android builds use Java 17.

If you use [FVM](https://fvm.app/), run `fvm install` and prefix Flutter and Dart commands with `fvm`. Otherwise, select Flutter 3.50.0 in your local SDK installation.

From the repository root, resolve dependencies for the entire Dart workspace:

```bash
flutter --version
flutter pub get
flutter analyze --no-fatal-infos --no-fatal-warnings
```

The platform integration tests use the Convex backend. See the [example setup and test instructions](./example/readme.md) before running them. CI runs them on Linux, macOS, Windows, Android, and iOS with the `CONVEX_DEPLOY_KEY` repository secret.

Workspace analysis, offline serialization and generator tests, and the web release build also run in CI without a deploy key. The root `pubspec.lock` records the tested dependency versions for the workspace.

Run the offline checks from each package directory:

```bash
# convex_dart_cli/
dart test
# example/
flutter test test/serialization_test.dart
# convex_dart/cargokit/build_tool/
dart test
```

## Contributing

We await your contributions. If you have any issues, post one, and if you have any code changes, open a PR.
