import 'package:Uptime/rating.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 1, 20, 9);
  int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;

  Future<int> asks(Map<String, Object?> switches,
      {bool supported = true, bool Function()? isGoodMoment}) async {
    var asked = 0;
    await Rating(
      supported: supported,
      load: () async => switches,
      ask: () async => asked++,
      clock: () => now,
    ).maybeAsk(isGoodMoment: isGoodMoment ?? () => true);
    return asked;
  }

  final due = {'count': 10, 'firstMs': ago(const Duration(days: 3))};

  test('asks after 10 switches over 3 days', () async {
    expect(await asks(due), 1);
  });

  test('not before either', () async {
    expect(await asks({...due, 'count': 9}), 0);
    expect(
        await asks(
            {...due, 'firstMs': ago(const Duration(days: 2, hours: 23))}),
        0);
    expect(await asks({'count': 0, 'firstMs': null, 'askedMs': null}), 0);
    expect(await asks({}), 0);
  });

  test('asks again only after 90 days', () async {
    expect(
        await asks({...due, 'askedMs': ago(const Duration(days: 89))}), 0);
    expect(
        await asks({...due, 'askedMs': ago(const Duration(days: 90))}), 1);
  });

  test('never outside the Play build, which tests are not', () async {
    expect(await asks(due, supported: false), 0);
    expect(Rating().supported, isFalse);
  });

  test('not at a bad moment, also when it turns bad while looking', () async {
    expect(await asks(due, isGoodMoment: () => false), 0);
    var looks = 0;
    expect(await asks(due, isGoodMoment: () => looks++ == 0), 0);
    expect(looks, 2);
  });

  test('failures are swallowed', () async {
    final rating = Rating(
      supported: true,
      load: () async => throw StateError('no'),
      openListing: () async => throw StateError('no'),
    );
    await rating.maybeAsk(isGoodMoment: () => true);
    await rating.openListing();
  });
}
