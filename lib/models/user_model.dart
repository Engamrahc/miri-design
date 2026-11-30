import 'package:cloud_firestore/cloud_firestore.dart';

// -----------------------------------------------------------------------------
// Enums & Extensions
// -----------------------------------------------------------------------------

enum Chronotype {
  definitelyMorning,
  moderatelyMorning,
  intermediate,
  moderatelyEvening,
  definitelyEvening,
}

extension ChronotypeExtension on Chronotype {
  String get label {
    switch (this) {
      case Chronotype.definitelyMorning:
        return 'Early Riser';
      case Chronotype.moderatelyMorning:
        return 'Morning Inclined';
      case Chronotype.intermediate:
        return 'Balanced';
      case Chronotype.moderatelyEvening:
        return 'Evening Inclined';
      case Chronotype.definitelyEvening:
        return 'Night Owl';
    }
  }

  (int, int) get goldHourWindow {
    switch (this) {
      case Chronotype.definitelyMorning:
        return (5, 9);
      case Chronotype.moderatelyMorning:
        return (7, 10);
      case Chronotype.intermediate:
        return (9, 12);
      case Chronotype.moderatelyEvening:
        return (18, 21);
      case Chronotype.definitelyEvening:
        return (20, 23);
    }
  }

  String get goldHourLabel {
    final (start, end) = goldHourWindow;
    return '${_formatHour(start)} \u2013 ${_formatHour(end)}';
  }

  static String _formatHour(int hour) {
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour % 12 == 0 ? 12 : hour % 12;
    return '$displayHour:00 $period';
  }
}

enum PrimaryFocus { deepWork, creative, learning, physical, relational }

// -----------------------------------------------------------------------------
// AuditResults
// -----------------------------------------------------------------------------

class AuditResults {
  const AuditResults({
    required this.q1MorningPreference,
    required this.q2EveningAlertness,
    required this.q3DeepWorkCapacity,
    required this.q4DistractionResilience,
    required this.q5PhoneCheckFrequency,
    required this.q6RecoveryQuality,
    required this.q7PhysicalConsistency,
    required this.q8PrimaryFocus,
    required this.q9SocialMediaIntentionality,
    required this.q10GoalClarity,
    required this.completedAt,
  });

  final int q1MorningPreference;
  final int q2EveningAlertness;
  final int q3DeepWorkCapacity;
  final int q4DistractionResilience;
  final int q5PhoneCheckFrequency;
  final int q6RecoveryQuality;
  final int q7PhysicalConsistency;
  final PrimaryFocus q8PrimaryFocus;
  final int q9SocialMediaIntentionality;
  final int q10GoalClarity;
  final DateTime completedAt;

  Chronotype get chronotype {
    final morningScore = q1MorningPreference;
    final eveningScore = 6 - q2EveningAlertness;
    final composite = morningScore - eveningScore;

    if (composite >= 3) return Chronotype.definitelyMorning;
    if (composite >= 1) return Chronotype.moderatelyMorning;
    if (composite >= -1) return Chronotype.intermediate;
    if (composite >= -3) return Chronotype.moderatelyEvening;
    return Chronotype.definitelyEvening;
  }

  Map<String, dynamic> toMap() => {
    'q1MorningPreference': q1MorningPreference,
    'q2EveningAlertness': q2EveningAlertness,
    'q3DeepWorkCapacity': q3DeepWorkCapacity,
    'q4DistractionResilience': q4DistractionResilience,
    'q5PhoneCheckFrequency': q5PhoneCheckFrequency,
    'q6RecoveryQuality': q6RecoveryQuality,
    'q7PhysicalConsistency': q7PhysicalConsistency,
    'q8PrimaryFocus': q8PrimaryFocus.name,
    'q9SocialMediaIntentionality': q9SocialMediaIntentionality,
    'q10GoalClarity': q10GoalClarity,
    'completedAt': Timestamp.fromDate(completedAt),
  };

