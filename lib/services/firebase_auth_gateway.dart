import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/carps_models.dart';
import '../repositories/firebase_carps_repository.dart';

class FirebaseAuthGateway {
  FirebaseAuthGateway({
    required this.auth,
    required this.repository,
    this.preferences,
  });

  final FirebaseAuth auth;
  final FirebaseCarpsRepository repository;

  /// Remembers "Keep me logged in" on Android/iOS, where Firebase always
  /// keeps the session on the device.
  final SharedPreferences? preferences;

  static const signOutOnLaunchKey = 'carps.sign_out_on_launch';

  Future<UserProfile> signInWithEmail(
    String email,
    String password, {
    bool keepSignedIn = true,
  }) async {
    await _setPersistence(keepSignedIn);
    final credential = await auth.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
    return _finishSignIn(credential.user!);
  }

  Future<UserProfile> signUpWithEmail(
    String email,
    String password, {
    bool keepSignedIn = true,
  }) async {
    if (!CarpsValidation.isValidEmail(email)) {
      throw const RuleViolation('Enter a valid email.');
    }
    if (password.length < 8) {
      throw const RuleViolation('Use at least 8 characters for your password.');
    }
    await _setPersistence(keepSignedIn);
    final credential = await auth.createUserWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
    return _finishSignIn(credential.user!);
  }

  Future<UserProfile> signInWithGoogle({bool keepSignedIn = true}) async {
    await _setPersistence(keepSignedIn);
    final provider = GoogleAuthProvider();
    final credential = kIsWeb
        ? await auth.signInWithPopup(provider)
        : await auth.signInWithProvider(provider);
    final user = credential.user;
    if (user == null) {
      throw const RuleViolation('Google sign-in did not return an account.');
    }
    return _finishSignIn(user);
  }

  Future<void> sendPasswordResetEmail(String email) async {
    if (!CarpsValidation.isValidEmail(email)) {
      throw const RuleViolation('Enter a valid email address.');
    }
    await auth.sendPasswordResetEmail(email: email.trim());
  }

  /// Always signs out, even offline. Waits briefly for unsaved changes, then
  /// throws a [StateError] (after signing out) if some may not have reached
  /// the server.
  Future<void> signOut() async {
    StateError? writeError;
    try {
      await repository.flushPendingWrites(
        timeout: const Duration(seconds: 5),
      );
    } on StateError catch (error) {
      writeError = error;
    }
    await auth.signOut();
    repository.clear();
    if (writeError != null) {
      throw StateError(
        'You are signed out, but some recent changes may not have been '
        'saved. ${writeError.message}',
      );
    }
  }

  Future<void> _setPersistence(bool keepSignedIn) async {
    if (kIsWeb) {
      await auth.setPersistence(
        keepSignedIn ? Persistence.LOCAL : Persistence.SESSION,
      );
      return;
    }
    // Mobile keeps the Firebase session regardless; remember the choice and
    // honour it on the next launch.
    await preferences?.setBool(signOutOnLaunchKey, !keepSignedIn);
  }

  /// Reopens the saved session on launch ("stay logged in").
  ///
  /// Never throws: if the account cannot be loaded (offline, rules, a broken
  /// profile) the app starts on Login instead of hanging on the launch
  /// screen. The Firebase session is kept so the next launch can retry.
  Future<UserProfile?> restoreSession() async {
    try {
      final user = await auth.authStateChanges().first;
      if (user == null) return null;
      if (!kIsWeb && (preferences?.getBool(signOutOnLaunchKey) ?? false)) {
        await auth.signOut();
        await preferences?.remove(signOutOnLaunchKey);
        return null;
      }
      await _loadAccount(user);
      return await _loadOrCreateProfile(user);
    } catch (error, stackTrace) {
      debugPrint('Could not restore the saved session: $error\n$stackTrace');
      repository.clear();
      return null;
    }
  }

  /// Loads the account after Firebase has accepted the credentials. If that
  /// fails, signs out again so the person is not left half signed in (an
  /// account Firebase remembers but the app cannot open).
  Future<UserProfile> _finishSignIn(User user) async {
    try {
      await _loadAccount(user);
      return await _loadOrCreateProfile(user);
    } catch (_) {
      await auth.signOut();
      repository.clear();
      rethrow;
    }
  }

  Future<void> _loadAccount(User user) =>
      repository.load(userId: user.uid, email: user.email ?? '');

  Future<UserProfile> _loadOrCreateProfile(User user) async {
    final existing = repository.user(user.uid);
    if (existing != null) return existing;

    final email = user.email;
    if (email == null || email.isEmpty) {
      throw const RuleViolation(
        'This Firebase account does not have an email address.',
      );
    }
    final usernameBase = email
        .split('@')
        .first
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_]'), '');
    final usernamePrefix = usernameBase.isEmpty ? 'member' : usernameBase;
    final username =
        '${usernamePrefix.substring(0, usernamePrefix.length > 13 ? 13 : usernamePrefix.length)}_'
        '${user.uid.substring(0, user.uid.length > 6 ? 6 : user.uid.length).toLowerCase()}';
    final profile = UserProfile(
      id: user.uid,
      displayName: user.displayName ?? '',
      username: username,
      email: email,
      avatarAsset: user.photoURL,
    );
    repository.saveUser(profile);
    await repository.flushPendingWrites(timeout: const Duration(seconds: 20));
    return profile;
  }
}

String firebaseAuthErrorMessage(FirebaseAuthException error) {
  return switch (error.code) {
    'email-already-in-use' => 'An account with this email already exists.',
    'invalid-email' => 'Enter a valid email address.',
    'invalid-credential' || 'wrong-password' || 'user-not-found' => 'Email or password is incorrect. If you created this account with Google, choose Continue with Google.',
    'weak-password' => 'Use at least 8 characters for your password.',
    'network-request-failed' =>
      'We could not reach Firebase. Check your connection and try again.',
    _ => error.message ?? 'Authentication failed. Please try again.',
  };
}
