# 🐟 CARPS

### Find your people. Make the gathering happen.

CARPS is a community events app for discovering in-person gatherings, bringing
people together, and sharing the experiences that happen along the way.

> 🚧 **In development** — CARPS is built with Flutter. The web app is the
> primary delivery target; mobile workflows are also under development.

## ✨ What you can do

- 🔎 **Discover events** — browse and search gatherings by topic, location, and
  date.
- 🎉 **Host a gathering** — create events, manage guest lists, invite co-hosts,
  and share updates.
- 🎟️ **RSVP and check in** — request to join, manage registrations, and use
  guest passes with QR check-in.
- 📸 **Share the experience** — post about events, add comments and likes, and
  leave reviews.
- 👥 **Build community** — explore profiles, follow people, and see events and
  experiences connected to your community.

## 🧰 Built with

| Area | Technology |
| --- | --- |
| App | Flutter and Dart |
| Navigation | `go_router` |
| Authentication | Firebase Authentication |
| Data | Cloud Firestore |
| Testing | Flutter Test and Firebase Emulator Suite |

## 🚀 Get started

### Prerequisites

- Flutter SDK and Dart SDK compatible with the constraints in [`pubspec.yaml`](pubspec.yaml)
- Chrome for running the web app locally

Install dependencies:

```bash
flutter pub get
```

### Run with Firebase

The web app uses the Firebase project configured in
[`lib/firebase_options.dart`](lib/firebase_options.dart). Run:

```bash
flutter run -d chrome
```

Firebase Authentication must have the sign-in providers you intend to use
enabled, and Cloud Firestore must be set up for the project.

### Run the local demo

To try the app with seeded in-memory data, without signing in to Firebase:

```bash
flutter run -d chrome --dart-define=USE_MOCK_DATA=true
```

The app displays a **LOCAL DEMO** banner in this mode. Demo data is temporary
and resets when the app restarts.

### Run with local Firebase emulators

In one terminal, start the Authentication and Firestore emulators:

```bash
npx firebase-tools emulators:start --project carps-d19cf --only auth,firestore
```

In another terminal, launch the app:

```bash
flutter run -d chrome --dart-define=USE_FIREBASE_EMULATORS=true
```

The app connects to the local emulator ports: Authentication `9099` and
Firestore `8080`. Emulator accounts and data are separate from production.

## 🔔 Notifications and syncing

The in-app notification list listens for updates while the user is signed in.
Other Firestore data currently reloads on refresh rather than updating live.
The app does not send push notifications when it is in the background or
closed.

## 📱 Mobile development

The real mobile camera and QR check-in flow can be tried with the local demo:

```bash
flutter devices
flutter run -d <device-id> --dart-define=USE_MOCK_DATA=true
```

Native Firebase setup is required to run mobile builds against Firebase.
Register the Android app in Firebase with package name `com.group2.carps`, then
generate platform configuration with FlutterFire:

```bash
npm install -g firebase-tools
firebase login
dart pub global activate flutterfire_cli
flutterfire configure --project=carps-d19cf --platforms=android,web --android-package-name=com.group2.carps
```

For Android Google sign-in, add the app's signing SHA-1 and SHA-256
fingerprints in Firebase and download the updated `google-services.json` into
`android/app/`. iOS Firebase setup is not currently configured.

## 🧪 Checks

Run the app's formatting, analysis, test, and web build checks:

```bash
dart format .
flutter analyze
flutter test
flutter build web
```

Run Firestore Security Rules tests against the local emulator:

```bash
npx firebase-tools emulators:exec --project carps-d19cf --only firestore "npm test --prefix test/firestore_rules"
```

## 🏗️ How the app is organized

CARPS uses a layered, MVC-inspired architecture:

```text
Views → Controllers → Feature services → Repository → Firestore or mock data
```

The Firebase and mock repositories share the same contract, while feature
services hold the app's business rules. See the [architecture guide](ARCHITECTURE.md)
for details and the [refactoring guide](REFACTORING_GUIDE.md) for contribution
and validation practices.

## 🤝 Contributing

1. Create a focused branch from the latest `main`.
2. Keep changes scoped to one feature or fix.
3. Run the relevant checks before opening a pull request.
4. Review the diff and describe the user-facing impact.

Please review [`firestore.rules`](firestore.rules) carefully before proposing
or deploying security-rule changes.
