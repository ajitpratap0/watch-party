import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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

/// Light falling from the top keeps the focus on the room content.
class AmbientBackdrop extends StatelessWidget {
  const AmbientBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return ColoredBox(
      color: s.surface,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: 300,
              width: double.infinity,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      s.brightness == Brightness.dark
                          ? const Color(0xFF2A1466)
                          : s.surfaceContainerHigh,
                      s.surface,
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Ripples land on this layer, above the painted light.
          Material(type: MaterialType.transparency, child: child),
        ],
      ),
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

/// A filled, rounded surface. Pass [borderColor] only to mark a selection.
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
      side: switch (borderColor) {
        final color? => BorderSide(color: color, width: 2),
        null => BorderSide.none,
      },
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
    final (Color fg, Color bg) = switch (tone) {
      PillTone.neutral => (s.onSurface, s.surfaceContainerHigh),
      PillTone.mint => (s.secondary, s.secondary.withValues(alpha: 0.15)),
      PillTone.primary => (s.primary, s.primary.withValues(alpha: 0.14)),
      PillTone.warn => (s.tertiary, s.tertiary.withValues(alpha: 0.12)),
    };
    final style = mono
        ? SyncRoom.monoSmall(fg).copyWith(letterSpacing: 0.6)
        : SyncRoom.label(fg).copyWith(letterSpacing: 0.4);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: Glass.pill),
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
        color: color ?? s.surfaceContainerHigh,
        shape: const CircleBorder(),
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
      color: s.surfaceContainerHigh,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Container(
          constraints: BoxConstraints(minHeight: dense ? 40 : 52),
          padding: EdgeInsets.symmetric(
            horizontal: dense ? 14 : 18,
            vertical: dense ? 6 : 10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: dense ? 18 : 20, color: fg),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style:
                      (dense
                              ? theme.textTheme.titleSmall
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
      decoration: BoxDecoration(color: SyncRoom.bar(s)),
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

/// The top bar of the three tabs: a mark or title, and the profile.
class GlassHeader extends StatelessWidget implements PreferredSizeWidget {
  const GlassHeader({super.key, required this.leading, this.trailing});
  final Widget leading;
  final Widget? trailing;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SyncRoom.pageMargin,
          8,
          SyncRoom.pageMargin - 6,
          8,
        ),
        child: Row(
          children: [
            Expanded(child: leading),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Back button and title for pushed screens ("Start watch party").
class BackTitle extends StatelessWidget {
  const BackTitle(
    this.title, {
    super.key,
    this.icon = Icons.arrow_back_rounded,
    this.onBack,
    this.trailing,
    this.showBack = true,
  });
  final String title;
  final IconData icon;

  /// Defaults to popping the screen.
  final VoidCallback? onBack;
  final Widget? trailing;
  final bool showBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 12, 4),
    child: Row(
      children: [
        if (showBack)
          IconButton(
            icon: Icon(icon),
            tooltip: context.text.commonBack,
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          )
        else
          const SizedBox(width: 12, height: 48),
        const SizedBox(width: 4),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// The padding, scrolling and keyboard room every sheet needs.
class SheetBody extends StatelessWidget {
  const SheetBody({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    // Outside the scroll view, so it shrinks above the keyboard and scrolls a
    // focused field into view.
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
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
      borderRadius: BorderRadius.circular(size * .32),
    ),
    child: app.icon != null
        ? Icon(app.icon, size: size * .55, color: app.foreground)
        : Text(
            app.initials,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontFamily: SyncRoom.heading,
              fontWeight: FontWeight.w700,
              fontSize: size * .34,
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
    this.gap,
    this.badge,
  });
  final String name;
  final double size;
  final Color? ring;

  /// The colour behind, when avatars overlap and need telling apart.
  final Color? gap;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final n = name.trim();
    final avatar = SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: KernelPainter(colors: Kernel.coat(n), ring: ring, gap: gap),
        child: Center(
          child: Text(
            n.isEmpty ? '?' : n.characters.first.toUpperCase(),
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontFamily: SyncRoom.heading,
              fontWeight: FontWeight.w700,
              fontSize: size * 0.36,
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
    this.large = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  /// For the one thing on screen to hit in a hurry.
  final bool large;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: s.primary,
        foregroundColor: s.onPrimary,
        minimumSize: Size(0, large ? 88 : 52),
        textStyle: large ? Theme.of(context).textTheme.titleLarge : null,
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
            Icon(icon, size: 20),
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

/// Full-width button for something that can't be undone.
class DangerButton extends StatelessWidget {
  const DangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return TextButton.icon(
      style: TextButton.styleFrom(
        foregroundColor: s.error,
        backgroundColor: s.error.withValues(alpha: .1),
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      onPressed: onPressed,
      icon: icon == null ? null : Icon(icon, size: 20),
      label: Text(label, textAlign: TextAlign.center),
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
    final field = TextField(
      controller: controller,
      enabled: enabled,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      textCapitalization: textCapitalization,
      textInputAction: textInputAction,
      style: style,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: icon == null ? null : Icon(icon, size: 20),
        suffixIcon: suffix,
      ),
    );
    final name = label;
    if (name == null) return field;
    final labelled = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [FieldLabel(name), field],
    );
    // Read the label with its field, unless the field has its own button.
    return suffix == null ? MergeSemantics(child: labelled) : labelled;
  }
}

/// Small bold label above a field ("Room name").
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // "(optional)" is an aside, so it steps back in every language.
    final at = text.indexOf(RegExp(r' \([^()]*\)$'));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text.rich(
        TextSpan(
          text: at < 0 ? text : text.substring(0, at),
          children: [
            if (at >= 0)
              TextSpan(
                text: text.substring(at),
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
          ],
        ),
        style: theme.textTheme.titleSmall,
      ),
    );
  }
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
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: color ?? theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Rows that belong together share one surface, split by hairlines.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.indent = 76});
  final List<Widget> children;

  /// Lines start where the text does, clear of the avatar or icon.
  final double indent;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: indent,
                color: s.onSurface.withValues(alpha: .06),
              ),
            child,
          ],
        ],
      ),
    );
  }
}

