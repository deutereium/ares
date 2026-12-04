import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/nextgen_theme.dart';
import 'widgets.dart';

const ngBrandMarkAsset = 'assets/icon/ares_mark_black.png';

const double ngBrandTracking = 6 / 22;

const ngBrandSilver = [Color(0xFFFFFFFF), Color(0xFFC3C7CE)];
const ngBrandGraphite = [Color(0xFF3A3D44), Color(0xFF7D828C)];

bool _dark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

class NgBrandLogo extends StatelessWidget {
  const NgBrandLogo({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    final radius = size * 0.14;
    final tile = Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.07),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(radius),
        border: dark
            ? null
            : Border.all(color: const Color(0x2E0A0A1E), width: 1),
        boxShadow: [
          if (dark)
            BoxShadow(
              color: ngBrandSilver.last.withValues(alpha: 0.10),
              blurRadius: size * 0.22,
            )
          else
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.07),
              blurRadius: size * 0.12,
              offset: Offset(0, size * 0.02),
            ),
        ],
      ),
      child: Image.asset(
        ngBrandMarkAsset,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'Ares',
      ),
    );
    if (!dark) return tile;
    final gap = math.max(3.0, size * 0.025);
    return Container(
      padding: EdgeInsets.all(gap),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius + gap),
        border: Border.all(
          color: ngBrandSilver.last.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: tile,
    );
  }
}

class NgBrandWordmark extends StatelessWidget {
  const NgBrandWordmark({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = _dark(context) ? ngBrandSilver : ngBrandGraphite;
    final tracking = size * ngBrandTracking;
    return Padding(
      padding: EdgeInsets.only(left: tracking),
      child: ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (rect) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.16, 0.74],
          colors: colors,
        ).createShader(rect),
        child: ExcludeSemantics(
          child: Text(
            'ARES',
            textScaler: TextScaler.noScaling,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Cinzel',
              fontWeight: FontWeight.w700,
              letterSpacing: tracking,
              fontSize: size,
              height: 1.15,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class NgBrandMark extends StatelessWidget {
  const NgBrandMark({
    super.key,
    required this.logoSize,
    required this.wordSize,
    this.gap,
  });

  final double logoSize;
  final double wordSize;
  final double? gap;

  @override
  Widget build(BuildContext context) {
    final space = gap ?? logoSize * 0.13;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        NgBrandLogo(size: logoSize),
        SizedBox(height: space),
        NgBrandWordmark(size: wordSize),
      ],
    );
  }
}

class NgLaunchScreen extends StatelessWidget {
  const NgLaunchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const NgBrandMark(logoSize: 112, wordSize: 32),
            const SizedBox(height: 36),
            SizedBox(
              width: 26,
              height: 26,
              child: NgSpinner(
                strokeWidth: 2.4,
                color: c.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
