import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';

class TvTextField extends StatefulWidget {
  final TextEditingController controller;
  final bool? autofocus;
  final bool? autocorrect;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction? textInputAction;
  final Function(bool focus)? onFocusChanged;
  final Widget? leading;
  final Widget? trailing;
  final bool? obscureText;
  final Iterable<String>? autofillHints;
  final InputDecoration? decoration;
  final TextInputType? keyboardType;

  const TvTextField(
      {super.key,
      required this.controller,
      this.autofocus,
      this.autocorrect,
      this.focusNode,
      this.onSubmitted,
      this.textInputAction,
      this.onFocusChanged,
      this.leading,
      this.trailing,
      this.obscureText,
      this.autofillHints,
      this.decoration,
      this.keyboardType});

  openTextField(BuildContext context) {
    AutoRouter.of(context).push(TvTextFieldRoute(
        controller: controller,
        autocorrect: autocorrect,
        autofocus: autofocus,
        onSubmitted: onSubmitted,
        textInputAction: textInputAction,
        obscureText: obscureText,
        autofillHints: autofillHints,
        decoration: decoration,
        keyboardType: keyboardType));
  }

  @override
  State<TvTextField> createState() => _TvTextFieldState();
}

class _TvTextFieldState extends State<TvTextField> {
  LogicalKeyboardKey? _pressed;

  KeyEventResult _handleSelect(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (!node.hasPrimaryFocus ||
        !isOk(key, physicalKeyboardKey: event.physicalKey)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _pressed = key;
    // A dialog can return focus between the press and release of Select.
    if (_pressed != key) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _pressed = null;
      if (ModalRoute.isCurrentOf(context) != false) {
        widget.openTextField(context);
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    var textTheme = Theme.of(context).textTheme;

    return Focus(
      autofocus: widget.autofocus ?? false,
      onFocusChange: (focused) {
        if (!focused) _pressed = null;
        widget.onFocusChanged?.call(focused);
      },
      focusNode: widget.focusNode,
      onKeyEvent: _handleSelect,
      child: Builder(builder: (ctx) {
        bool hasFocus = Focus.of(ctx).hasFocus;

        bool showLabel =
            widget.controller.text.isEmpty && widget.decoration?.label != null;

        return Padding(
          padding: const EdgeInsets.all(8.0),
          child: AnimatedContainer(
            duration: AppMotion.duration(context, animationDuration ~/ 2),
            decoration: BoxDecoration(
                color: hasFocus ? colors.secondaryContainer : colors.surface,
                borderRadius: hasFocus ? BorderRadius.circular(10) : null),
            child: Padding(
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  widget.leading ?? const SizedBox.shrink(),
                  Expanded(
                    child: Container(
                        decoration: BoxDecoration(
                            border: Border(
                                bottom: BorderSide(
                                    width: 2,
                                    color: colors.secondaryContainer))),
                        child: Padding(
                          padding: const EdgeInsets.all(8.0),
                          child: showLabel
                              ? widget.decoration!.label!
                              : Text(
                                  (widget.obscureText ?? false)
                                      ? "************"
                                      : widget.controller.text,
                                  style: textTheme.bodyLarge,
                                ),
                        )),
                  ),
                  widget.trailing ?? const SizedBox.shrink()
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
}

@RoutePage()
class TvTextFieldScreen extends StatelessWidget {
  final TextEditingController controller;
  final bool? autofocus;
  final bool? autocorrect;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction? textInputAction;
  final bool? obscureText;
  final Iterable<String>? autofillHints;
  final InputDecoration? decoration;
  final TextInputType? keyboardType;

  const TvTextFieldScreen(
      {super.key,
      required this.controller,
      this.autofocus,
      this.autocorrect,
      this.focusNode,
      this.onSubmitted,
      this.textInputAction,
      this.obscureText,
      this.autofillHints,
      this.decoration,
      this.keyboardType});

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: TvOverscan(
        child: DefaultTextStyle(
          style: textTheme.bodyLarge!,
          child: Column(
            children: [
              Expanded(
                  child: Container(
                alignment: Alignment.center,
                child: TextField(
                  autofocus: true,
                  autocorrect: autocorrect ?? true,
                  enableSuggestions: !(obscureText ?? false),
                  enableIMEPersonalizedLearning: !(obscureText ?? false),
                  controller: controller,
                  keyboardType: keyboardType,
                  onSubmitted: (value) {
                    if (onSubmitted != null) {
                      onSubmitted!(value);
                    }
                    Navigator.of(context).pop();
                  },
                  textInputAction: textInputAction,
                  autofillHints: autofillHints,
                  decoration: decoration ?? const InputDecoration(),
                  obscureText: obscureText ?? false,
                ),
              ))
            ],
          ),
        ),
      ),
    );
  }
}
