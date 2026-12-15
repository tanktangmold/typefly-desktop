import AppKit
import AVFoundation
import Speech

/// 按住右 ⌥ 说话：苹果本机语音识别（声音不出这台 Mac），边说边出字、给波浪用的音量。
/// 用户 12-15：「大部分 AI 的用户喜欢用语音输入……Windows 加 H 不好用……说完自动帮我把坑坑洼洼、停顿优化」
/// 录音只在内存里，不存文件；识别出的字不写日志（只写时长、字数）。
@MainActor
final class VoiceInput {
    static let shared = VoiceInput()

    enum Failure: Error {
        case noMicrophone       // 没给麦克风权限
        case noSpeech           // 没给语音识别权限
        case notOnDevice        // 这种语言本机识别不了（要在系统设置里加听写语言）
        case audio              // 麦克风开不起来
    }

    private(set) var isListening = false
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var finished: ((String) -> Void)?
    private var startedAt = Date()

    /// 边说边出的字、音量（0…1）
    var onPartial: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?

    /// 输入语言 → 识别用的地区
    static func locale(for language: String) -> Locale {
        let map = ["zh": "zh-CN", "zh-Hant": "zh-TW", "ja": "ja-JP", "en": "en-US", "ko": "ko-KR", "ru": "ru-RU",
                   "vi": "vi-VN", "th": "th-TH", "es": "es-ES", "fr": "fr-FR", "de": "de-DE", "pt": "pt-BR"]
        return Locale(identifier: map[language] ?? language)
    }

    /// 这种输入语言能不能在本机识别（系统设置 › 键盘 › 听写 里加过这种语言才行）
    static func onDevice(_ language: String) -> Bool {
        SFSpeechRecognizer(locale: locale(for: language))?.supportsOnDeviceRecognition ?? false
    }

    /// 要权限（第一次会弹系统的框）。都有了才回 nil
    static func ensurePermissions() async -> Failure? {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return .noMicrophone }
        default: return .noMicrophone
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return nil
        case .notDetermined:
            let s = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
            return s == .authorized ? nil : .noSpeech
        default: return .noSpeech
        }
    }

    /// 开始听（权限要先有）
    func start(language: String) throws {
        stopAudio()
        guard let recognizer = SFSpeechRecognizer(locale: Self.locale(for: language)),
              recognizer.supportsOnDeviceRecognition else { throw Failure.notOnDevice }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true          // 声音不出这台 Mac
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if Prefs.voiceVocabulary { request.contextualStrings = VoiceVocabulary.words(language: language) }   // 偏向用户常用的词
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.audio }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = Self.level(buffer)
            Task { @MainActor in self?.onLevel?(level) }
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw Failure.audio }
        latest = ""
        self.engine = engine
        self.request = request
        isListening = true
        startedAt = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = result?.isFinal == true || error != nil
            Task { @MainActor in
                guard let self else { return }
                if let text { self.latest = text; self.onPartial?(text) }
                if done { self.complete() }
            }
        }
    }

    /// 松开：不再收声音，等识别收尾（最多 3 秒）后回最后的字（没说话就是空串）
    func finish(_ done: @escaping (String) -> Void) {
        guard isListening else { done(""); return }
        finished = done
        stopAudio()
        request?.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.complete() }
    }

    /// Esc、按了别的键：不要了
    func cancel() {
        finished = nil
        task?.cancel()
        stopAudio()
        reset()
    }

    private func complete() {
        guard let done = finished else { return }
        finished = nil
        let text = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        DebugLog.write("按住说话：\(String(format: "%.1f", Date().timeIntervalSince(startedAt))) 秒，\(text.count) 个字")
        task?.cancel()
        reset()
        done(text)
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    private func reset() {
        isListening = false
        task = nil
        request = nil
        onPartial = nil
        onLevel = nil
    }

    /// 这一小段声音有多响（0…1，给波浪用）
    nonisolated static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        let db = 20 * log10(max(rms, 0.000_01))             // 约 -100…0
        return min(max((db + 55) / 45, 0), 1)                 // -55 dB 以下算安静
    }

    /// 开发用：识别一个声音文件（不用麦克风），测本机识别好不好
    static func recognizeFile(_ url: URL, language: String, vocabulary: [String] = []) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale(for: language)),
              recognizer.supportsOnDeviceRecognition else { throw Failure.notOnDevice }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        return try await withCheckedThrowingContinuation { c in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error { resumed = true; c.resume(throwing: error); return }
                if let result, result.isFinal { resumed = true; c.resume(returning: result.bestTranscription.formattedString) }
            }
        }
    }

    static func message(_ f: Failure) -> String {
        switch f {
        case .noMicrophone: return String(localized: "要麦克风权限：系统设置 › 隐私与安全性 › 麦克风，打开「自由输入法 Typefly」")
        case .noSpeech: return String(localized: "要语音识别权限：系统设置 › 隐私与安全性 › 语音识别，打开「自由输入法 Typefly」")
        case .notOnDevice: return String(localized: "这种语言还不能在本机识别：系统设置 › 键盘 › 听写，加上这种语言")
        case .audio: return String(localized: "麦克风开不起来，看看是不是被别的 App 占着")
        }
    }
}
