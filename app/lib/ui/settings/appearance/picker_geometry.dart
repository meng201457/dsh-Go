// The phone-shaped picker's geometry: what the appearance page's grids draw
// around a phone frame. It used to live with the launch-screen picker.

import 'package:flutter/widgets.dart';

abstract final class PickerGeometry {
  /// Ring stroke and its gap to the phone.
  static const ring = 2.0;
  static const ringGap = 3.0;
  static const room = ring + ringGap;

  /// The phone's corner radius.
  static const radius = 14.0;

  /// A phone's width / height: the screen's own shape, kept within a sensible range.
  static double aspectFor(Size screen) =>
      screen.height <= 0 ? 0.5 : (screen.width / screen.height).clamp(0.45, 0.62).toDouble();
}
