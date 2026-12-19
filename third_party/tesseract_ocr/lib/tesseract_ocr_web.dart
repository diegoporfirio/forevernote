import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:tesseract_ocr/src/web_helper.dart';

class TesseractOcrWeb {
  static const String tesseractJsVersion = '6.0.1';

  /// SHA-384 SRI of the self-hosted `tesseract.min.js` build.
  static const String tesseractJsSRI =
      'sha384-RiKHhkV5vU9viU4yqzlEZTEhvI8q9FZXHcEEiFeO1o11T2lOBndfTmzTBXTIk3mF';

  static String get tesseractJsUrl =>
      Uri.base.resolve('tesseract/tesseract.min.js').toString();
  static String get workerUrl =>
      Uri.base.resolve('tesseract/worker.min.js').toString();
  static String get coreUrl =>
      Uri.base.resolve('tesseract/tesseract-core-simd.wasm.js').toString();

  static Completer<void>? _scriptLoadCompleter;
  static JSObject? _trustedTypesPolicy;

  static bool _isAllowedScriptUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      return false;
    }
    final base = Uri.base;
    if (uri.scheme != base.scheme ||
        uri.host != base.host ||
        uri.port != base.port) {
      return false;
    }
    return uri.path == Uri.base.resolve('tesseract/tesseract.min.js').path ||
        uri.path == Uri.base.resolve('tesseract/worker.min.js').path;
  }

  /// Creates a Trusted Types policy that only allows the self-hosted OCR
  /// loader and worker URLs, keeping dynamic scripts compatible with
  /// `require-trusted-types-for 'script'`.
  static JSObject _ensureTrustedTypesPolicy(JSObject trustedTypes) {
    final existing = _trustedTypesPolicy;
    if (existing != null) {
      return existing;
    }
    final options = JSObject();
    options.setProperty(
      'createScriptURL'.toJS,
      ((JSString url) {
        if (!_isAllowedScriptUrl(url.toDart)) {
          throw StateError('Unexpected script URL: ${url.toDart}');
        }
        return url;
      }).toJS,
    );
    final policy = trustedTypes.callMethodVarArgs<JSObject>(
      'createPolicy'.toJS,
      <JSAny?>['flutter-tesseract'.toJS, options],
    );
    _trustedTypesPolicy = policy;
    // Patched self-hosted Tesseract.js uses this hook when spawning its worker.
    globalContext['__fnTrustedScriptUrl'] =
        ((JSString url) => policy.callMethod<JSAny>(
              'createScriptURL'.toJS,
              url,
            )).toJS;
    return policy;
  }

  static JSAny _scriptUrl() {
    final trustedTypes = globalContext['trustedTypes'];
    if (trustedTypes.isUndefinedOrNull) {
      return tesseractJsUrl.toJS;
    }
    final policy = _ensureTrustedTypesPolicy(trustedTypes as JSObject);
    return policy.callMethod<JSAny>(
      'createScriptURL'.toJS,
      tesseractJsUrl.toJS,
    );
  }

  static void registerWith(Registrar registrar) {
    final channel = MethodChannel(
      'tesseract_ocr',
      const StandardMethodCodec(),
      registrar,
    );
    final instance = TesseractOcrWeb();
    channel.setMethodCallHandler(instance.handleMethodCall);
  }

  Future<dynamic> handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'getPlatformVersion':
        final navigator = globalContext['navigator'] as JSObject?;
        final userAgent = navigator?['userAgent'] as JSString?;
        final ua = userAgent?.toDart ?? '';
        return ua.isEmpty ? 'Web' : 'Web ($ua)';
      case 'extractText':
      case 'extractHocr':
        return _extract(
          call.arguments,
          isHocr: call.method == 'extractHocr',
        );
      default:
        throw PlatformException(
          code: 'Unimplemented',
          details: "tesseract_ocr for web doesn't implement '${call.method}'",
        );
    }
  }

  Future<String> _extract(
    dynamic arguments, {
    required bool isHocr,
  }) async {
    if (arguments is! Map) {
      throw PlatformException(
        code: 'INVALID_ARGUMENTS',
        message: 'Arguments were invalid or could not be parsed.',
      );
    }

    final params = Map<String, dynamic>.from(arguments);
    final engine = params['engine']?.toString().toLowerCase();
    if (engine == 'vision') {
      throw PlatformException(
        code: 'UNSUPPORTED_ENGINE',
        message:
            'Apple Vision engine is only supported on iOS. Use OCREngine.tesseract or OCREngine.defaultEngine on Web.',
      );
    }

    final rawImagePath = params['imagePath']?.toString().trim() ?? '';
    if (rawImagePath.isEmpty) {
      throw PlatformException(
        code: 'MISSING_PARAMS',
        message: "Required parameter 'imagePath' is missing.",
      );
    }

    final rawLanguage = params['language']?.toString().trim() ?? '';
    final language = rawLanguage.isEmpty ? 'eng' : rawLanguage;

    final rawOptions = params['options'];
    final options =
        rawOptions is Map ? Map<String, dynamic>.from(rawOptions) : null;

    final rawTessData = params['tessData']?.toString().trim();
    if (rawTessData == null || rawTessData.isEmpty) {
      await _verifyBundledTrainedData(language);
    }

    final langPath = TesseractWebHelper.resolveLangPath(
      baseUri: Uri.base,
      overridePath: rawTessData,
    );
    final oemConfig = TesseractWebHelper.resolveOem(options);
    final gzip = TesseractWebHelper.resolveGzip(options);
    final runtimeOptions = TesseractWebHelper.filterRuntimeOptions(options);

    final JSAny imageInput = await _resolveImageInput(rawImagePath);

    await _ensureTesseractLoaded();

    final tesseractObj = globalContext['Tesseract'] as JSObject?;
    if (tesseractObj == null) {
      throw PlatformException(
        code: 'TESSERACT_JS_NOT_AVAILABLE',
        message: 'window.Tesseract is not available after script load.',
      );
    }

    final workerOptions = <String, Object?>{
      'langPath': langPath,
      'gzip': gzip,
      'legacyCore': oemConfig.useLegacy,
      'legacyLang': oemConfig.useLegacy,
      'workerPath': workerUrl,
      'corePath': coreUrl,
      'workerBlobURL': false,
    }.jsify()!;

    JSObject? worker;
    try {
      final workerPromise = tesseractObj.callMethodVarArgs<JSPromise<JSObject>>(
        'createWorker'.toJS,
        <JSAny?>[
          language.toJS,
          oemConfig.oem.toJS,
          workerOptions,
        ],
      );
      worker = await workerPromise.toDart;

      if (runtimeOptions.isNotEmpty) {
        final setParamsPromise = worker.callMethodVarArgs<JSPromise<JSAny?>>(
          'setParameters'.toJS,
          <JSAny?>[runtimeOptions.jsify()!],
        );
        await setParamsPromise.toDart;
      }

      final outputOptions = <String, Object?>{
        'text': !isHocr,
        'hocr': isHocr,
      }.jsify()!;

      final recognizePromise = worker.callMethodVarArgs<JSPromise<JSObject>>(
        'recognize'.toJS,
        <JSAny?>[
          imageInput,
          <String, Object?>{}.jsify()!,
          outputOptions,
        ],
      );
      final resultObj = await recognizePromise.toDart;
      final dataObj = resultObj['data'] as JSObject?;
      final rawField =
          dataObj == null ? null : (isHocr ? dataObj['hocr'] : dataObj['text']);
      final extracted = rawField as JSString?;
      return extracted?.toDart ?? '';
    } catch (error) {
      if (error is PlatformException) rethrow;
      throw PlatformException(
        code: 'OCR_PROCESS_ERROR',
        message: 'Tesseract.js OCR failed: $error',
      );
    } finally {
      if (worker != null) {
        try {
          await worker.callMethod<JSPromise<JSAny?>>('terminate'.toJS).toDart;
        } catch (_) {
          // Ignore worker cleanup errors.
        }
      }
    }
  }

  Future<void> _verifyBundledTrainedData(String language) async {
    final languageParts = language
        .split('+')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    if (languageParts.isEmpty) return;

    try {
      final configRaw =
          await rootBundle.loadString('assets/tessdata_config.json');
      final configJson = jsonDecode(configRaw) as Map<String, dynamic>;
      final files = (configJson['files'] as List<dynamic>? ?? const <dynamic>[])
          .map((e) => e.toString())
          .toSet();
      final missing = languageParts
          .where((part) => !files.contains('$part.traineddata'))
          .map((part) => '$part.traineddata')
          .toList();
      if (missing.isNotEmpty) {
        throw PlatformException(
          code: 'TESSDATA_NOT_FOUND',
          message:
              'Missing traineddata file(s) ${missing.join(', ')} in assets/tessdata_config.json. Bundle them in assets/tessdata/ and declare them in tessdata_config.json.',
        );
      }
    } catch (error) {
      if (error is PlatformException) rethrow;
      throw PlatformException(
        code: 'TESSDATA_NOT_FOUND',
        message:
            'Could not load assets/tessdata_config.json ($error). Ensure tessdata assets are declared in pubspec.yaml or pass OCRConfig(tessDataPath: ...).',
      );
    }
  }

  Future<JSAny> _resolveImageInput(String imagePath) async {
    if (TesseractWebHelper.isDirectWebImageInput(imagePath)) {
      return imagePath.toJS;
    }

    try {
      final ByteData data = await rootBundle.load(imagePath);
      final Uint8List bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      return bytes.toJS;
    } catch (_) {
      return Uri.base.resolve(imagePath).toString().toJS;
    }
  }

  Future<void> _ensureTesseractLoaded() async {
    final existing = globalContext['Tesseract'];
    if (existing != null && !existing.isUndefinedOrNull) {
      return;
    }

    if (_scriptLoadCompleter != null) {
      return _scriptLoadCompleter!.future;
    }

    final completer = Completer<void>();
    _scriptLoadCompleter = completer;

    final doc = globalContext['document'] as JSObject;
    final script = doc.callMethod<JSObject>(
      'createElement'.toJS,
      'script'.toJS,
    );
    script.setProperty('src'.toJS, _scriptUrl());
    // Pin the exact self-hosted build bytes.
    script.setProperty('integrity'.toJS, tesseractJsSRI.toJS);
    script.setProperty('crossOrigin'.toJS, 'anonymous'.toJS);
    script.setProperty('async'.toJS, true.toJS);
    script.setProperty(
      'onload'.toJS,
      ((JSAny? _) {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }).toJS,
    );
    script.setProperty(
      'onerror'.toJS,
      ((JSAny? _) {
        _scriptLoadCompleter = null;
        if (!completer.isCompleted) {
          completer.completeError(
            PlatformException(
              code: 'TESSERACT_JS_LOAD_FAILED',
              message:
                  'Failed to load tesseract.js from $tesseractJsUrl. Ensure web/tesseract assets are deployed with the web build.',
            ),
          );
        }
      }).toJS,
    );

    final target = (doc['head'] ?? doc['documentElement']) as JSObject;
    target.callMethod<JSAny?>('appendChild'.toJS, script);

    return completer.future;
  }
}
