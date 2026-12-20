import Cocoa
import FlutterMacOS
import Vision

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.setContentSize(NSSize(width: 1280, height: 820))
    self.minSize = NSSize(width: 720, height: 560)
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    let ocrChannel = FlutterMethodChannel(
      name: "forevernote/ocr",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    ocrChannel.setMethodCallHandler { call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let arguments = call.arguments as? [String: Any],
        let typedData = arguments["bytes"] as? FlutterStandardTypedData
      else {
        result(FlutterError(code: "invalid_args", message: "Missing image bytes", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        guard
          let image = NSImage(data: typedData.data),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["pt-BR", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
          try handler.perform([request])
          let text = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
          DispatchQueue.main.async { result(text) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "ocr_failed", message: error.localizedDescription, details: nil))
          }
        }
      }
    }

    var activeBookmarks: [String: URL] = [:]
    let bookmarkChannel = FlutterMethodChannel(
      name: "forevernote/folder_bookmark",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    bookmarkChannel.setMethodCallHandler { call, result in
      guard let arguments = call.arguments as? [String: Any] else {
        if call.method == "stopAccess" {
          result(nil)
        } else {
          result(FlutterError(code: "invalid_args", message: "Missing arguments", details: nil))
        }
        return
      }
      switch call.method {
      case "createBookmark":
        guard let path = arguments["path"] as? String else {
          result(FlutterError(code: "invalid_args", message: "Missing path", details: nil))
          return
        }
        do {
          let url = URL(fileURLWithPath: path)
          let data = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
          )
          result(data.base64EncodedString())
        } catch {
          result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
        }
      case "startAccess":
        guard
          let bookmark = arguments["bookmark"] as? String,
          let data = Data(base64Encoded: bookmark)
        else {
          result(FlutterError(code: "invalid_args", message: "Missing bookmark", details: nil))
          return
        }
        do {
          var stale = false
          let url = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
          )
          _ = url.startAccessingSecurityScopedResource()
          activeBookmarks[bookmark] = url
          result(url.path)
        } catch {
          result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
        }
      case "stopAccess":
        if let bookmark = arguments["bookmark"] as? String,
           let url = activeBookmarks.removeValue(forKey: bookmark) {
          url.stopAccessingSecurityScopedResource()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
