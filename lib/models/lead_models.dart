import 'analysis_models.dart';
import 'lead_contractor.dart';
import 'saved_report.dart';

/// Pipeline statuses for contractor leads.
abstract final class LeadStatus {
  static const newLead = 'New';
  static const contacted = 'Contacted';
  static const quoted = 'Quoted';
  static const won = 'Won';

  static const all = [newLead, contacted, quoted, won];
}

/// Preferred contact windows offered on the quote form.
abstract final class ContactWindows {
  static const all = [
    'Anytime',
    'Morning (8am–12pm)',
    'Afternoon (12pm–5pm)',
    'Evening (5pm–8pm)',
  ];
}

/// What the homeowner answered about the fire on the quote form.
class FireLeadAnswers {
  const FireLeadAnswers({
    required this.fireDate,
    required this.claimOpen,
    required this.adjusterAssigned,
    required this.occupied,
    this.ownerConfirmed = false,
    this.callConfirmed = false,
  });

  static const choices = ['Yes', 'No', 'Not sure'];

  /// yyyy-mm-dd.
  final String fireDate;
  final String claimOpen;
  final String adjusterAssigned;
  final String occupied;

  /// The homeowner ticked that they own the house.
  final bool ownerConfirmed;

  /// The homeowner ticked that a contractor may call them.
  final bool callConfirmed;

  /// A fire lead is only sent when both are confirmed.
  bool get canSend => ownerConfirmed && callConfirmed;

  /// Plain lines for emails and the lead screen.
  List<String> get lines => [
    'Date of the fire: $fireDate',
    'Insurance claim open: $claimOpen',
    'Adjuster assigned: $adjusterAssigned',
    'Anyone living there now: $occupied',
    'Confirmed they own the house: ${ownerConfirmed ? 'Yes' : 'No'}',
    'Agreed to a contractor call: ${callConfirmed ? 'Yes' : 'No'}',
  ];

  Map<String, dynamic> toJson() => {
    'fire_date': fireDate,
    'insurance_claim_open': claimOpen,
    'adjuster_assigned': adjusterAssigned,
    'occupied': occupied,
    'owner_confirmed': ownerConfirmed,
    'call_confirmed': callConfirmed,
  };

  static FireLeadAnswers? fromJson(Object? json) => json is! Map
      ? null
      : FireLeadAnswers(
          fireDate: json['fire_date'] as String? ?? '',
          claimOpen: json['insurance_claim_open'] as String? ?? '',
          adjusterAssigned: json['adjuster_assigned'] as String? ?? '',
          occupied: json['occupied'] as String? ?? '',
          ownerConfirmed: json['owner_confirmed'] == true,
          callConfirmed: json['call_confirmed'] == true,
        );
}

/// A homeowner quote request with an attached report snapshot + photos.
class QuoteLead {
  final String id;
  String name;
  String phone;
  String email;
  String address;
  String preferredContact;

  /// Notes the homeowner left on the form.
  String homeownerNotes;

  /// Private contractor notes.
  String contractorNotes;
  String status;
  final DateTime createdAt;
  final AnalysisReport reportSnapshot;

  /// Optional link back to homeowner saved report.
  final String? savedReportId;

  /// Compressed photos for contractor follow-up.
  final List<SavedPhoto> photos;

  /// Answers about the fire. Null on every other lead.
  final FireLeadAnswers? fireAnswers;

  /// Who got this request. Empty until the lead server says.
  final List<LeadContractor> contractors;

  /// Lets this homeowner rate [contractors]. Empty when they can't.
  final String reviewToken;

  /// Someone got this request and hasn't been rated yet.
  bool get canReview =>
      reviewToken.isNotEmpty && contractors.any((c) => c.myStars == null);

  /// Long enough after the request that the job may be done.
  bool reviewDue(DateTime now) =>
      canReview && now.difference(createdAt).inDays >= 7;

  QuoteLead({
    required this.id,
    required this.name,
    required this.phone,
    required this.email,
    required this.address,
    required this.preferredContact,
    required this.homeownerNotes,
    required this.contractorNotes,
    required this.status,
    required this.createdAt,
    required this.reportSnapshot,
    this.savedReportId,
    this.photos = const [],
    this.fireAnswers,
    this.contractors = const [],
    this.reviewToken = '',
  });

  factory QuoteLead.fromReport({
    required String name,
    required String phone,
    required String email,
    required String address,
    required String preferredContact,
    required String homeownerNotes,
    required AnalysisReport report,
    String? savedReportId,
    List<SavedPhoto> photos = const [],
    FireLeadAnswers? fireAnswers,
  }) {
    final now = DateTime.now();
    return QuoteLead(
      id: 'lead_${now.millisecondsSinceEpoch}',
      name: name.trim(),
      phone: phone.trim(),
      email: email.trim(),
      address: address.trim(),
      preferredContact: preferredContact,
      homeownerNotes: homeownerNotes.trim(),
      contractorNotes: '',
      status: LeadStatus.newLead,
      createdAt: now,
      reportSnapshot: report,
      savedReportId: savedReportId,
      photos: photos,
      fireAnswers: fireAnswers,
    );
  }

