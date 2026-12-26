/// A contractor who got a homeowner's quote request, as the homeowner sees
/// them. Comes from the lead server and holds no contact details.
class LeadContractor {
  const LeadContractor({
    required this.id,
    required this.name,
    this.registration = '',
    this.registrationCheckedOn = '',
    this.insuranceValidUntil = '',
    this.rating,
    this.reviewCount = 0,
    this.googleRating,
    this.googleReviewCount = 0,
    this.myStars,
    this.myComment = '',
  });

  final String id;
  final String name;

  /// State registration number, and the day First Sign looked it up.
  final String registration;
  final String registrationCheckedOn;
  final String insuranceValidUntil;

  /// Average from First Sign homeowners. Null before the first review.
  final double? rating;
  final int reviewCount;

  /// Live from Google. Never saved: Google doesn't allow keeping it.
  final double? googleRating;
  final int googleReviewCount;

  /// This homeowner's own review, once sent.
  final int? myStars;
  final String myComment;

  LeadContractor reviewed(int stars, String comment) => LeadContractor(
    id: id,
    name: name,
    registration: registration,
    registrationCheckedOn: registrationCheckedOn,
    insuranceValidUntil: insuranceValidUntil,
    rating: rating,
    reviewCount: reviewCount,
    googleRating: googleRating,
    googleReviewCount: googleReviewCount,
    myStars: stars,
    myComment: comment,
  );

  /// Reads the server's answer, or a copy saved by [toJson].
  static List<LeadContractor> listFrom(Object? json) => [
    if (json is List)
      for (final c in json)
        if (c is Map && c['id'] is String && c['name'] is String) _from(c),
  ];

  static LeadContractor _from(Map<dynamic, dynamic> c) {
    String text(String key) => c[key] is String ? c[key] as String : '';
    int count(Object? v) => v is num ? v.toInt() : 0;
    final google = c['google'];
    return LeadContractor(
      id: c['id'] as String,
      name: c['name'] as String,
      registration: text('registration'),
      registrationCheckedOn: text('registration_checked_on'),
      insuranceValidUntil: text('insurance_valid_until'),
      rating: c['rating'] is num ? (c['rating'] as num).toDouble() : null,
      reviewCount: count(c['review_count']),
      googleRating: google is Map && google['rating'] is num
          ? (google['rating'] as num).toDouble()
          : null,
      googleReviewCount: google is Map ? count(google['review_count']) : 0,
      myStars: c['my_stars'] is num ? (c['my_stars'] as num).toInt() : null,
      myComment: text('my_comment'),
    );
  }

  /// For this device only. Leaves Google's rating out on purpose.
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'registration': registration,
    'registration_checked_on': registrationCheckedOn,
    'insurance_valid_until': insuranceValidUntil,
    if (rating != null) 'rating': rating,
    'review_count': reviewCount,
    if (myStars != null) 'my_stars': myStars,
    if (myComment.isNotEmpty) 'my_comment': myComment,
  };
}
