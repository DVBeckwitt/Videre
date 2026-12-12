import 'package:flutter/material.dart';
import 'package:vector_graphics/vector_graphics_compat.dart';

class AppIcon extends StatelessWidget {
  final double? height;
  final double? width;

  const AppIcon({super.key, this.height, this.width});

  @override
  Widget build(BuildContext context) {
    return createCompatVectorGraphic(
      loader: const AssetBytesLoader('assets/icon.svg'),
      width: width,
      height: height,
    );
  }
}
