import 'package:Uptime/home_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(WidgetTester tester, HomeWidget homeWidget) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: HomeWidgetSection(homeWidget: homeWidget))));
    await tester.pump();
  }

  final row = find.text('Home screen widget');

  testWidgets('asks the launcher to add the widget', (tester) async {
    var added = 0;
    await show(
        tester,
        HomeWidget(
            supported: true, canAdd: () async => true, add: () async => added++));
    await tester.tap(row);
    expect(added, 1);
  });

  testWidgets('is absent where the launcher cannot, or not on Android',
      (tester) async {
    await show(tester, HomeWidget(supported: true, canAdd: () async => false));
    expect(row, findsNothing);
    expect(find.byType(Divider), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await show(tester, HomeWidget(supported: false, canAdd: () async => true));
    expect(row, findsNothing);
  });

  testWidgets('failures are only logged', (tester) async {
    await show(tester,
        HomeWidget(supported: true, canAdd: () => throw Exception('no')));
    expect(row, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await show(
        tester,
        HomeWidget(
            supported: true,
            canAdd: () async => true,
            add: () => throw Exception('no')));
    await tester.tap(row);
    expect(tester.takeException(), isNull);
  });
}
