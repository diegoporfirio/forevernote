import 'package:flutter_test/flutter_test.dart';
import 'package:tesseract_ocr/src/web_helper.dart';

void main() {
  test('default web OCR engine uses LSTM assets', () {
    final config = TesseractWebHelper.resolveOem(null);
    expect(config.oem, 3);
    expect(config.useLegacy, isFalse);
    expect(TesseractWebHelper.resolveOem({}).useLegacy, isFalse);
    expect(
      TesseractWebHelper.resolveOem({'tessedit_ocr_engine_mode': '1'})
          .useLegacy,
      isFalse,
    );
    expect(
      TesseractWebHelper.resolveOem({'tessedit_ocr_engine_mode': '0'})
          .useLegacy,
      isTrue,
    );
  });
}
