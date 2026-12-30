import 'package:material_ui/material_ui.dart';

import '../apps/streaming_apps.dart';
import '../theme/syncroom.dart';
import 'kernel.dart';

/// Surfaces shared by the room, navigation and forms.
abstract final class Glass {
  static Color fill(ColorScheme s) => s.surfaceContainerLow;
  static Color raised(ColorScheme s) => s.surfaceContainer;
  static const ring = Color(0x14FFFFFF);
  static const ringBright = Color(0x1AFFFFFF);

  static const pill = BorderRadius.all(Radius.circular(999));
}

/// A single pool of light keeps the focus on the room content.
class AmbientBackdrop extends StatelessWidget {
  const AmbientBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(.7, -1.1),
          radius: 1.15,
          colors: [
            Color.alphaBlend(
              const Color(
                0xFF7F38F7,
              ).withValues(alpha: s.brightness == Brightness.dark ? .26 : .07),
              s.surface,
            ),
            s.surface,
          ],
        ),
      ),
      child: SizedBox.expand(child: child),
    );
  }
}

/// The backdrop for screens without the shared header, clear of the notch.
class AmbientSafeArea extends StatelessWidget {
  const AmbientSafeArea({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      AmbientBackdrop(child: SafeArea(child: child));
}

/// Rounded glass surface with a hairline ring.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(SyncRoom.gutterMd),
    this.radius = SyncRoom.radius2xl,
    this.color,
    this.borderColor,
    this.onTap,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(
        color: borderColor ?? s.onSurface.withValues(alpha: .08),
      ),
    );
    return Material(
      color: color ?? Glass.fill(s),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

enum PillTone { neutral, mint, primary, warn }

/// Small capsule label: `2 LIVE`, `ROOM #482`, `STEP 1 OF 2`.
class StatusPill extends StatelessWidget {
  const StatusPill(
    this.label, {
    super.key,
    this.tone = PillTone.neutral,
    this.icon,
    this.mono = false,
  });
  final String label;
  final PillTone tone;
  final IconData? icon;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final (Color fg, Color bg, Color ring) = switch (tone) {
      PillTone.neutral => (s.onSurface, Glass.fill(s), Glass.ring),
      PillTone.mint => (
        s.secondary,
        s.secondary.withValues(alpha: 0.15),
        s.secondary.withValues(alpha: 0.4),
      ),
      PillTone.primary => (
        s.primary,
        s.primary.withValues(alpha: 0.14),
        s.primary.withValues(alpha: 0.4),
      ),
      PillTone.warn => (
        s.tertiary,
        s.tertiary.withValues(alpha: 0.12),
        s.tertiary.withValues(alpha: 0.4),
      ),
    };
    final style = mono
        ? SyncRoom.monoSmall(fg).copyWith(letterSpacing: 0.6)
        : SyncRoom.label(fg).copyWith(letterSpacing: 0.4);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: Glass.pill,
        border: Border.all(color: ring),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// 36 px round glass button (back, invite, mute).
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 36,
    this.color,
    this.iconColor,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color ?? s.surfaceContainerHigh.withValues(alpha: 0.7),
        shape: const CircleBorder(side: BorderSide(color: Glass.ring)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: Icon(
              icon,
              size: size * 0.46,
              color: onPressed == null ? s.outline : (iconColor ?? s.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

/// Glass pill button with an optional icon ("Invite", "Pass remote").
class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.dense = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final fg = onPressed == null ? s.outline : s.onSurface;
    return Material(
      color: Glass.raised(s),
      shape: RoundedRectangleBorder(
        borderRadius: Glass.pill,
        side: BorderSide(color: s.onSurface.withValues(alpha: .15)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Container(
          constraints: BoxConstraints(minHeight: dense ? 36 : 48),
          padding: EdgeInsets.symmetric(
            horizontal: dense ? 12 : 16,
            vertical: dense ? 6 : 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style:
                      (dense
                              ? theme.textTheme.labelMedium
                              : theme.textTheme.labelLarge)
                          ?.copyWith(color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom controls stay clear of gestures in portrait and landscape.
class GlassDock extends StatelessWidget {
  const GlassDock({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: s.surfaceContainerLow,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(SyncRoom.radius2xl),
        ),
        border: Border.all(
          color: s.onSurface.withValues(alpha: .08),
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The top bar blends into the first frame of the artwork.
class GlassHeader extends StatelessWidget implements PreferredSizeWidget {
  const GlassHeader({super.key, required this.leading, this.trailing});
  final Widget leading;
  final Widget? trailing;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            SyncRoom.pageMargin,
            8,
            SyncRoom.pageMargin,
            8,
          ),
          child: Row(
            children: [
              Expanded(child: leading),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// Back button and title for pushed screens ("Start watch party").
class BackTitle extends StatelessWidget {
  const BackTitle(this.title, {super.key, this.icon = Icons.arrow_back});
  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      GlassIconButton(
        icon: icon,
        size: 48,
        tooltip: 'Back',
        onPressed: () => Navigator.of(context).maybePop(),
      ),
      const SizedBox(width: SyncRoom.gutterSm),
      Flexible(
        child: Text(
          title,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
    ],
  );
}

/// Section title with an optional mono label or link on the right.
class SectionHeader extends StatelessWidget {
  const SectionHeader(
    this.title, {
    super.key,
    this.trailing,
    this.large = false,
  });
  final String title;
  final Widget? trailing;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: large ? t.headlineLarge : t.titleLarge),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Caption on the right of a section header (`2 ROOMS`).
class MonoLabel extends StatelessWidget {
  const MonoLabel(this.text, {super.key, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: SyncRoom.label(color ?? Theme.of(context).colorScheme.secondary)
        .copyWith(letterSpacing: 0.4),
  );
}

/// The squircle letter badge for a streaming app (`N`, `JH`, `YT`).
class AppBadge extends StatelessWidget {
  const AppBadge(this.app, {super.key, this.size = 44});
  final StreamingApp app;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: app.background,
      borderRadius: BorderRadius.circular(size * .36),
    ),
    child: Text(
      app.initials,
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        fontFamily: SyncRoom.heading,
        fontWeight: FontWeight.w700,
        fontSize: size >= 40 ? 16 : 12,
        color: app.foreground,
      ),
    ),
  );
}

/// Small coloured label with the app's name (`Netflix` next to a title).
class AppTag extends StatelessWidget {
  const AppTag(this.app, {super.key});
  final StreamingApp app;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(color: app.background, borderRadius: Glass.pill),
    child: Text(
      app.name,
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: app.foreground),
    ),
  );
}

/// A person: their initial on a popcorn kernel, with an optional ring.
class InitialsAvatar extends StatelessWidget {
  const InitialsAvatar({
    super.key,
    required this.name,
    this.size = 40,
    this.ring,
    this.badge,
  });
  final String name;
  final double size;
  final Color? ring;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final n = name.trim();
    final avatar = SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: KernelPainter(
          colors: Kernel.coat(n),
          ring: ring,
          gap: s.surface,
        ),
        child: Center(
          child: Text(
            n.isEmpty ? '?' : n.characters.first.toUpperCase(),
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontFamily: SyncRoom.heading,
              fontWeight: FontWeight.w700,
              fontSize: size * 0.4,
              height: 1,
              color: Kernel.ink,
            ),
          ),
        ),
      ),
    );
    if (badge == null) return avatar;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(right: -2, bottom: -2, child: badge!),
        ],
      ),
    );
  }
}

/// Full-width primary pill with the design's sheen ("Launch watch room").
class PrimaryPill extends StatelessWidget {
  const PrimaryPill({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: s.primary,
        foregroundColor: s.onPrimary,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        backgroundBuilder: (context, states, child) => Ink(
          decoration: BoxDecoration(
            borderRadius: Glass.pill,
            gradient: states.contains(WidgetState.disabled)
                ? null
                : SyncRoom.blush,
          ),
          child: child,
        ),
      ),
      onPressed: busy ? null : onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: s.primary,
              ),
            )
          else if (icon != null)
            Icon(icon, size: 18),
          if (busy || icon != null) const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Keep labels visible when an example or an existing value fills the field.
class GlassField extends StatelessWidget {
  const GlassField({
    super.key,
    required this.controller,
    required this.hint,
    this.label,
    this.icon,
    this.onSubmitted,
    this.onChanged,
    this.textCapitalization = TextCapitalization.none,
    this.style,
    this.enabled = true,
    this.textInputAction,
    this.suffix,
  });
  final TextEditingController controller;
  final String hint;
  final String? label;
  final IconData? icon;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final TextCapitalization textCapitalization;
  final TextStyle? style;
  final bool enabled;
  final TextInputAction? textInputAction;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final ring = OutlineInputBorder(
      borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
      borderSide: BorderSide(color: s.outline),
    );
    return TextField(
      controller: controller,
      enabled: enabled,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      textCapitalization: textCapitalization,
      textInputAction: textInputAction,
      style: style,
      decoration: InputDecoration(
        hintText: hint,
        labelText: label,
        floatingLabelBehavior: label == null
            ? FloatingLabelBehavior.auto
            : FloatingLabelBehavior.always,
        isDense: true,
        fillColor: Glass.fill(s),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        prefixIcon: icon == null ? null : Icon(icon, size: 18),
        suffixIcon: suffix,
        border: ring,
        enabledBorder: ring,
        disabledBorder: ring,
        focusedBorder: ring.copyWith(borderSide: BorderSide(color: s.primary)),
      ),
    );
  }
}

/// Small bold label above a field ("Room name").
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.labelMedium),
  );
}

/// Muted helper text under a field.
class HelperText extends StatelessWidget {
  const HelperText(this.text, {super.key, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: color ?? theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
