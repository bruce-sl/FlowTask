import Foundation
import AVFoundation
import UIKit
import UserNotifications

struct CustomSound: Identifiable, Codable, Hashable {
    let fileName: String
    let displayName: String
    var id: String { fileName }
}

/// 提醒音库：系统默认 / 无声音 / 用户自选音频，外加触感反馈开关。
final class SoundLibrary: ObservableObject {
    static let shared = SoundLibrary()

    @Published private(set) var sounds: [CustomSound] = []
    @Published var selectedKind: String {
        didSet { UserDefaults.standard.set(selectedKind, forKey: Kind.key) }
    }
    @Published var selectedSoundName: String {
        didSet { UserDefaults.standard.set(selectedSoundName, forKey: Name.key) }
    }
    @Published var hapticsEnabled: Bool {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: Haptic.key) }
    }

    private enum Kind { static let key = "flowtask.soundKind" }
    private enum Name { static let key = "flowtask.soundName" }
    private enum Haptic { static let key = "flowtask.hapticsEnabled" }
    private enum SoundsKey { static let key = "flowtask.customSounds" }

    private let fileManager = FileManager.default

    private var soundsDirectory: URL {
        let base = fileManager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Sounds", isDirectory: true)
    }

    init() {
        selectedKind = UserDefaults.standard.string(forKey: Kind.key) ?? "system"
        selectedSoundName = UserDefaults.standard.string(forKey: Name.key) ?? ""
        // 没存过值时默认开启：触感是拖放、完成等操作的辅助反馈，
        // 新装用户不该因为默认关闭而以为功能没生效；想关可以在设置里随时关掉。
        hapticsEnabled = UserDefaults.standard.object(forKey: Haptic.key) as? Bool ?? true
        if let data = UserDefaults.standard.data(forKey: SoundsKey.key),
           let stored = try? JSONDecoder().decode([CustomSound].self, from: data) {
            sounds = stored.filter { fileManager.fileExists(atPath: soundsDirectory.appendingPathComponent($0.fileName).path) }
        }
        createSoundsDirectory()
        cleanMissingFiles()
    }

    var selectedSound: UNNotificationSound? {
        switch selectedKind {
        case "none":
            return nil
        case "custom":
            guard !selectedSoundName.isEmpty,
                  fileManager.fileExists(atPath: soundsDirectory.appendingPathComponent(selectedSoundName).path) else {
                return .default
            }
            return UNNotificationSound(named: UNNotificationSoundName(rawValue: selectedSoundName))
        default:
            return .default
        }
    }

    /// 导入用户自选音频。系统通知仅支持应用沙盒 Library/Sounds 中的 caf / wav / aiff，
    /// 因此这里统一转码为 16bit PCM CAF。
    @discardableResult
    func importSound(from url: URL) async -> CustomSound? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        createSoundsDirectory()
        let base = url.deletingPathExtension().lastPathComponent
        let fileName = "\(UUID().uuidString)-\(base).caf"
        let destination = soundsDirectory.appendingPathComponent(fileName)

        do {
            let source = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: source.processingFormat.sampleRate,
                AVNumberOfChannelsKey: source.processingFormat.channelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false
            ]
            let output = try AVAudioFile(
                forWriting: destination,
                settings: settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: source.processingFormat,
                frameCapacity: AVAudioFrameCount(source.length)
            ) else { return nil }
            try source.read(into: buffer, frameCount: AVAudioFrameCount(source.length))
            try output.write(from: buffer)
        } catch {
            let allowed = ["caf", "wav", "aiff", "aif"]
            guard allowed.contains(url.pathExtension.lowercased()),
                  let data = try? Data(contentsOf: url),
                  (try? data.write(to: destination)) != nil else { return nil }
        }

        let sound = CustomSound(fileName: fileName, displayName: base)
        sounds.append(sound)
        persist()
        selectedSoundName = fileName
        selectedKind = "custom"
        return sound
    }

    func deleteSound(_ sound: CustomSound) {
        try? fileManager.removeItem(at: soundsDirectory.appendingPathComponent(sound.fileName))
        sounds.removeAll { $0.fileName == sound.fileName }
        if selectedSoundName == sound.fileName {
            selectedSoundName = sounds.first?.fileName ?? ""
            if selectedSoundName.isEmpty { selectedKind = "system" }
        }
        persist()
    }

    func soundName(_ fileName: String) -> String {
        sounds.first { $0.fileName == fileName }?.displayName ?? "自选音频"
    }

    private func createSoundsDirectory() {
        guard !fileManager.fileExists(atPath: soundsDirectory.path) else { return }
        try? fileManager.createDirectory(at: soundsDirectory, withIntermediateDirectories: true)
    }

    private func cleanMissingFiles() {
        let valid = sounds.filter {
            fileManager.fileExists(atPath: soundsDirectory.appendingPathComponent($0.fileName).path)
        }
        if valid.count != sounds.count {
            sounds = valid
            persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(sounds) else { return }
        UserDefaults.standard.set(data, forKey: SoundsKey.key)
    }
}

extension SoundLibrary {
    /// 一次性的界面触感（面板弹出、批量栏升起这类）：
    /// 临时生成反馈器、不做常驻 `prepare()`，避免像之前的拖拽震动那样抢占 Taptic Engine。
    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .soft) {
        guard shared.hapticsEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
}
