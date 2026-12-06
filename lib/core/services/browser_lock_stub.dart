Future<T> withBrowserLock<T>(String name, Future<T> Function() action) =>
    action();

void Function() watchBrowserPreference(String key, void Function() onChange) =>
    () {};
