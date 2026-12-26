// Web: an invisible <div> under the child, above the player's iframe, so
// clicks on the child reach Flutter instead of the iframe. Copied from
// twai_home_shopping (app/lib/tap_through_web.dart).
import 'dart:js_interop';

import 'package:flutter/widgets.dart';

extension type _Style(JSObject _) implements JSObject {
  external set width(String value);
  external set height(String value);
}

extension type _Element(JSObject _) implements JSObject {
  external _Style get style;
}

Widget tapThrough(Widget child) => Stack(children: [
      Positioned.fill(
        child: HtmlElementView.fromTagName(
          tagName: 'div',
          isVisible: false,
          onElementCreated: (Object element) {
            final style = _Element(element as JSObject).style;
            style.width = '100%';
            style.height = '100%';
          },
        ),
      ),
      child,
    ]);
