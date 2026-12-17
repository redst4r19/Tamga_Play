int browseInitialSelection({
  required int requested,
  required int remembered,
  required int firstAvailable,
}) {
  if (requested >= 0) return requested;
  if (remembered >= 0) return remembered;
  return firstAvailable >= 0 ? firstAvailable : 0;
}
