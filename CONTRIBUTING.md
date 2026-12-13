# Contributing

Issues and pull requests are welcome.

1. `flutter pub get`
2. Make your change with a test (`test/`).
3. Before you push: `dart format .`, `flutter analyze` (no issues), `flutter test`.

Keep the package lean: no new runtime dependency without a strong reason, and nothing that identifies or
fingerprints users. The wire format follows the adnek collector (`POST /api/event`, protocol v1); changes to it
start in the main adnek repository.

By contributing you agree that your contribution is licensed under the MIT licence of this repository.