/// One row of a [GroupCard] or a sheet.
class ListRow extends StatelessWidget {
  const ListRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.subtitleColor,
    this.trailing,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  });
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final row = Padding(
      padding: padding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            if (leading case final leading?) ...[
              leading,
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  if (subtitle case final subtitle?) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: subtitleColor ?? s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing case final trailing?) ...[
              const SizedBox(width: 8),
              trailing,
            ],
          ],
        ),
      ),
    );
    final tap = onTap;
    if (tap == null) return MergeSemantics(child: row);
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(onTap: tap, child: row),
      ),
    );
  }
}

/// A setting inside a [GroupCard].
class ToggleRow extends StatelessWidget {
  const ToggleRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    this.onChanged,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      secondary: IconTile(icon),
      horizontalTitleGap: 14,
      title: Text(title, style: theme.textTheme.titleMedium),
      subtitle: switch (subtitle) {
        final text? => Text(
          text,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        null => null,
      },
      value: value,
      onChanged: onChanged,
    );
  }
}

/// The rounded tile behind an icon at the start of a settings row.
class IconTile extends StatelessWidget {
  const IconTile(this.icon, {super.key});
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(13),
    ),
    child: Icon(
      icon,
      size: 20,
      color: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFD9C8FF)
          : null,
    ),
  );
}

/// The top of every sheet: its name, an optional note and a close button.
class SheetHeader extends StatelessWidget {
  const SheetHeader(this.title, {super.key, this.note, this.onClose});
  final String title;
  final String? note;

  /// Defaults to popping the sheet.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.headlineSmall),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Transform.translate(
              offset: const Offset(6, 0),
              child: IconButton(
                tooltip: context.text.commonClose,
                onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                icon: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHigh,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close_rounded, size: 20),
                ),
              ),
            ),
          ],
        ),
        if (note case final note?) ...[
          const SizedBox(height: 4),
          Text(
            note,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// How a screen divides its space. Widths follow Material's window classes,
/// so a foldable, a split screen and a tablet are all judged by the room
/// they give the app and not by the kind of device.
abstract final class Layout {
  /// Navigation moves to the side: tablets, open foldables, and phones held
  /// sideways, where a bottom bar would take a quarter of the height.
  static bool rail(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 600;
  }

  /// Two columns of content fit side by side.
  static bool twoPane(double width, BuildContext context) =>
      width >= 640 && MediaQuery.textScalerOf(context).scale(14) <= 21;
}

/// Equal secondary actions on one row, or fewer to a row when text is large.
class ActionTiles extends StatelessWidget {
  const ActionTiles(this.children, {super.key});
  final List<ActionTile> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
      final fit = ((bounds.maxWidth + 8) / (82 * scale + 8)).floor();
      final columns = fit.clamp(1, children.length);
      final width = (bounds.maxWidth - 8 * (columns - 1)) / columns;
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}

class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final color = onTap == null ? s.outline : s.onSurface;
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: Material(
        color: s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(height: 4),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
