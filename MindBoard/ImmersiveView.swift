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

    var body: some View {
        RealityView { content in
            content.add(rootEntity)
        }
        .task(id: appModel.selectedImage?.id) {
            await rebuildOverlay()
        }
        .task {
            await runPlaneDetection()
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
                entity.orientation = delta * rotationStart!
            }
            .onEnded { _ in rotationStart = nil }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
