import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paypr/core/constants/colors.dart';
import 'package:paypr/core/theme/android_theme.dart';
import 'package:paypr/core/theme/app_color_theme.dart';
import 'package:paypr/core/theme/ios_theme.dart';
import 'package:paypr/core/widgets/adaptive_button.dart';

double contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  final (lighter, darker) = first > second ? (first, second) : (second, first);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('The official colors reach the platform themes without overrides', () {
    expect(
      [
        AppColorTheme.light.primary,
        AppColorTheme.light.onPrimary,
        AppColorTheme.light.primaryContainer,
        AppColorTheme.light.onPrimaryContainer,
        AppColorTheme.light.secondary,
        AppColorTheme.light.tertiary,
        AppColorTheme.light.surface,
        AppColorTheme.light.surfaceContainer,
        AppColorTheme.light.surfaceContainerHigh,
        AppColorTheme.light.onSurface,
        AppColorTheme.light.onSurfaceVariant,
        AppColorTheme.light.outline,
        AppColorTheme.light.outlineVariant,
      ],
      const [
        Color(0xFF006B60),
        Color(0xFFFFFFFF),
        Color(0xFFA0F2DF),
        Color(0xFF00201B),
        Color(0xFF4A635E),
        Color(0xFF53647B),
        Color(0xFFF7F9F8),
        Color(0xFFEBEFED),
        Color(0xFFE3E9E6),
        Color(0xFF191C1B),
        Color(0xFF404945),
        Color(0xFF707974),
        Color(0xFFC0C9C4),
      ],
    );
    expect(
      [
        AppColorTheme.dark.primary,
        AppColorTheme.dark.onPrimary,
        AppColorTheme.dark.primaryContainer,
        AppColorTheme.dark.onPrimaryContainer,
        AppColorTheme.dark.secondary,
        AppColorTheme.dark.tertiary,
        AppColorTheme.dark.surface,
        AppColorTheme.dark.surfaceContainer,
        AppColorTheme.dark.surfaceContainerHigh,
        AppColorTheme.dark.onSurface,
        AppColorTheme.dark.onSurfaceVariant,
        AppColorTheme.dark.outline,
        AppColorTheme.dark.outlineVariant,
      ],
      const [
        Color(0xFF80D5C4),
        Color(0xFF00382F),
        Color(0xFF005047),
        Color(0xFFA0F2DF),
        Color(0xFFB1CCC4),
        Color(0xFFBBC8E1),
        Color(0xFF101412),
        Color(0xFF1D2421),
        Color(0xFF282F2C),
        Color(0xFFE1E8E4),
        Color(0xFFBFC9C4),
        Color(0xFF89948E),
        Color(0xFF414A46),
      ],
    );
    expect(AndroidTheme.getLight().colorScheme, AppColorTheme.light);
    expect(AndroidTheme.getDark().colorScheme, AppColorTheme.dark);

    for (final (scheme, cupertino) in [
      (AppColorTheme.light, IosTheme.lightTheme),
      (AppColorTheme.dark, IosTheme.darkTheme),
    ]) {
      expect(cupertino.primaryColor, scheme.primary);
      expect(cupertino.primaryContrastingColor, scheme.onPrimary);
      expect(cupertino.scaffoldBackgroundColor, scheme.surface);
      expect(cupertino.textTheme.textStyle.color, scheme.onSurface);
    }
  });

  group('Android device palette probe', () {
    const channel = MethodChannel('io.material.plugins/dynamic_color');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('a platform-provided palette yields both appearances', () async {
      const tones = [
        0xFFFFFFFF,
        0xFFF5EEFF,
        0xFFE9DDFF,
        0xFFCFBCFF,
        0xFFB5A0E8,
        0xFF9A86CB,
        0xFF806DAD,
        0xFF675494,
        0xFF4F3D7B,
        0xFF382661,
        0xFF220E4C,
        0xFF130337,
        0xFF000000,
      ];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getCorePalette');
        return Int32List.fromList([
          ...tones,
          ...tones,
          ...tones,
          ...tones,
          ...tones,
        ]);
      });
      final schemes = await AppColorTheme.loadDeviceSchemes();
      expect(schemes, isNotNull);
      expect(schemes!.light.brightness, Brightness.light);
      expect(schemes.dark.brightness, Brightness.dark);
      expect(schemes.light.primary, isNot(AppColorTheme.light.primary));
      expect(AndroidTheme.getLight(schemes.light).colorScheme, schemes.light);
      expect(AndroidTheme.getDark(schemes.dark).colorScheme, schemes.dark);
    });

    test(
      'unavailable and failed initialization yield no device palettes',
      () async {
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        expect(await AppColorTheme.loadDeviceSchemes(), isNull);
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: 'unavailable');
        });
        expect(await AppColorTheme.loadDeviceSchemes(), isNull);
        messenger.setMockMethodCallHandler(channel, (_) async => Int32List(1));
        expect(await AppColorTheme.loadDeviceSchemes(), isNull);
      },
    );

    test('iOS and other unsupported platforms skip the probe', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async => calls++);
      for (final platform in [TargetPlatform.iOS, TargetPlatform.windows]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(await AppColorTheme.loadDeviceSchemes(), isNull);
      }
      expect(calls, 0);
    });
  });

  for (final scheme in [AppColorTheme.light, AppColorTheme.dark]) {
    test(
      '${scheme.brightness.name} theme role contrast and financial colors',
      () {
        final dynamic = ColorScheme.fromSeed(
          seedColor: Colors.orange,
          brightness: scheme.brightness,
        );
        expect(
          [
            dynamic.income,
            dynamic.expense,
            dynamic.transfer,
            dynamic.warning,
            dynamic.adjustment,
          ],
          [
            scheme.income,
            scheme.expense,
            scheme.transfer,
            scheme.warning,
            scheme.adjustment,
          ],
        );

        for (final (foreground, background) in [
          (scheme.onPrimary, scheme.primary),
          (scheme.onPrimaryContainer, scheme.primaryContainer),
          (scheme.onSecondary, scheme.secondary),
          (scheme.onSecondaryContainer, scheme.secondaryContainer),
          (scheme.onTertiary, scheme.tertiary),
          (scheme.onTertiaryContainer, scheme.tertiaryContainer),
          (scheme.onSurface, scheme.surface),
          (scheme.onSurfaceVariant, scheme.surfaceContainerHighest),
          (scheme.onError, scheme.error),
          (scheme.onErrorContainer, scheme.errorContainer),
          (scheme.onInverseSurface, scheme.inverseSurface),
          (scheme.inversePrimary, scheme.inverseSurface),
        ]) {
          expect(contrast(foreground, background), greaterThanOrEqualTo(4.5));
        }
        for (final color in [
          scheme.income,
          scheme.expense,
          scheme.transfer,
          scheme.warning,
          scheme.adjustment,
        ]) {
          expect(
            contrast(color, scheme.surfaceContainerHighest),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(color, scheme.onFinancial),
            greaterThanOrEqualTo(4.5),
          );
        }
        expect(
          contrast(scheme.outline, scheme.surfaceContainerHighest),
          greaterThanOrEqualTo(3),
        );
      },
    );
  }

  testWidgets(
    'system brightness and manual appearance reach rendered controls',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);

      Future<void> pump(ThemeMode mode) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AndroidTheme.getLight(),
            darkTheme: AndroidTheme.getDark(),
            themeMode: mode,
            home: Scaffold(
              appBar: AppBar(title: const Text('Preview')),
              body: AdaptiveButton(onPressed: () {}, child: const Text('Save')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      void verify(ColorScheme scheme) {
        final button = tester.widget<FilledButton>(find.byType(FilledButton));
        final style = button.style!;
        expect(style.backgroundColor!.resolve({}), scheme.primary);
        expect(style.foregroundColor!.resolve({}), scheme.onPrimary);
        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        final theme = Theme.of(tester.element(find.byWidget(appBar)));
        expect(theme.appBarTheme.backgroundColor, scheme.surfaceContainerLow);
        expect(
          theme.appBarTheme.systemOverlayStyle!.statusBarIconBrightness,
          scheme.brightness == Brightness.dark
              ? Brightness.light
              : Brightness.dark,
        );
      }

      dispatcher.platformBrightnessTestValue = Brightness.light;
      await pump(ThemeMode.system);
      verify(AppColorTheme.light);
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      verify(AppColorTheme.dark);
      await pump(ThemeMode.light);
      verify(AppColorTheme.light);
      await pump(ThemeMode.dark);
      verify(AppColorTheme.dark);
    },
  );
}