  factory AuditResults.fromMap(Map<String, dynamic> map) => AuditResults(
    q1MorningPreference: map['q1MorningPreference'] ?? 3,
    q2EveningAlertness: map['q2EveningAlertness'] ?? 3,
    q3DeepWorkCapacity: map['q3DeepWorkCapacity'] ?? 3,
    q4DistractionResilience: map['q4DistractionResilience'] ?? 3,
    q5PhoneCheckFrequency: map['q5PhoneCheckFrequency'] ?? 3,
    q6RecoveryQuality: map['q6RecoveryQuality'] ?? 3,
    q7PhysicalConsistency: map['q7PhysicalConsistency'] ?? 3,
    q8PrimaryFocus: PrimaryFocus.values.firstWhere(
      (e) => e.name == map['q8PrimaryFocus'],
      orElse: () => PrimaryFocus.deepWork,
    ),
    q9SocialMediaIntentionality: map['q9SocialMediaIntentionality'] ?? 3,
    q10GoalClarity: map['q10GoalClarity'] ?? 3,
    completedAt: (map['completedAt'] as Timestamp).toDate(),
  );
}

// -----------------------------------------------------------------------------
// UserModel - Updated with missing fields for UserRepository
// -----------------------------------------------------------------------------

class UserModel {
  const UserModel({
    required this.uid,
    required this.displayName,
    required this.createdAt,
    this.email,
    this.avatarUrl,
    this.auditResults,
    this.onboardingCompleted = false,
    this.preferenceNotificationsEnabled = true,
    this.preferenceDataCollection = true,
    this.timezone,
    this.lastActiveAt,
  });

  final String uid;
  final String displayName;
  final String? email;
  final String? avatarUrl;
  final DateTime createdAt;
  final AuditResults? auditResults;
  final bool onboardingCompleted;
  final bool preferenceNotificationsEnabled;
  final bool preferenceDataCollection;
  final String? timezone;
  final DateTime? lastActiveAt;

  bool get hasCompletedAudit => auditResults != null;
  Chronotype? get chronotype => auditResults?.chronotype;
  (int, int)? get goldHourWindow => auditResults?.chronotype.goldHourWindow;

  Map<String, dynamic> toMap() => {
    'uid': uid,
    'displayName': displayName,
    'email': email,
    'avatarUrl': avatarUrl,
    'createdAt': Timestamp.fromDate(createdAt),
    'auditResults': auditResults?.toMap(),
    'onboardingCompleted': onboardingCompleted,
    'preferenceNotificationsEnabled': preferenceNotificationsEnabled,
    'preferenceDataCollection': preferenceDataCollection,
    'timezone': timezone,
    'lastActiveAt': lastActiveAt != null
        ? Timestamp.fromDate(lastActiveAt!)
        : null,
  };

  factory UserModel.fromMap(Map<String, dynamic> map) => UserModel(
    uid: map['uid'] as String,
    displayName: map['displayName'] as String? ?? 'Unnamed',
    email: map['email'] as String?,
    avatarUrl: map['avatarUrl'] as String?,
    createdAt: (map['createdAt'] as Timestamp).toDate(),
    auditResults: map['auditResults'] != null
        ? AuditResults.fromMap(Map<String, dynamic>.from(map['auditResults']))
        : null,
    onboardingCompleted: map['onboardingCompleted'] as bool? ?? false,
    preferenceNotificationsEnabled:
        map['preferenceNotificationsEnabled'] as bool? ?? true,
    preferenceDataCollection: map['preferenceDataCollection'] as bool? ?? true,
    timezone: map['timezone'] as String?,
    lastActiveAt: map['lastActiveAt'] != null
        ? (map['lastActiveAt'] as Timestamp).toDate()
        : null,
  );

  //  Added this to fix the UserRepository error
  factory UserModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return UserModel.fromMap({...data, 'uid': doc.id});
  }

  UserModel copyWith({
    String? displayName,
    String? email,
    String? avatarUrl,
    AuditResults? auditResults,
    bool? onboardingCompleted,
    bool? preferenceNotificationsEnabled,
    bool? preferenceDataCollection,
    String? timezone,
    DateTime? lastActiveAt,
  }) => UserModel(
    uid: uid,
    displayName: displayName ?? this.displayName,
    email: email ?? this.email,
    avatarUrl: avatarUrl ?? this.avatarUrl,
    createdAt: createdAt,
    auditResults: auditResults ?? this.auditResults,
    onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
    preferenceNotificationsEnabled:
        preferenceNotificationsEnabled ?? this.preferenceNotificationsEnabled,
    preferenceDataCollection:
        preferenceDataCollection ?? this.preferenceDataCollection,
    timezone: timezone ?? this.timezone,
    lastActiveAt: lastActiveAt ?? this.lastActiveAt,
  );
}
