import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  group('ignoringOverflowErrors', () {
    List<FlutterErrorDetails> passedOn(Object exception) {
      final received = <FlutterErrorDetails>[];
      ignoringOverflowErrors(received.add)(
        FlutterErrorDetails(exception: exception),
      );
      return received;
    }

    test('drops overflows and missing assets', () {
      expect(
        passedOn(FlutterError('A RenderFlex overflowed by 3.0 pixels.')),
        isEmpty,
      );
      expect(passedOn(FlutterError('Unable to load asset: "a.png".')), isEmpty);
    });

    test('passes on other errors', () {
      expect(passedOn(FlutterError('Something else')), hasLength(1));
      expect(passedOn(StateError('No element')), hasLength(1));
    });

    testWidgets('a build error still reaches the test', (tester) async {
      final originalOnError = FlutterError.onError;
      FlutterError.onError = ignoringOverflowErrors(originalOnError);
      await tester.pumpWidget(Builder(builder: (_) => throw StateError('boom')));
      FlutterError.onError = originalOnError;

      expect(tester.takeException(), isStateError);
    });
  });
}
