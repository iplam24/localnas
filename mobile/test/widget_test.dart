import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/main.dart';

void main() {
  testWidgets('UpAnhApp renders', (WidgetTester tester) async {
    await tester.pumpWidget(const UpAnhApp());
    expect(find.byType(UpAnhApp), findsOneWidget);
  });
}
