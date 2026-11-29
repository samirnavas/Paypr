import 'package:flutter/material.dart';

class SetupModeSwitcher<T> extends StatelessWidget {
  const SetupModeSwitcher({
    super.key,
    required this.selected,
    required this.options,
    required this.onChanged,
    this.disabled = const {},
  });

  final T selected;
  final Map<T, Widget> options;
  final ValueChanged<T>? onChanged;
  final Set<T> disabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IntrinsicHeight(
      child: Row(
        spacing: 2,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final MapEntry(:key, :value) in options.entries)
            Expanded(
              child: Semantics(
                selected: selected == key,
                inMutuallyExclusiveGroup: true,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.all(8),
                    backgroundColor: selected == key
                        ? colors.onSurface
                        : colors.secondaryContainer,
                    foregroundColor: selected == key
                        ? colors.surface
                        : colors.onSecondaryContainer,
                    shape: selected == key
                        ? const StadiumBorder()
                        : RoundedRectangleBorder(
                            borderRadius: BorderRadiusDirectional.horizontal(
                              start: Radius.circular(
                                key == options.keys.first ? 28 : 6,
                              ),
                              end: Radius.circular(
                                key == options.keys.last ? 28 : 6,
                              ),
                            ),
                          ),
                  ),
                  onPressed: onChanged == null || disabled.contains(key)
                      ? null
                      : () {
                          if (selected != key) onChanged!(key);
                        },
                  child: value,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
