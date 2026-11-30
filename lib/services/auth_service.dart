import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../models/schedule_model.dart';
import '../models/user_model.dart';
import '../repositories/user_repository.dart';

/// AuthService - Firebase Authentication manager.
class AuthService extends ChangeNotifier {
  AuthService({FirebaseAuth? auth, required UserRepository userRepository})
    : _auth = auth ?? FirebaseAuth.instance,
      _repo = userRepository;

  final FirebaseAuth _auth;
  final UserRepository _repo;

  User? get currentUser => _auth.currentUser;
  bool get isSignedIn => currentUser != null;

  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // ==========================================================================
  // Sign-up
  // ==========================================================================

  Future<AuthResult> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );

      await credential.user?.updateDisplayName(displayName.trim());

      final uid = credential.user!.uid;
      await _bootstrapNewUser(uid: uid, displayName: displayName.trim());

      notifyListeners();
      return AuthResult.success(credential.user!);
    } on FirebaseAuthException catch (e) {
      return AuthResult.failure(_mapFirebaseError(e));
    } catch (e) {
      return AuthResult.failure('An unexpected error occurred.');
    }
  }

  // ==========================================================================
  // Sign-in
  // ==========================================================================

  Future<AuthResult> signIn({
    required String email,
    required String password,
  }) async {
    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      notifyListeners();
      return AuthResult.success(credential.user!);
    } on FirebaseAuthException catch (e) {
      return AuthResult.failure(_mapFirebaseError(e));
    } catch (e) {
      return AuthResult.failure('An unexpected error occurred.');
    }
  }

  // ==========================================================================
  // Sign-out
  // ==========================================================================

  Future<void> signOut() async {
    await _auth.signOut();
    notifyListeners();
  }

  // ==========================================================================
  // Password reset
  // ==========================================================================

  Future<AuthResult> sendPasswordReset(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
      return AuthResult.success(null);
    } on FirebaseAuthException catch (e) {
      return AuthResult.failure(_mapFirebaseError(e));
    }
  }

  // ==========================================================================
  // Bootstrap helpers
  // ==========================================================================

  Future<void> _bootstrapNewUser({
    required String uid,
    required String displayName,
  }) async {
    final now = DateTime.now();

    // 1. Minimal UserModel using the actual constructor fields.
    final user = UserModel(uid: uid, displayName: displayName, createdAt: now);
    await _repo.saveUser(user);

    // 2. Blank DEFAULT TEMPLATE - prevents null-schedule crashes.
    //
    // C3 FIX - This was previously saved as a DATE DOC for signup day
    // (saveSchedule(uid, blankSchedule, now)). Because watchSchedule gives
    // date docs priority over the template, the blank doc shadowed whatever
    // schedule the user built in ScheduleTab for their entire first day.
    // Worse, ScheduleTab._persist would find the date doc as `existing`
    // (whose model ID deserializes as the date key) and re-save it as a
    // "template" with a date-key ID - the '2026-06-01' template artifact
    // seen in the field. Saving the blank schedule as the default template
    // keeps the never-null guarantee (getSchedule/watchSchedule fall through
    // to the template) without shadowing, and gives _persist a proper
    // UUID-keyed template to update in place.
    final blankTemplate = ScheduleModel(
      id: const Uuid().v4(),
      userId: uid,
      name: 'Daily Schedule',
      blocks: const [],
      isDefault: true,
      createdAt: now,
      updatedAt: now,
    );
    await _repo.saveTemplateSchedule(uid, blankTemplate);

    debugPrint('[AuthService] New user bootstrapped: $uid');
  }

  // ==========================================================================
  // Error mapping
  // ==========================================================================

  String _mapFirebaseError(FirebaseAuthException e) {
    switch (e.code) {
      case 'user-not-found':
        return 'No account found with that email.';
      case 'wrong-password':
        return 'Incorrect password. Please try again.';
      case 'email-already-in-use':
        return 'An account already exists for that email.';
      case 'weak-password':
        return 'Password must be at least 6 characters.';
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'user-disabled':
        return 'This account has been disabled.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait a moment and try again.';
      case 'network-request-failed':
        return 'Network error. Check your connection and try again.';
      default:
        return e.message ?? 'Authentication failed. Please try again.';
    }
  }
}

// --- Result type --------------------------------------------------------------

class AuthResult {
  const AuthResult._({this.user, this.error});

  factory AuthResult.success(User? user) => AuthResult._(user: user);
  factory AuthResult.failure(String error) => AuthResult._(error: error);

  final User? user;
  final String? error;

  bool get isSuccess => error == null;
  bool get isFailure => error != null;
}
