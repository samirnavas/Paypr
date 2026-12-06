import 'dart:js_interop';

import 'package:web/web.dart' as web;

Future<T> withBrowserLock<T>(String name, Future<T> Function() action) async {
  late T result;
  Object? failure;
  StackTrace? stack;
  Future<JSAny?> run() async {
    try {
      result = await action();
    } catch (error, trace) {
      failure = error;
      stack = trace;
    }
    return null;
  }

  await web.window.navigator.locks
      .request('paypr:$name', ((web.Lock? _) => run().toJS).toJS)
      .toDart;
  if (failure != null) Error.throwWithStackTrace(failure!, stack!);
  return result;
}

void Function() watchBrowserPreference(String key, void Function() onChange) {
  final callback = ((web.StorageEvent event) {
    if (event.key == 'flutter.$key' || event.key == null) onChange();
  }).toJS;
  web.window.addEventListener('storage', callback);
  return () => web.window.removeEventListener('storage', callback);
}
