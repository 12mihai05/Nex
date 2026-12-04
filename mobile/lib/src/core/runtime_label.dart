String? runtimeLabel(num? minutes) {
  if (minutes == null ||
      !minutes.isFinite ||
      minutes <= 0 ||
      minutes % 1 != 0) {
    return null;
  }
  final hours = minutes ~/ 60;
  final remainder = minutes.toInt() % 60;
  return [
    if (hours > 0) '$hours h',
    if (remainder > 0) '$remainder m',
  ].join(' ');
}
