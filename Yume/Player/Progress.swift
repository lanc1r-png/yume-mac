import SwiftUI
import YumeCore
import AVKit
import AVFoundation
import Foundation
import WebKit
import Security
import Network
import Combine
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import PhotosUI
#if os(macOS)
import AppKit
#endif

// MARK: - Прогресс просмотра
typealias WatchProgress = YumeCore.WatchProgress

@MainActor
final class ProgressStore: ObservableObject {
    static let shared = ProgressStore()
    private(set) var items: [String: WatchProgress] = [:]
    private let key = "progress.v1"
    private var writesBlocked = false

    init() {
        if let d = UserDefaults.standard.data(forKey: key) {
            do {
                items = try JSONDecoder().decode([String: WatchProgress].self, from: d)
            } catch {
                // Keep undecodable legacy history untouched until an explicit reset.
                writesBlocked = true
            }
        }
        // Do not automatically delete old resume positions before cross-device migration.
    }

    func clear() {
        objectWillChange.send()
        writesBlocked = false
        dirty = false
        items = [:]
        UserDefaults.standard.removeObject(forKey: key)
    }

    var continuityWritable: Bool { !writesBlocked }

    func importContinuity(_ id: Int, _ incoming: WatchProgress) {
        guard !writesBlocked, !BackupManager.didRestore, !BackupManager.isRestoring else { return }
        let old = items[String(id)]
        var next = old.map { $0.updated > incoming.updated ? $0 : incoming } ?? incoming
        next.everFinished = old?.finished == true || incoming.finished
        guard old != next else { return }
        objectWillChange.send()
        items[String(id)] = next
        save()
    }

    func get(_ id: Int) -> WatchProgress? { items[String(id)] }
    func position(_ id: Int) -> Double { items[String(id)]?.position ?? 0 }

    func opened(_ id: Int) {
        if items[String(id)] == nil {
            objectWillChange.send()
            items[String(id)] = WatchProgress(position: 0, duration: 0, updated: Date())
            save()
        }
    }

    func update(_ id: Int, position: Double, duration: Double) {
        let old = items[String(id)]
        guard let new = WatchProgress.updating(old, position: position, duration: duration) else { return }
        // перерисовываем экраны только при заметных изменениях, а не каждые 5 секунд
        if old == nil || old?.finished != new.finished || abs((old?.position ?? 0) - new.position) >= 30 {
            objectWillChange.send()
        }
        items[String(id)] = new
        if new.finished && !(old?.finished ?? false) { ActivityStore.shared.addEpisode() }
        save()
    }

    private var dirty = false
    private var lastSave = Date.distantPast

    private func save() {
        dirty = true
        if Date().timeIntervalSince(lastSave) >= 20 { flush() }
    }

    /// Записывает накопленное на диск (вызывается при сворачивании и выходе из плеера).
    func flush() {
        guard dirty, !writesBlocked, !BackupManager.didRestore else { return }
        if let d = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(d, forKey: key)
            dirty = false
            lastSave = Date()
        }
    }
}

func formatTime(_ t: Double) -> String { WatchProgress.timeLabel(t) }
