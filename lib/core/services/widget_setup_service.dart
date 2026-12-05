import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WidgetSetupService {
  static const _channel = MethodChannel('com.paypr.app/widget_setup');

  static bool get isAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<bool?> isInstalled() => _invoke<bool>('isInstalled');

  // A true result means that the launcher accepted the request.
  static Future<bool> requestPin() async =>
      await _invoke<bool>('requestPin') ?? false;

  static Future<bool> showIosInstructions({required bool dark}) async =>
      await _invoke<bool>('showInstructions', {'dark': dark}) ?? false;

  static Future<Uint8List?> preview({
    required bool expense,
    required bool dark,
    required String currency,
  }) => _invoke<Uint8List>('preview', {
    'expense': expense,
    'dark': dark,
    'currency': currency,
  });

  static Future<T?> _invoke<T>(
    String method, [
    Map<String, Object>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Widget setup ($method): ${error.code}');
      return null;
    }
  }
}
