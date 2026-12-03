//
//  ImmersiveView.swift
//  MindBoard
//

import SwiftUI
import RealityKit
import ARKit

struct ImmersiveView: View {
    @Environment(AppModel.self) private var appModel

    @State private var rootEntity = Entity()
    @State private var overlayEntity: ModelEntity?
    @State private var worldTracker = WorldTrackingProvider()

    @State private var dragStart: SIMD3<Float>?
    @State private var scaleStart: SIMD3<Float>?
    @State private var rotationStart: simd_quatf?

    // 左手でつまんで上下に動かし、濃さを変える操作の状態
    @State private var handPinchStartY: Float?
    @State private var handPinchStartOpacity: Float?

    /// 左手を 1m 上げたときの濃さの増え方（約20cmで最小から最大まで）
    private static let opacityPerMeter: Float = 4.5
    private static let hudName = "OpacityHUD"

    var body: some View {
        RealityView { content, attachments in
            content.add(rootEntity)
            if let hud = attachments.entity(for: Self.hudName) {
                hud.name = Self.hudName
                hud.isEnabled = false
                hud.components.set(BillboardComponent())
                rootEntity.addChild(hud)
            }
        } attachments: {
            Attachment(id: Self.hudName) {
                OpacityHUD(opacity: appModel.overlayOpacity)
            }
        }
        .task(id: appModel.selectedImage?.id) {
            await rebuildOverlay()
        }
        .task {
            await runPlaneDetection()
        }
        .task {
            await runHandTracking()
        }
        .onChange(of: appModel.overlayOpacity) { _, newValue in
            overlayEntity?.components.set(OpacityComponent(opacity: newValue))
        }
        .onChange(of: appModel.pendingSnap) { _, isPending in
            guard isPending else { return }
            snapToBestPlane()
            appModel.pendingSnap = false
        }
        .onChange(of: appModel.isLocked) { _, locked in
            applyLockState(locked)
            if !locked { endHandPinch() }
        }
        .onChange(of: appModel.isRollLocked) { _, rollLocked in
            // 傾きを固定にしたら、今の画像もまっすぐに戻す
            guard rollLocked, let entity = overlayEntity,
                  let upright = Self.uprightOrientation(from: entity.orientation) else { return }
            entity.orientation = upright
        }
        .gesture(dragGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(rotateGesture)
    }

    private func runPlaneDetection() async {
        let session = ARKitSession()
        let provider = PlaneDetectionProvider(alignments: [.vertical])
        do {
            try await session.run([provider, worldTracker])
            for await update in provider.anchorUpdates {
                let anchor = update.anchor
                switch update.event {
                case .added, .updated:
                    appModel.detectedPlanes[anchor.id] = PlaneSnapshot(
                        id: anchor.id,
                        transform: anchor.originFromAnchorTransform,
                        extent: SIMD2(
                            anchor.geometry.extent.width,
                            anchor.geometry.extent.height
                        )
                    )
                case .removed:
                    appModel.detectedPlanes.removeValue(forKey: anchor.id)
                }
            }
        } catch {
            print("ARKit plane detection failed: \(error)")
        }
    }

    // MARK: - 左手で濃さを変える

    /// 左手の親指と人差し指をつまんだまま上下に動かすと、画像の濃さが変わる。
    /// 右手（チョーク）とは関係なく、固定モードのときだけ働く。
    /// （固定していないと、画像を見ながら左手でつまんだときに画像まで動いてしまうため）
    private func runHandTracking() async {
        guard HandTrackingProvider.isSupported else { return }
        let session = ARKitSession()
        let provider = HandTrackingProvider()
        do {
            try await session.run([provider])
        } catch {
            print("ARKit hand tracking failed: \(error)")
            return
        }
        for await update in provider.anchorUpdates {
            handleLeftHand(update.anchor)
        }
    }

    private func handleLeftHand(_ anchor: HandAnchor) {
        guard anchor.chirality == .left else { return }
        guard appModel.isLocked, overlayEntity != nil, anchor.isTracked,
              let skeleton = anchor.handSkeleton else {
            endHandPinch()
            return
        }
        let thumb = skeleton.joint(.thumbTip)
        let index = skeleton.joint(.indexFingerTip)
        guard thumb.isTracked, index.isTracked else {
            endHandPinch()
            return
        }
        let origin = anchor.originFromAnchorTransform
        let thumbPos = Self.position(of: origin * thumb.anchorFromJointTransform)
        let indexPos = Self.position(of: origin * index.anchorFromJointTransform)
        let distance = simd_distance(thumbPos, indexPos)
        let pinchPoint = (thumbPos + indexPos) / 2

        if let startY = handPinchStartY, let startOpacity = handPinchStartOpacity {
            // 指が離れたら終わり（つまみ始めより広い閾値で、ちらつきを防ぐ）
            guard distance < 0.035 else {
                endHandPinch()
                return
            }
            let value = startOpacity + (pinchPoint.y - startY) * Self.opacityPerMeter
            appModel.overlayOpacity = value.clamped(to: AppModel.opacityRange)
            showHUD(near: pinchPoint)
        } else if distance < 0.015 {
            handPinchStartY = pinchPoint.y
            handPinchStartOpacity = appModel.overlayOpacity
            showHUD(near: pinchPoint)
        }
    }

    private func endHandPinch() {
        guard handPinchStartY != nil else { return }
        handPinchStartY = nil
        handPinchStartOpacity = nil
        rootEntity.findEntity(named: Self.hudName)?.isEnabled = false
    }

    private func showHUD(near point: SIMD3<Float>) {
        guard let hud = rootEntity.findEntity(named: Self.hudName) else { return }
        hud.setPosition(point + SIMD3<Float>(0, 0.07, 0), relativeTo: nil)
        hud.isEnabled = true
    }

    private static func position(of m: simd_float4x4) -> SIMD3<Float> {
        SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    // MARK: - 配置

    private func snapToBestPlane() {
        guard let entity = overlayEntity, let plane = appModel.bestVerticalPlane else { return }
        let wallPos = Transform(matrix: plane.transform).translation
        let anchorRot = Transform(matrix: plane.transform).rotation
        let userPos = currentHeadPosition()
        let toUser = userPos - wallPos
        guard simd_length(toUser) > 0.001 else { return }

        // The wall's normal is the anchor-local axis most parallel to (user - wall).
        // This is robust to whichever axis ARKit uses for the plane normal.
        let candidates = [
            anchorRot.act(SIMD3<Float>(1, 0, 0)),
            anchorRot.act(SIMD3<Float>(0, 1, 0)),
            anchorRot.act(SIMD3<Float>(0, 0, 1)),
        ]
        let dirToUser = simd_normalize(toUser)
        let bestIdx = candidates
            .enumerated()
            .max(by: { abs(simd_dot($0.element, dirToUser)) < abs(simd_dot($1.element, dirToUser)) })!
            .offset
        var outward = candidates[bestIdx]
        if simd_dot(outward, toUser) < 0 { outward = -outward }

        // Build image-facing rotation: keep upright in world, normal = outward.
        let worldUp = SIMD3<Float>(0, 1, 0)
        var up = worldUp - simd_dot(worldUp, outward) * outward
        let upLen = simd_length(up)
        guard upLen > 0.001 else { return }
        up /= upLen
        let right = simd_normalize(simd_cross(up, outward))
        let basis = simd_float3x3(columns: (right, up, outward))
        let rotation = simd_quatf(basis)

        let offset: Float = 0.01  // 1cm toward user to avoid z-fighting
        entity.setPosition(wallPos + outward * offset, relativeTo: nil)
        entity.setOrientation(rotation, relativeTo: nil)
    }

    private func currentHeadPosition() -> SIMD3<Float> {
        guard let anchor = worldTracker.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()) else {
            return .zero
        }
        return Transform(matrix: anchor.originFromAnchorTransform).translation
    }

    private func rebuildOverlay() async {
        overlayEntity?.removeFromParent()
        overlayEntity = nil

        guard let image = appModel.selectedImage else { return }
        guard let texture = try? await TextureResource(contentsOf: image.url) else { return }

        let aspect = Float(texture.width) / Float(texture.height)
        let widthMeters: Float = 0.9
        let heightMeters = widthMeters / max(aspect, 0.0001)

        let mesh = MeshResource.generatePlane(width: widthMeters, height: heightMeters)
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        // PNG の透明部分を透明として描く（既定の .opaque だとアルファが無視され、
        // 透明部分の RGB がそのまま板状に表示されてしまう）
        material.blending = .transparent(opacity: .init(scale: 1.0))

        let entity = ModelEntity(mesh: mesh, materials: [material])
        entity.name = "BlackboardOverlay"
        entity.position = [0, 1.4, -1.2]
        entity.components.set(OpacityComponent(opacity: appModel.overlayOpacity))
        entity.components.set(HoverEffectComponent())
        entity.generateCollisionShapes(recursive: false)

        rootEntity.addChild(entity)
        overlayEntity = entity
        applyLockState(appModel.isLocked)
    }

    private func applyLockState(_ locked: Bool) {
        guard let entity = overlayEntity else { return }
        if locked {
            entity.components.remove(InputTargetComponent.self)
        } else {
            entity.components.set(InputTargetComponent(allowedInputTypes: .indirect))
        }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .targetedToAnyEntity()
            .onChanged { value in
                let entity = value.entity
                if dragStart == nil { dragStart = entity.position }
                let translation = value.convert(
                    value.translation3D, from: .local, to: .scene
                )
                entity.position = dragStart! + SIMD3<Float>(translation)
            }
            .onEnded { _ in dragStart = nil }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .targetedToAnyEntity()
            .onChanged { value in
                let entity = value.entity
                if scaleStart == nil { scaleStart = entity.scale }
                let factor = Float(value.magnification).clamped(to: 0.2...5.0)
                entity.scale = scaleStart! * factor
            }
            .onEnded { _ in scaleStart = nil }
    }

    private var rotateGesture: some Gesture {
        RotateGesture3D()
            .targetedToAnyEntity()
            .onChanged { value in
                let entity = value.entity
                if rotationStart == nil { rotationStart = entity.orientation }
                // Gesture-space axes are flipped on X and Z relative to scene space.
                // Without this, rotation appears reversed to the user.
                let axis = SIMD3<Float>(
                    -Float(value.rotation.axis.x),
                     Float(value.rotation.axis.y),
                    -Float(value.rotation.axis.z)
                )
                let angle = Float(value.rotation.angle.radians)
                let delta = simd_quatf(angle: angle, axis: axis)
                let rotated = delta * rotationStart!
                if appModel.isRollLocked {
                    // 傾き（画像の面の中での回転）だけを取り除き、常に正立させる。
                    // 画像が真上・真下を向くような角度では、向きを変えずに止める
                    if let upright = Self.uprightOrientation(from: rotated) {
                        entity.orientation = upright
                    }
                } else {
                    entity.orientation = rotated
                }
            }
            .onEnded { _ in rotationStart = nil }
    }
}

extension ImmersiveView {
    /// 画像の面の向き（法線 = ローカル +Z）はそのままにして、
    /// 画像の上方向をワールドの上方向にそろえた向きを返す（snapToBestPlane と同じ作り方）
    static func uprightOrientation(from q: simd_quatf) -> simd_quatf? {
        let normal = simd_normalize(q.act(SIMD3<Float>(0, 0, 1)))
        let worldUp = SIMD3<Float>(0, 1, 0)
        var up = worldUp - simd_dot(worldUp, normal) * normal
        let upLen = simd_length(up)
        guard upLen > 0.05 else { return nil }
        up /= upLen
        let right = simd_normalize(simd_cross(up, normal))
        return simd_quatf(simd_float3x3(columns: (right, up, normal)))
    }
}

/// 左手でつまんでいる間だけ、手の上に出る濃さの表示
private struct OpacityHUD: View {
    let opacity: Float

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "chevron.up")
            Text("濃さ \(Int((opacity * 100).rounded()))%")
                .font(.title3.monospacedDigit())
            Image(systemName: "chevron.down")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassBackgroundEffect()
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