  bool get isFireLead => reportSnapshot.isFireMode;

  int get photoCount =>
      photos.isNotEmpty ? photos.length : reportSnapshot.photoCount;
  int get overallScore => reportSnapshot.overallScore;
  String get estimatedRepairRange => reportSnapshot.estimatedRepairRange;
  int get findingsCount => reportSnapshot.issues.length;
  bool get hasPhotos => photos.isNotEmpty;

  String get relativeDateLabel {
    final now = DateTime.now();
    final diff = now.difference(createdAt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) {
      return diff.inHours == 1 ? '1 hour ago' : '${diff.inHours} hours ago';
    }
    if (diff.inDays == 1) return 'Yesterday';
    if (diff.inDays < 7) return '${diff.inDays} days ago';
    final m = createdAt.month.toString().padLeft(2, '0');
    final d = createdAt.day.toString().padLeft(2, '0');
    return '${createdAt.year}-$m-$d';
  }

  String get severitySummary {
    final h = reportSnapshot.highCount;
    final m = reportSnapshot.mediumCount;
    final l = reportSnapshot.lowCount;
    final parts = <String>[];
    if (h > 0) parts.add('$h high');
    if (m > 0) parts.add('$m medium');
    if (l > 0) parts.add('$l low');
    if (parts.isEmpty) return 'No findings';
    return parts.join(' · ');
  }

  factory QuoteLead.fromJson(Map<String, dynamic> json) {
    final rawPhotos = json['photos'] as List<dynamic>? ?? const [];
    return QuoteLead(
      id: json['id'] as String? ?? 'lead_unknown',
      name: json['name'] as String? ?? '',
      phone: json['phone'] as String? ?? '',
      email: json['email'] as String? ?? '',
      address: json['address'] as String? ?? '',
      preferredContact: json['preferredContact'] as String? ?? 'Anytime',
      homeownerNotes: json['homeownerNotes'] as String? ?? '',
      contractorNotes: json['contractorNotes'] as String? ?? '',
      status: json['status'] as String? ?? LeadStatus.newLead,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      reportSnapshot: AnalysisReport.fromJson(
        (json['reportSnapshot'] as Map<String, dynamic>?) ?? const {},
      ),
      savedReportId: json['savedReportId'] as String?,
      photos: rawPhotos
          .map((e) => SavedPhoto.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((p) => p.bytes.isNotEmpty)
          .toList(),
      fireAnswers: FireLeadAnswers.fromJson(json['fireAnswers']),
      contractors: LeadContractor.listFrom(json['contractors']),
      reviewToken: json['reviewToken'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'phone': phone,
    'email': email,
    'address': address,
    'preferredContact': preferredContact,
    'homeownerNotes': homeownerNotes,
    'contractorNotes': contractorNotes,
    'status': status,
    'createdAt': createdAt.toIso8601String(),
    'reportSnapshot': reportSnapshot.toJson(),
    'savedReportId': savedReportId,
    'photos': photos.map((p) => p.toJson()).toList(),
    if (fireAnswers != null) 'fireAnswers': fireAnswers!.toJson(),
    ...reviewJson,
  };

  /// The part of the saved lead that [contractors] and reviews need.
  Map<String, dynamic> get reviewJson => {
    if (contractors.isNotEmpty)
      'contractors': [for (final c in contractors) c.toJson()],
    if (reviewToken.isNotEmpty) 'reviewToken': reviewToken,
  };

  QuoteLead copyWith({
    String? name,
    String? phone,
    String? email,
    String? address,
    String? preferredContact,
    String? homeownerNotes,
    String? contractorNotes,
    String? status,
    List<SavedPhoto>? photos,
    FireLeadAnswers? fireAnswers,
    List<LeadContractor>? contractors,
    String? reviewToken,
  }) {
    return QuoteLead(
      id: id,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      address: address ?? this.address,
      preferredContact: preferredContact ?? this.preferredContact,
      homeownerNotes: homeownerNotes ?? this.homeownerNotes,
      contractorNotes: contractorNotes ?? this.contractorNotes,
      status: status ?? this.status,
      createdAt: createdAt,
      reportSnapshot: reportSnapshot,
      savedReportId: savedReportId,
      photos: photos ?? this.photos,
      fireAnswers: fireAnswers ?? this.fireAnswers,
      contractors: contractors ?? this.contractors,
      reviewToken: reviewToken ?? this.reviewToken,
    );
  }
}
