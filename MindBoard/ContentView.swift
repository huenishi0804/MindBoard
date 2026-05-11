//
//  ContentView.swift
//  MindBoard
//

import SwiftUI
import PhotosUI

struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        @Bindable var appModel = appModel

        NavigationStack {
            Group {
                if appModel.library.images.isEmpty {
                    ContentUnavailableView {
                        Label("画像がありません", systemImage: "photo.on.rectangle")
                    } description: {
                        Text("左上の追加ボタンから、なぞりたい画像を取り込んでください。")
                    }
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 160), spacing: 16)],
                            spacing: 16
                        ) {
                            ForEach(appModel.library.images) { image in
                                ImageCell(
                                    image: image,
                                    isSelected: appModel.selectedImageID == image.id
                                )
                                .onTapGesture {
                                    appModel.selectedImageID = image.id
                                }
                                .contextMenu {
                                    Button("削除", role: .destructive) {
                                        try? appModel.library.delete(image)
                                        if appModel.selectedImageID == image.id {
                                            appModel.selectedImageID = nil
                                        }
                                    }
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("MindBoard")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("追加", systemImage: "plus")
                    }
                }
            }
            .ornament(attachmentAnchor: .scene(.bottom)) {
                controlPanel
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassBackgroundEffect()
            }
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    _ = try? await appModel.library.add(data: data)
                }
                pickerItem = nil
            }
        }
    }

    private var controlPanel: some View {
        @Bindable var appModel = appModel
        return HStack(spacing: 20) {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled")
                    .foregroundStyle(.secondary)
                Slider(value: $appModel.overlayOpacity, in: 0.15...0.95)
                    .frame(width: 220)
                Image(systemName: "circle.fill")
                    .foregroundStyle(.secondary)
            }

            Divider().frame(height: 24)

            Button {
                appModel.pendingSnap = true
            } label: {
                Label("黒板にスナップ", systemImage: "rectangle.dashed")
            }
            .disabled(
                appModel.immersiveSpaceState != .open
                || appModel.selectedImage == nil
                || appModel.detectedPlanes.isEmpty
                || appModel.isLocked
            )

            Divider().frame(height: 24)

            Button {
                appModel.isLocked.toggle()
            } label: {
                Label(
                    appModel.isLocked ? "固定解除" : "固定",
                    systemImage: appModel.isLocked ? "lock.fill" : "lock.open"
                )
            }
            .disabled(
                appModel.immersiveSpaceState != .open
                || appModel.selectedImage == nil
            )

            Divider().frame(height: 24)

            Button {
                Task { await toggleImmersive() }
            } label: {
                Label(
                    appModel.immersiveSpaceState == .open ? "黒板から外す" : "黒板に重ねる",
                    systemImage: appModel.immersiveSpaceState == .open
                        ? "rectangle.slash"
                        : "rectangle.on.rectangle.angled"
                )
            }
            .disabled(
                (appModel.selectedImage == nil && appModel.immersiveSpaceState != .open)
                || appModel.immersiveSpaceState == .inTransition
            )
        }
    }

    private func toggleImmersive() async {
        switch appModel.immersiveSpaceState {
        case .closed:
            appModel.immersiveSpaceState = .inTransition
            switch await openImmersiveSpace(id: appModel.immersiveSpaceID) {
            case .opened:
                break
            case .userCancelled, .error:
                fallthrough
            @unknown default:
                appModel.immersiveSpaceState = .closed
            }
        case .open:
            appModel.immersiveSpaceState = .inTransition
            await dismissImmersiveSpace()
        case .inTransition:
            break
        }
    }
}

private struct ImageCell: View {
    let image: SavedImage
    let isSelected: Bool

    var body: some View {
        AsyncImage(url: image.url) { phase in
            switch phase {
            case .empty:
                ProgressView()
            case .success(let img):
                img.resizable().scaledToFit()
            case .failure:
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            @unknown default:
                Color.gray.opacity(0.2)
            }
        }
        .frame(height: 150)
        .frame(maxWidth: .infinity)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
        )
        .hoverEffect()
    }
}
