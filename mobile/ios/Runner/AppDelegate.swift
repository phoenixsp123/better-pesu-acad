import Flutter
import UIKit
import PDFKit
import Speech
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var speechBridge: BetterPesuSpeechBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let registrar = self.registrar(forPlugin: "BetterPesuPdfBridge") {
      let pdfChannel = FlutterMethodChannel(
        name: "com.betterpesu/pdf",
        binaryMessenger: registrar.messenger()
      )
      pdfChannel.setMethodCallHandler { call, result in
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "getPageCount":
          guard let path = args["path"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Missing path", details: nil))
            return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            let url = URL(fileURLWithPath: path)
            let count = PDFDocument(url: url)?.pageCount ?? 0
            DispatchQueue.main.async { result(count) }
          }

        case "renderPage":
          guard let path = args["path"] as? String,
                let pageIndex = args["pageIndex"] as? Int else {
            result(FlutterError(code: "INVALID_ARGS", message: "Missing path or pageIndex", details: nil))
            return
          }
          let targetWidth = (args["width"] as? Double) ?? 1200.0
          DispatchQueue.global(qos: .userInitiated).async {
            let url = URL(fileURLWithPath: path)
            guard let doc = PDFDocument(url: url),
                  pageIndex >= 0,
                  pageIndex < doc.pageCount,
                  let page = doc.page(at: pageIndex) else {
              DispatchQueue.main.async { result(nil) }
              return
            }
            let bounds = page.bounds(for: .mediaBox)
            let safeW = max(1.0, bounds.width)
            let safeH = max(1.0, bounds.height)
            let scale = CGFloat(targetWidth) / safeW
            let outSize = CGSize(width: safeW * scale, height: safeH * scale)

            let renderer = UIGraphicsImageRenderer(size: outSize)
            let img = renderer.image { ctx in
              UIColor.white.set()
              ctx.fill(CGRect(origin: .zero, size: outSize))
              ctx.cgContext.translateBy(x: 0, y: outSize.height)
              ctx.cgContext.scaleBy(x: scale, y: -scale)
              ctx.cgContext.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
              page.draw(with: .mediaBox, to: ctx.cgContext)
            }
            let data = img.pngData()
            DispatchQueue.main.async {
              if let data = data {
                result(FlutterStandardTypedData(bytes: data))
              } else {
                result(nil)
              }
            }
          }

        case "extractText":
          guard let path = args["path"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Missing path", details: nil))
            return
          }
          DispatchQueue.global(qos: .utility).async {
            let url = URL(fileURLWithPath: path)
            guard let doc = PDFDocument(url: url) else {
              DispatchQueue.main.async { result([]) }
              return
            }
            var pages: [[String: Any]] = []
            for i in 0..<doc.pageCount {
              if let txt = doc.page(at: i)?.string {
                let trimmed = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                  pages.append(["page": i + 1, "text": trimmed])
                }
              }
            }
            DispatchQueue.main.async { result(pages) }
          }

        case "shareFile":
          guard let path = args["path"] as? String else {
            result(false)
            return
          }
          let url = URL(fileURLWithPath: path)
          guard FileManager.default.fileExists(atPath: path) else {
            result(false)
            return
          }
          DispatchQueue.main.async {
            let rootVc = UIApplication.shared.connectedScenes
              .compactMap { $0 as? UIWindowScene }
              .flatMap { $0.windows }
              .first(where: { $0.isKeyWindow })?
              .rootViewController
            guard let vc = rootVc else {
              result(false)
              return
            }
            let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let popover = av.popoverPresentationController {
              popover.sourceView = vc.view
              popover.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 0, height: 0)
              popover.permittedArrowDirections = []
            }
            vc.present(av, animated: true)
            result(true)
          }

        default:
          result(FlutterMethodNotImplemented)
        }
      }

      let speechChannel = FlutterMethodChannel(
        name: "com.betterpesu/speech",
        binaryMessenger: registrar.messenger()
      )
      let bridge = BetterPesuSpeechBridge(channel: speechChannel)
      self.speechBridge = bridge
      speechChannel.setMethodCallHandler { [weak bridge] call, result in
        bridge?.handle(call: call, result: result)
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

private final class BetterPesuSpeechBridge: NSObject {
  private let channel: FlutterMethodChannel
  private let audioEngine = AVAudioEngine()
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var latestTranscript = ""
  private var isListening = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startListening":
      startListening(result: result)
    case "stopListening":
      stopListening(result: result)
    case "cancelListening":
      cleanup()
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startListening(result: @escaping FlutterResult) {
    SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
      guard let self = self else { return }
      guard authStatus == .authorized else {
        DispatchQueue.main.async {
          result(FlutterError(code: "SPEECH_DENIED", message: "Speech recognition permission denied.", details: nil))
        }
        return
      }
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          guard granted else {
            result(FlutterError(code: "MIC_DENIED", message: "Microphone permission denied.", details: nil))
            return
          }
          do {
            try self.beginSession()
            result(true)
          } catch {
            self.cleanup()
            result(FlutterError(code: "SPEECH_INIT_ERROR", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
  }

  private func beginSession() throws {
    cleanup()
    guard let recognizer = speechRecognizer, recognizer.isAvailable else {
      throw NSError(domain: "BetterPesuSpeech", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognizer unavailable on this device."])
    }

    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement, options: .duckOthers)
    try session.setActive(true, options: .notifyOthersOnDeactivation)

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    self.recognitionRequest = request
    self.latestTranscript = ""
    self.isListening = true

    let inputNode = audioEngine.inputNode
    let recordingFormat = inputNode.outputFormat(forBus: 0)
    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
      request.append(buffer)
    }

    audioEngine.prepare()
    try audioEngine.start()

    recognitionTask = recognizer.recognitionTask(with: request) { [weak self] res, err in
      guard let self = self else { return }
      if let res = res {
        let txt = res.bestTranscription.formattedString
        self.latestTranscript = txt
        DispatchQueue.main.async {
          self.channel.invokeMethod("onResult", arguments: [
            "text": txt,
            "isFinal": res.isFinal
          ])
        }
      }
      if err != nil || (res?.isFinal ?? false) {
        self.cleanup()
      }
    }
  }

  private func stopListening(result: @escaping FlutterResult) {
    let text = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    cleanup()
    result(text)
  }

  private func cleanup() {
    if audioEngine.isRunning {
      audioEngine.stop()
    }
    audioEngine.inputNode.removeTap(onBus: 0)
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
    isListening = false
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
