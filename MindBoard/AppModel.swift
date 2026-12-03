//
//  AppModel.swift
//  MindBoard
//

import Foundation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    let immersiveSpaceID = "BlackboardOverlay"

    enum ImmersiveSpaceState {
        case closed
        case inTransition
        case open
    }

    let library = ImageLibrary()
    var selectedImageID: SavedImage.ID?
    var immersiveSpaceState: ImmersiveSpaceState = .closed
    var overlayOpacity: Float = 0.45
    /// 画像の濃さ（overlayOpacity）の範囲。スライダーと左手の操作で共通に使う
    static let opacityRange: ClosedRange<Float> = 0.1...1.0

    var detectedPlanes: [UUID: PlaneSnapshot] = [:]
    var pendingSnap: Bool = false
    var isLocked: Bool = false
    /// 傾き（画像の右や左を上げる向きの回転）を止める。回転は左右・上下の向きだけになる
    var isRollLocked: Bool = true

    var selectedImage: SavedImage? {
        guard let id = selectedImageID else { return nil }
        return library.images.first { $0.id == id }
    }

    var bestVerticalPlane: PlaneSnapshot? {
        detectedPlanes.values.max { $0.area < $1.area }
    }
}

struct PlaneSnapshot {
    let id: UUID
    let transform: simd_float4x4
    let extent: SIMD2<Float>
    var area: Float { extent.x * extent.y }
}

// MARK: - Image library

struct SavedImage: Identifiable, Hashable, Sendable {
    let id: UUID
    let url: URL
    let displayName: String
}

@MainActor
@Observable
final class ImageLibrary {
    private(set) var images: [SavedImage] = []

    private let directoryURL: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("MindBoardImages", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func load() async {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.creationDateKey]
        ) else {
            images = []
            return
        }
        images = contents
            .filter { ["png", "jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { a, b in
                let ad = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let bd = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return ad > bd
            }
            .map { url in
                let stem = url.deletingPathExtension().lastPathComponent
                let id = UUID(uuidString: stem) ?? UUID()
                return SavedImage(id: id, url: url, displayName: stem)
            }
    }

    @discardableResult
    func add(data: Data) async throws -> SavedImage {
        let id = UUID()
        let ext = Self.inferExtension(from: data) ?? "png"
        let url = directoryURL.appendingPathComponent("\(id.uuidString).\(ext)")
        try data.write(to: url, options: .atomic)
        let saved = SavedImage(id: id, url: url, displayName: id.uuidString)
        images.insert(saved, at: 0)
        return saved
    }

    func delete(_ image: SavedImage) throws {
        try FileManager.default.removeItem(at: image.url)
        images.removeAll { $0.id == image.id }
    }

    private static func inferExtension(from data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return "heic"
        }
        return nil
    }
}
