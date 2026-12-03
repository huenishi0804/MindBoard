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
    @State private var imagePendingDeletion: SavedImage?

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
                                    Button("削除", systemImage: "trash", role: .destructive) {
                                        imagePendingDeletion = image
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        imagePendingDeletion = appModel.selectedImage
                    } label: {
                        Label("選んだ画像を削除", systemImage: "trash")
                    }
                    .disabled(appModel.selectedImage == nil)
                    .help("選んでいる画像をアプリから削除")
                }
            }
            .confirmationDialog(
                "この画像を削除しますか？",
                isPresented: Binding(
                    get: { imagePendingDeletion != nil },
                    set: { if !$0 { imagePendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: imagePendingDeletion
            ) { image in
                Button("削除", role: .destructive) {
                    delete(image)
                }
                Button("キャンセル", role: .cancel) {}
            } message: { _ in
                Text("アプリに取り込んだ画像だけを削除します。写真アプリの元の画像は消えません。黒板に表示中の画像なら、表示も消えます。")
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
                Slider(value: $appModel.overlayOpacity, in: AppModel.opacityRange)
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

            Toggle(isOn: $appModel.isRollLocked) {
                Label("傾きを固定", systemImage: "level")
            }
            .toggleStyle(.button)
            .disabled(appModel.isLocked)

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

    private func delete(_ image: SavedImage) {
        if appModel.selectedImageID == image.id {
            appModel.selectedImageID = nil
        }
        try? appModel.library.delete(image)
        imagePendingDeletion = nil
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
