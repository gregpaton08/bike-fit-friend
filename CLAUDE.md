# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project status

The app is implemented (all six plan phases are code-complete; on-device validation is still pending — see `plan.md` §7). `plan.md` remains the authoritative design document and should be kept in sync with whatever is actually built (update it as decisions change, don't let it drift into fiction).

Layout: an Xcode project (`Bike Fit Friend.xcodeproj`, Xcode 16+ file-system-synchronized groups — new files in the source folders are picked up automatically, no pbxproj editing needed). App sources live in `Bike Fit Friend/` grouped by module (`Core/`, `Analysis/`, `Capture/`, `Setup/`, `Sensors/`, `Storage/`, `Playback/`, `Export/`, `Views/`); unit tests in `Bike Fit FriendTests/`. The Swift module name is `Bike_Fit_Friend`.

Build settings to be aware of: Swift 6.2 toolchain in Swift-5 language mode with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` — everything is implicitly `@MainActor` unless marked `nonisolated`. All pure-logic types (analysis, codecs, capture pipeline) are explicitly `nonisolated`; keep that convention.

Build / test from the CLI:

```sh
xcodebuild -project "Bike Fit Friend.xcodeproj" -scheme "Bike Fit Friend" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcodebuild -project "Bike Fit Friend.xcodeproj" -scheme "Bike Fit Friend" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:"Bike Fit FriendTests" test
```

## What this project is

BikeFit is a planned iOS 17+ app (Swift/SwiftUI) that turns an iPhone on a tripod into a bike fitting tool. It uses Apple's Vision framework (`VNDetectHumanBodyPoseRequest`) to detect body landmarks on-device while a rider pedals on an indoor trainer, computes joint angles from three camera positions (side, front, rear), and recommends fit adjustments (saddle height/setback, reach, etc.) against established target ranges. Everything runs on-device — no server, no accounts, no cloud sync, no third-party dependencies, no ML training.

## Key architectural decisions (see `plan.md` for full detail)

- **Pipeline:** `AVCaptureSession` (60fps) → `VNDetectHumanBodyPoseRequest` on a background queue → confidence filtering + near-side selection → One Euro filter smoothing → either live angle overlay (main actor, `@Observable`) or recorded landmark time series for offline analysis (§3.1, §3.3).
- **Module boundaries** (`CaptureService`, `PoseEstimator`, `LandmarkSmoother`, `AngleEngine`, `StrokeAnalyzer`, `SetupAssistant`, `SensorService`, `RecommendationEngine`, `SessionStore`, `PlaybackAnalyzer`, `ComparisonEngine`, `ExportService`) are laid out in §3.2 — preserve this separation of concerns rather than collapsing logic into views.
- **Threading:** camera/Vision work never touches the main thread; smoothed landmarks/angles are published to the main actor for UI. Offline analysis of recorded sessions runs as a `Task` using `AVAssetReader` (not `AVAssetImageGenerator`, which is too slow for every-frame extraction).
- **Data model:** SwiftData for `FitSession`/`BikeProfile` records, but per-frame landmark series and sensor telemetry are stored as binary sidecar files next to the video, not as SwiftData rows (§3.4) — a single session's landmark series is ~51k floats.
- **Angle math:** joint angles computed via `atan2(cross(v1,v2), dot(v1,v2))` on vectors from the joint to its two neighboring landmarks (§5.3); torso/pelvis angles are measured against true horizontal, which is only valid because the setup assistant enforces camera roll ≈ 0 before recording.
- **Stroke segmentation without a crank sensor:** ankle-Y position is periodic with the pedal stroke; peak detection on that series (after smoothing/detrending) yields BDC/TDC frames and cadence (§5.4).
- **Pixel-to-mm scaling:** derived by fitting a circle to the ankle's path (diameter = 2 × user-entered crank length) in the side view; front/rear views derive scale from the side-session scale or another reference dimension (§5.6).
- **Setup assistant is load-bearing, not cosmetic:** CoreMotion-based level (roll/pitch) plus a visual axle-alignment guide for yaw are first-class pre-recording steps, because camera misalignment is called out as the highest-likelihood source of skewed measurements (§4, §9).
- **Bluetooth sensors are fully optional:** power/cadence/HR via standard BLE GATT services (Cycling Power 0x1818, Heart Rate 0x180D, CSC 0x1816), no vendor SDKs. Every recording/analysis flow must work with zero, one, or all sensors connected (§5.8).
- **Rear view is the main technical risk:** Vision's pose model is weakest on back-facing bodies. Plan is to rely on hip/shoulder landmarks only, apply aggressive confidence filtering, and evaluate `VNDetectHumanBodyPose3DRequest` as a fallback — this should be validated early (§5.1, §9).

## Build/test notes

- Requires a physical iPhone for any Vision pose work — the simulator's pose detection is not meaningful for testing.
- Testing: Swift Testing (`@Test`/`#expect`) in `Bike Fit FriendTests/` covers the analysis core (`Geo`, `OneEuroFilter`, `StrokeAnalyzer`, `LiveStrokeCounter`, `CircleFit`, `SidecarCodec`, `SessionAnalyzer`, `RecommendationEngine`, `ComparisonEngine`). The golden-file rig is `SyntheticRider` in `SessionAnalyzerTests.swift`: a deterministic side-view rider with two-link-IK leg kinematics, so every reported angle has a computable ground truth. XCTest/XCUITest remain for UI automation.
- **Angle math runs in pixel space, never on raw normalized coordinates.** Vision's normalized coords are anisotropic (x/width vs. y/height) and skew any angle not near 0°/180°. Convert with `FrameLandmarks.scaled(x:y:)` / `LandmarkSeries.pixelSpace(width:height:)` before calling `AngleEngine`.
- No package manager / dependency list since there are no third-party dependencies by design (§8).

## Implementation sequencing

`plan.md` §7 lays out six phases: (1) pose proof-of-concept, (2) side-view record & analyze end-to-end, (3) setup assistant & recommendations, (4) front & rear views, (5) longitudinal tracking & export, (6) Bluetooth sensor sync. The side view is built first and fully proven (recording, stroke segmentation, scaling, scrubber) because front/rear are designed as additive strategy layers on that same pipeline — don't build front/rear-specific infrastructure before the side-view pipeline is solid. Phase 6 (BLE sensors) only depends on the Phase 2 recording pipeline and can be pulled earlier if needed.
