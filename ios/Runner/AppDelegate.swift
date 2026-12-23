import Flutter
import UIKit
import UserNotifications
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var shareChannel: FlutterMethodChannel?
  private var pendingSharedText: String?

  private func extractCaptureText(from url: URL) -> String? {
    guard url.scheme == "forevernote", url.host == "capture" else { return nil }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let items = components?.queryItems ?? []
    func value(_ names: [String]) -> String? {
      for name in names {
        if let value = items.first(where: { $0.name == name })?.value?
          .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
          return value
        }
      }
      return nil
    }
    let text = value(["captureText", "text"])
    let source = value(["captureUrl", "url"])
    let title = value(["captureTitle", "title"])
    if let text = text {
      return [title, text, source].compactMap { $0 }.joined(separator: "\n")
    }
    return source
  }

  @discardableResult
  func handleCaptureUrl(_ url: URL) -> Bool {
    guard let text = extractCaptureText(from: url) else { return false }
    if let channel = shareChannel {
      channel.invokeMethod("onSharedText", arguments: text)
    } else {
      pendingSharedText = text
    }
    return true
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleCaptureUrl(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    shareChannel = FlutterMethodChannel(
      name: "forevernote/share_target",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    shareChannel?.setMethodCallHandler { [weak self] call, result in
      if call.method == "getSharedText" {
        let text = self?.pendingSharedText
        self?.pendingSharedText = nil
        result(text)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let ocrChannel = FlutterMethodChannel(
      name: "forevernote/ocr",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    ocrChannel.setMethodCallHandler { call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let arguments = call.arguments as? [String: Any],
        let typedData = arguments["bytes"] as? FlutterStandardTypedData,
        let image = UIImage(data: typedData.data),
        let cgImage = image.cgImage
      else {
        result(FlutterError(code: "invalid_args", message: "Missing image bytes", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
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
  }
}
