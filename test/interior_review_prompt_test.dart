import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/interior_review_prompt.dart';

void main() {
  group('InteriorReview findings list', () {
    test('has the planned interior titles', () {
      expect(InteriorReview.findingCatalog.keys, containsAll(<String>[
        'Active Leak / Dripping Water',
        'Sagging or Bulging Ceiling',
        'Ceiling Water Stain',
        'Possible Mold or Mildew',
        'Visible Plumbing Leak',
        'Water Near Outlets or Wiring',
        'Peeling / Flaking Interior Paint',
        'Damaged / Missing Plaster or Drywall',
        'Damaged Floor or Subfloor',
        'Broken / Damaged Window (Indoor View)',
        'Hole or Unsafe Floor',
      ]));
      expect(InteriorReview.findingCatalog, hasLength(21));
    });

    test('shares no title with the exterior list', () {
      final exterior = AiPhotoReviewService.findingCatalog.keys.toSet();
      expect(
        InteriorReview.findingCatalog.keys.toSet().intersection(exterior),
        isEmpty,
      );
    });

    test('safety and unpriced titles are real titles', () {
      final titles = InteriorReview.findingCatalog.keys.toSet();
      expect(titles, containsAll(InteriorReview.safetyTitles));
      expect(titles, containsAll(InteriorReview.unpricedTitles));
      expect(titles, contains(InteriorReview.limitedVisibilityTitle));
      expect(
        InteriorReview.unpricedTitles,
        containsAll(InteriorReview.safetyTitles),
      );
      expect(InteriorReview.safetyTitles, contains('Hole or Unsafe Floor'));
    });
  });

  group('InteriorReview prompt', () {
    final prompt = InteriorReview.systemPrompt;

    test('lists every title', () {
      for (final title in InteriorReview.findingCatalog.keys) {
        expect(prompt, contains('- $title:'), reason: title);
      }
    });

    test('names the unpriced titles and the no-interior answer', () {
      for (final title in InteriorReview.unpricedTitles) {
        expect(prompt, contains(title), reason: title);
      }
      expect(prompt, contains('shows_home_interior'));
    });

    test('treats a fallen ceiling as a safety finding and renovation as no damage', () {
      expect(prompt, contains('has partly fallen is Sagging or Bulging Ceiling'));
      expect(prompt, contains('opened on purpose for a renovation are not damage'));
    });

    test('asks for a finding for every damage it notes', () {
      expect(prompt, contains('make sure every damage you noted has a finding'));
    });

    test('does not let the model confirm mold or wetness from a photo', () {
      expect(prompt, contains('Never say mold is confirmed'));
      expect(prompt, contains('cannot show whether a surface is wet now'));
    });

    test('user instruction counts photos', () {
      expect(InteriorReview.userInstruction(1), contains('this photo'));
      expect(InteriorReview.userInstruction(3), contains('these 3 photos'));
    });
  });

  group('InteriorReview answer format', () {
    final schema = InteriorReview.responseSchema;
    final item =
        ((schema['properties'] as Map)['findings'] as Map)['items'] as Map;
    final props = item['properties'] as Map;

    test('title and cause enums match the lists', () {
      expect(
        (props['title'] as Map)['enum'],
        InteriorReview.findingCatalog.keys.toList(),
      );
      expect(
        (props['likely_cause'] as Map)['enum'],
        InteriorReview.likelyCauses,
      );
      expect(
        (props['severity'] as Map)['enum'],
        InteriorReview.severities,
      );
    });

    test('every required field is defined', () {
      for (final field in item['required'] as List) {
        expect(props.containsKey(field), isTrue, reason: '$field');
      }
      final top = schema['properties'] as Map;
      for (final field in schema['required'] as List) {
        expect(top.containsKey(field), isTrue, reason: '$field');
      }
    });

    test('uses the same finding fields as the exterior review', () {
      final exteriorItem =
          ((AiPhotoReviewService.responseSchema['properties']
                      as Map)['findings']
                  as Map)['items']
              as Map;
      final exteriorFields = (exteriorItem['properties'] as Map).keys.toSet();
      final interiorFields = props.keys.toSet();
      expect(interiorFields.difference(exteriorFields), {'likely_cause'});
      expect(exteriorFields.difference(interiorFields), isEmpty);
    });
  });
}
