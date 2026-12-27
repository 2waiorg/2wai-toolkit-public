// Built without --dart-define=AVATAR_ID, the app shows how to set it
// instead of minting an avatar the developer's key can't reach.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hello_avatar/main.dart';

void main() {
  testWidgets('no AVATAR_ID: explains the dart-define and the catalog',
      (tester) async {
    await tester.pumpWidget(const HelloAvatarApp());
    final text =
        tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(text, contains('AVATAR_ID is not set'));
    expect(text, contains('--dart-define=AVATAR_ID=gen-'));
    expect(text, contains('GET /v1/avatars/{owner}/{name}'));
    expect(text, contains('ALLOWED_AVATAR_IDS'));
  });
}
