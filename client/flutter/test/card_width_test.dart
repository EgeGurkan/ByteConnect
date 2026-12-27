import 'dart:math' show max;

import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('few cards keep their size while the window is resized', () {
    // From three columns on, two cards do not fill the row.
    final sizes = {
      for (var room = 624.0; room < 3000; room += 7) cardWidth(room, 12, 2)
    };
    expect(sizes, {220});
  });

  test('cards never leave the row, and a full one has no gap', () {
    for (var room = 150.0; room < 3000; room += 13) {
      for (var count = 1; count < 15; count++) {
        final w = cardWidth(room, 12, count);
        final columns = max(1, ((room + 12) / 212).floor());
        final rest = room - columns * (w + 12) + 12;
        if (count >= columns) {
          expect(rest, lessThan(columns + 1.0), reason: '$room $count');
        } else {
          expect(count * (w + 12) - 12, lessThanOrEqualTo(room));
        }
      }
    }
  });
}
