import 'package:material_ui/material_ui.dart';

/// The kinds of message boxes and status icons the app shows.
enum StatusKind { success, error, info, warning, neutral }

/// Colours for a [StatusKind] that work in the light and the dark theme.
/// Success and warning come from green and orange schemes made like the
/// app's own, so they match its tone; the rest use the app's scheme.
class StatusColors {
  const StatusColors(this.background, this.foreground, this.accent);

  /// The box's fill.
  final Color background;

  /// Text on [background].
  final Color foreground;

  /// Icons and borders.
  final Color accent;

  static final Map<(Color, Brightness), ColorScheme> _schemes = {};

  static ColorScheme _scheme(Color seed, Brightness brightness) =>
      _schemes.putIfAbsent(
        (seed, brightness),
        () => ColorScheme.fromSeed(seedColor: seed, brightness: brightness),
      );

  static StatusColors of(BuildContext context, StatusKind kind) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    switch (kind) {
      case StatusKind.success:
      case StatusKind.warning:
        final seeded = _scheme(
          kind == StatusKind.success ? Colors.green : Colors.orange,
          theme.brightness,
        );
        return StatusColors(
          seeded.primaryContainer,
          seeded.onPrimaryContainer,
          seeded.primary,
        );
      case StatusKind.error:
        return StatusColors(scheme.errorContainer, scheme.onErrorContainer, scheme.error);
      case StatusKind.info:
        return StatusColors(
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
          scheme.secondary,
        );
      case StatusKind.neutral:
        return StatusColors(
          scheme.surfaceContainerHighest,
          scheme.onSurfaceVariant,
          scheme.outline,
        );
    }
  }
}

/// A coloured box with an optional icon and a message.
class StatusBox extends StatelessWidget {
  const StatusBox({
    super.key,
    required this.kind,
    required this.child,
    this.icon,
    this.padding = const EdgeInsets.all(12),
  });

  /// A box holding just [text].
  StatusBox.text({
    Key? key,
    required StatusKind kind,
    required String text,
    IconData? icon,
    double? fontSize,
    EdgeInsetsGeometry padding = const EdgeInsets.all(12),
  }) : this(
          key: key,
          kind: kind,
          icon: icon,
          padding: padding,
          child: _StatusText(text, kind, fontSize),
        );

  final StatusKind kind;
  final IconData? icon;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = StatusColors.of(context, kind);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: colors.background,
        border: Border.all(color: colors.accent.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: colors.foreground),
        child: icon == null
            ? child
            : Row(
                children: [
                  Icon(icon, color: colors.accent, size: 20),
                  const SizedBox(width: 8),
                  Expanded(child: child),
                ],
              ),
      ),
    );
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText(this.text, this.kind, this.fontSize);

  final String text;
  final StatusKind kind;
  final double? fontSize;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: TextStyle(
          color: StatusColors.of(context, kind).foreground,
          fontSize: fontSize,
        ),
      );
}
