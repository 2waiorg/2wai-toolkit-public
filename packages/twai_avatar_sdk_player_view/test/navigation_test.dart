import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk_player_view/src/navigation.dart';

const origin = 'https://player.2wai.ai';

void main() {
  test('the player origin is allowed', () {
    expect(playerNavigationAllowed('https://player.2wai.ai/?embed=partner', origin), isTrue);
    expect(playerNavigationAllowed('https://player.2wai.ai/assets/index.js', origin), isTrue);
  });

  test('other origins are refused', () {
    expect(playerNavigationAllowed('https://evil.example.com/', origin), isFalse);
    expect(playerNavigationAllowed('http://player.2wai.ai/', origin), isFalse);
    expect(playerNavigationAllowed('https://player.2wai.ai.evil.example.com/', origin), isFalse);
  });

  test('frames the player makes itself are allowed', () {
    expect(playerNavigationAllowed('about:blank', origin), isTrue);
    expect(playerNavigationAllowed('about:srcdoc', origin), isTrue);
    expect(playerNavigationAllowed('blob:https://player.2wai.ai/4f1c2b9e-0000-4000-8000-000000000000', origin), isTrue);
  });

  test('blob URLs from another origin and other about pages are refused', () {
    expect(playerNavigationAllowed('blob:https://evil.example.com/4f1c2b9e', origin), isFalse);
    expect(playerNavigationAllowed('about:config', origin), isFalse);
  });

  test('data, javascript and unknown schemes are refused', () {
    expect(playerNavigationAllowed('data:text/html,hi', origin), isFalse);
    expect(playerNavigationAllowed('javascript:alert(1)', origin), isFalse);
    expect(playerNavigationAllowed('itms-apps://apps.apple.com/', origin), isFalse);
  });

  test('malformed URLs are refused, never thrown on', () {
    expect(playerNavigationAllowed('http:no-host', origin), isFalse);
    expect(playerNavigationAllowed('https://', origin), isFalse);
    expect(playerNavigationAllowed('%%%', origin), isFalse);
    expect(playerNavigationAllowed('', origin), isFalse);
  });
}
