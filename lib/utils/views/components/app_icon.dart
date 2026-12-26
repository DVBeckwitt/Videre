import 'dart:ui' show Picture, PictureRecorder;

import 'package:flutter/material.dart';

class AppIcon extends StatelessWidget {
  const AppIcon({super.key, this.height, this.width});

  final double? height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    // With loose constraints the original square mark follows the requested height first.
    final side = height ?? width ?? 512;
    return Semantics(
      image: true,
      label: '',
      child: SizedBox.square(
        dimension: side,
        child: const FittedBox(
          clipBehavior: Clip.hardEdge,
          child:
              CustomPaint(size: Size.square(512), painter: _AppMarkPainter()),
        ),
      ),
    );
  }
}

class _AppMarkPainter extends CustomPainter {
  const _AppMarkPainter();

  static final Picture _picture = _record();

  // Replay assets/icon.svg in its original 512-unit coordinate system.
  static Picture _record() {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder)
      ..clipRect(const Rect.fromLTWH(0, 0, 512, 512));
    final paint = Paint();
    canvas.drawPath(
      Path()
        ..moveTo(112, 116)
        ..lineTo(164, 116)
        ..lineTo(282, 338)
        ..lineTo(279, 371)
        ..cubicTo(269, 392, 243, 392, 233, 371)
        ..close(),
      paint..color = const Color(0xff7c3aed),
    );
    canvas.drawPath(
      Path()
        ..moveTo(348, 116)
        ..lineTo(400, 116)
        ..lineTo(279, 371)
        ..cubicTo(273, 384, 261, 389, 249, 386)
        ..lineTo(224, 338)
        ..close(),
      paint..color = const Color(0xffb69cff),
    );
    // The asset compiler represents the SVG's quadratic curves as cubics.
    canvas.drawPath(
      Path()
        ..moveTo(222, 135)
        ..cubicTo(222, 131, 224, 130, 228, 132)
        ..lineTo(291, 169)
        ..cubicTo(295, 171 + 2 / 3, 295, 174 + 1 / 3, 291, 177)
        ..lineTo(228, 214)
        ..cubicTo(224, 216, 222, 215, 222, 211)
        ..close(),
      paint..color = const Color(0xff9b64f4),
    );
    return recorder.endRecording();
  }

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPicture(_picture);

  @override
  bool shouldRepaint(_AppMarkPainter oldDelegate) => false;
}
