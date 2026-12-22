/// Truncates [value] to at most [maxLength] UTF-16 code units without
/// splitting a surrogate pair at the boundary.
String truncateText(String value, int maxLength) {
  if (maxLength <= 0) {
    return '';
  }
  if (value.length <= maxLength) {
    return value;
  }
  var end = maxLength;
  final unit = value.codeUnitAt(end - 1);
  // High surrogate at the cut boundary: back off one code unit so the
  // surrogate pair stays intact.
  if (unit >= 0xD800 && unit <= 0xDBFF) {
    end--;
  }
  return value.substring(0, end);
}
