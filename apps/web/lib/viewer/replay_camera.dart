/// Position, orbit center, up vector and zoom, in the camera's scene.
class ReplayCamera {
  ReplayCamera._(this.values);

  final List<double> values;
  static const valueCount = 10;

  static ReplayCamera? fromValues(Object? input) {
    if (input is! List<Object?> || input.length != valueCount) return null;
    final values = <double>[];
    for (final value in input) {
      if (value is! num || !value.isFinite || value.abs() > 1000000) {
        return null;
      }
      values.add(value.toDouble());
    }
    if (values[9] < .25 || values[9] > 4) return null;
    final dx = values[0] - values[3];
    final dy = values[1] - values[4];
    final dz = values[2] - values[5];
    final crossX = dy * values[8] - dz * values[7];
    final crossY = dz * values[6] - dx * values[8];
    final crossZ = dx * values[7] - dy * values[6];
    if (crossX * crossX + crossY * crossY + crossZ * crossZ < 1e-12) {
      return null;
    }
    return ReplayCamera._(List.unmodifiable(values));
  }
}
