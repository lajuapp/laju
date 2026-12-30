import 'package:flutter/material.dart';

/// Ultra-lightweight compositor-only slide transition with subtle parallax.
///
/// Unlike Material 3's default [ZoomPageTransitionsBuilder] (which scales both
/// full-screen routes and triggers offscreen `saveLayer` passes every frame),
/// this builder uses pure `SlideTransition` transforms with zero opacity/scale
/// saveLayers, keeping transitions locked at 60–120fps even on mid-range devices.
class LajuSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const LajuSlidePageTransitionsBuilder();

  static final Animatable<Offset> _primaryTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  );

  static final Animatable<Offset> _secondaryTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.22, 0.0),
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }

    final textDirection = Directionality.of(context);
    final primarySlide = CurvedAnimation(
      parent: animation,
      curve: Curves.fastLinearToSlowEaseIn,
      reverseCurve: Curves.easeInToLinear,
    );
    final secondarySlide = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.fastLinearToSlowEaseIn,
      reverseCurve: Curves.easeInToLinear,
    );

    return SlideTransition(
      position: _secondaryTween.animate(secondarySlide),
      textDirection: textDirection,
      transformHitTests: false,
      child: SlideTransition(
        position: _primaryTween.animate(primarySlide),
        textDirection: textDirection,
        child: child,
      ),
    );
  }
}

/// Runs [action] immediately if the current route has already finished
/// animating in, or right after the route transition completes so heavy
/// SQLite/HTTP/crypto work never causes jank during the slide-in animation.
void runAfterRouteTransition(BuildContext context, VoidCallback action) {
  final route = ModalRoute.of(context);
  final animation = route?.animation;
  if (animation == null || animation.status == AnimationStatus.completed) {
    action();
    return;
  }

  void statusListener(AnimationStatus status) {
    if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) {
      animation.removeStatusListener(statusListener);
      if (status == AnimationStatus.completed) {
        action();
      }
    }
  }

  animation.addStatusListener(statusListener);
}
