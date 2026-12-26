// iOS, Android and tests: the app's lifecycle (background, dispose) ends
// sessions; there is no page to leave.

/// Calls [callback] when the page goes away. Returns a function that stops
/// listening.
void Function() onPageExit(void Function() callback) => () {};
