# BikeFit — iOS Bike Fitting App
## Design Document & Implementation Plan

**Platform:** iOS 17+ (iPhone), Swift + SwiftUI
**Core technology:** Apple Vision framework human body pose detection, on-device, no server
**Use case:** Phone on tripod films rider on indoor trainer (or outdoors, static); app measures joint angles and body movement from three camera positions and guides fit adjustments over time.

---

## 1. Product Overview

### 1.1 What the app does

BikeFit turns an iPhone on a tripod into a bike fitting tool. The rider records short clips of themselves pedaling from three positions — side, front, and rear — and the app:

1. Detects body landmarks on every frame using Apple's Vision framework
2. Computes fit-relevant joint angles and movement metrics
3. Compares measurements against established fit target ranges
4. Recommends concrete adjustments ("saddle likely 5–10mm too low")
5. Tracks sessions over time so adjustments can be validated (before/after comparison, discomfort correlation)

### 1.2 What the app deliberately does NOT do (v1)

- Aero / CdA estimation
- Multi-camera 3D reconstruction
- Automatic bike component detection
- Outdoor/moving capture (static trainer assumed)
- Cloud sync, accounts, or server-side processing (everything on-device)

### 1.3 The three views and what each measures

| View | Camera position | Primary measurements | Primary fit questions |
|---|---|---|---|
| **Side** | Perpendicular to bike, hip height, ~2–3m away | Knee extension/flexion, hip angle, torso angle, elbow angle, ankle angle, KOPS setback | Saddle height, saddle setback, reach, drop |
| **Front** | Directly ahead of bike, handlebar height | Lateral knee tracking path, left/right asymmetry | Cleat position, stance width, hip stability |
| **Rear** | Directly behind bike, saddle height | Hip rocking amplitude, pelvis tilt oscillation, shoulder line stability | Saddle height (too high), pelvic stability |

---

## 2. Fit Metrics Reference

These are the measurements the app computes and the target ranges used for recommendations. Ranges are starting heuristics from mainstream fitting practice (Retül/Bike Fit literature); they should be presented as guidance, not gospel, and tuned as the app matures.

### 2.1 Side view angles

| Metric | Definition | Target range | Fault indication |
|---|---|---|---|
| Knee extension at BDC | Hip–knee–ankle angle at bottom dead center | 140–150° (30–40° flexion) | <140°: saddle too low. >150°: saddle too high |
| Knee flexion at TDC | Hip–knee–ankle angle at top dead center | ~110–115° | Very closed: saddle too low or crank too long |
| Hip angle (closed, at TDC) | Shoulder–hip–knee angle at top of stroke | ~45–55° (position dependent) | Too closed: reach/drop too aggressive, impinges breathing/power |
| Torso angle | Shoulder–hip line vs. horizontal | ~40–45° endurance; 30–40° aggressive | Steep: too upright; shallow without flexibility: strain |
| Elbow angle | Shoulder–elbow–wrist | ~150–160° (slight bend) | Locked (~180°): reach too long; very bent: reach too short |
| ~~Ankle angle range~~ | ~~Shank–foot angle through stroke~~ | — | **Dropped in implementation:** Vision's 19-landmark body pose has no foot/toe landmark, so a shank–foot angle cannot be computed (same limitation already noted for cleat analysis in §10) |
| KOPS setback | Knee landmark horizontal offset from pedal spindle at 3 o'clock crank | Knee over/near spindle | Reference measurement; contested as a rule, expected by users |

### 2.2 Front view metrics

| Metric | Definition | Good | Fault indication |
|---|---|---|---|
| Knee lateral path | X-trace of knee landmark per stroke, plotted as path envelope | Tight vertical ellipse | C-shape / inward dive at top: cleat, stance width, hip stability |
| Max lateral deviation | Peak knee X deviation from mean, per stroke (mm after scaling) | Small, symmetric | Large or one-sided deviation |
| L/R asymmetry | Difference between left and right knee path envelopes | Minimal | Leg length discrepancy, cleat asymmetry, injury compensation |

### 2.3 Rear view metrics

| Metric | Definition | Good | Fault indication |
|---|---|---|---|
| Hip rocking amplitude | Peak-to-peak vertical oscillation of L/R hip landmarks, per stroke (mm after scaling) | Minimal | Rocking: saddle too high (reaching for pedals) |
| Pelvis tilt oscillation | Angle of hip–hip line vs. horizontal, oscillation range per stroke | < ~3–4° | Rhythmic tilt synced to stroke: overreach |
| Shoulder line stability | Same computation on shoulder–shoulder line | Stable | Rocking propagating upward |

### 2.4 Derived/shared metrics

- **Cadence:** derived from ankle-Y periodicity (stroke period → rpm). Displayed live and stored per session; sessions should be recorded at a standardized cadence/effort (~90rpm moderate) for comparability.
- **Pixel-to-mm scale factor:** derived from crank length (see §5.6). Enables all lateral/vertical deviation metrics in real millimeters and saddle recommendations in mm.
- **Sensor telemetry (optional):** power (W), sensor cadence (rpm), and heart rate (bpm) streamed over Bluetooth LE from a power meter / trainer and HR monitor (see §5.8). Overlaid on live view and recorded video, stored per session. Sensor cadence also cross-validates the vision-derived cadence, and power/HR make sessions comparable ("all sessions at ~200W") — fit angles shift with effort.

---

## 3. Architecture

### 3.1 High-level pipeline

```
AVCaptureSession (60fps, landscape)
        │  CMSampleBuffer per frame
        ▼
Vision: VNDetectHumanBodyPoseRequest        (background queue)
        │  19 landmarks + per-joint confidence
        ▼
Landmark filter (confidence threshold, near-side selection)
        ▼
Temporal smoothing (One Euro filter per landmark)
        ▼
        ├──► Live mode: angle computation → SwiftUI/Canvas overlay (skeleton + readouts)
        │                                        ▲
        │            CoreBluetooth SensorService ┘ (power / cadence / HR stream,
        │            timestamped, merged into overlay + recording)
        │
        └──► Record mode: landmark time series + sensor telemetry persisted with video
                    │
                    ▼
             Offline analysis pass
             ├─ Ankle-Y peak detection → stroke segmentation, BDC/TDC frames, cadence
             ├─ Per-stroke angle extrema (view-mode specific metric set)
             ├─ Aggregation across strokes (mean, range, asymmetry)
             └─ Recommendation engine (targets vs. measured → adjustment suggestions)
                    │
                    ▼
             SwiftData session record + results UI
```

### 3.2 Module breakdown

| Module | Responsibility | Key APIs |
|---|---|---|
| `CaptureService` | Camera session lifecycle, 60fps configuration, frame delivery | AVFoundation: `AVCaptureSession`, `AVCaptureVideoDataOutput` |
| `PoseEstimator` | Vision requests, landmark extraction, confidence filtering | Vision: `VNDetectHumanBodyPoseRequest` (evaluate `VNDetectHumanBodyPose3DRequest` as fallback for rear view) |
| `LandmarkSmoother` | One Euro filter per landmark; jitter suppression | Custom (~100 LOC) |
| `AngleEngine` | Joint angle math (atan2 vector angles), per-view metric definitions | Custom |
| `StrokeAnalyzer` | Ankle-Y peak detection, BDC/TDC/3-o'clock frame identification, cadence | Custom (peak detection over time series) |
| `SetupAssistant` | Bubble level (roll/pitch), axle-alignment yaw guide, view-specific setup checklist | CoreMotion: `CMMotionManager` |
| `SensorService` | BLE scan/pair/reconnect for power meter, trainer, and HR strap; decode standard GATT services; timestamped telemetry stream | CoreBluetooth: Cycling Power Service (0x1818), Heart Rate Service (0x180D), CSC (0x1816) |
| `RecommendationEngine` | Target ranges, measured → adjustment mapping, mm conversion via scale factor | Custom rules |
| `SessionStore` | Persistence: sessions, metrics, video refs, adjustment notes, discomfort tags | SwiftData |
| `PlaybackAnalyzer` | Frame scrubber, per-frame overlay rendering on recorded video | AVFoundation: `AVPlayer`, `AVAssetImageGenerator` |
| `ComparisonEngine` | Before/after session diffing, ghost overlay alignment | Custom |
| `ExportService` | Annotated video export, one-page summary PDF | AVFoundation composition, PDFKit |

### 3.3 Threading model

- Camera frames arrive on a dedicated `AVCaptureVideoDataOutput` queue.
- Vision requests run on that queue (or a serial background queue); never the main thread.
- Smoothed landmarks + computed angles published to the main actor via an `AsyncStream` or `@Observable` model for UI rendering.
- Offline analysis of recorded sessions runs as a `Task` with progress reporting; frame extraction via `AVAssetReader` for full-rate processing (not `AVAssetImageGenerator`, which is too slow for every-frame work).

### 3.4 Data model (SwiftData)

```
FitSession
├─ id, date, viewMode (side|front|rear), duration
├─ cadence (avg rpm), strokeCount
├─ videoURL (local file reference)
├─ landmarkSeries (compressed per-frame landmark data, stored as binary blob or sidecar file)
├─ telemetrySeries (timestamped power/cadence/HR samples, same sidecar approach)
├─ avgPower, avgHR (session summary, nullable if no sensors)
├─ metrics: [MetricResult]           // name, mean, min, max, perStroke values
├─ adjustmentNote: String?           // "saddle +5mm", entered by user
├─ discomfortTags: [DiscomfortTag]   // numbHands, kneePainAnterior, saddleDiscomfort, lowerBack, ...
├─ bikeProfile → BikeProfile
└─ scaleFactor (px/mm), crankLengthMM

BikeProfile
├─ name ("Trek Madone"), crankLengthMM (172.5), notes
└─ sessions: [FitSession]

FullFitReport (optional grouping)
└─ sideSession, frontSession, rearSession → combined summary
```

Landmark series storage note: 19 landmarks × (x, y, confidence) × 60fps × 15s ≈ 51k floats per session — store as a compact binary sidecar file next to the video, not as SwiftData rows.

---

## 4. Setup Assistance (Camera Positioning)

Accurate 2D angle measurement demands correct camera placement. The setup flow runs before every recording and adapts to the selected view mode.

### 4.1 Level indicator (roll + pitch) — CoreMotion

- `CMMotionManager.deviceMotion` at 100Hz provides fused attitude.
- **Roll:** rotating horizon line / bubble level. Target: within ±1°.
- **Pitch:** center-the-dot indicator (like the built-in Camera app's overhead level). Target: within ±1° of level (camera axis horizontal).
- Snap-to-green with haptic (`UINotificationFeedbackGenerator`) when both axes are in tolerance.
- Rationale: pitch tilt foreshortens vertical distances and skews sagittal angles; roll tilt rotates the reference horizontal used for torso angle.

### 4.2 Yaw (panning) calibration — visual axle-alignment guide

The IMU cannot know the bike's orientation, so yaw is calibrated visually against the bike itself.

**Side view:**
- Overlay a horizontal guide line on the camera preview.
- Instruction: position and pan the camera so **both wheel axles sit on the guide line** and the frame's head tube and seat tube appear maximally "open" (not overlapping themselves).
- Secondary check: front and rear axle should be at similar apparent height; a large height difference indicates yaw rotation.

**Front / rear view:**
- Overlay a vertical centerline.
- Instruction: align the head tube (front) or seat tube + rear tire (rear) on the centerline; handlebar ends (front view) should sit on a horizontal guide at equal heights.
- Yaw precision matters less for front/rear (measurements are lateral deviations, not sagittal angles), but centering keeps left/right measurements symmetric.

### 4.3 View-specific setup checklists

Presented as a short interactive checklist before recording:

- **Side:** camera at hip height, 2–3m away, level green, axles on guide, rider fully in frame at both TDC and BDC, good lighting on rider, form-fitting clothing recommended.
- **Front:** camera at handlebar height, directly ahead, centerline aligned, both knees visible through full stroke.
- **Rear:** camera at saddle height, directly behind, centerline on seat tube, hips and shoulders in frame.

---

## 5. Analysis Details

### 5.1 Pose detection

- `VNDetectHumanBodyPoseRequest` per frame → 19 `VNHumanBodyPoseObservation.JointName` landmarks with normalized coordinates + confidence.
- **Confidence filtering:** discard landmarks below ~0.3 confidence; a metric is only reported for a frame when all its constituent landmarks pass.
- **Near-side selection (side view):** the far leg is frequently occluded/confused. Determine near side once per session (from setup: user states which side faces camera, or infer from average confidence) and compute side-view angles only from near-side landmarks.
- **Rear view caveat:** pose models are weakest on back-facing bodies. Mitigations: rely on hips/shoulders only (torso landmarks are the most robust from behind), aggressive confidence filtering, and evaluate `VNDetectHumanBodyPose3DRequest` (iOS 17+) as an alternative if 2D confidence is poor in testing. Test this early — it is the main model-quality risk.

### 5.2 Smoothing

- **One Euro filter** per landmark coordinate (cutoff tuned so ~90rpm pedal motion passes but frame jitter is suppressed). Raw Vision landmarks flicker ±several pixels frame-to-frame; unfiltered angle readouts flicker ±5°, which destroys user trust.
- Live mode uses the causal One Euro filter; offline analysis may use a zero-lag forward-backward pass for better accuracy.

### 5.3 Angle computation

For joint angle at B formed by A–B–C:

```
v1 = A − B;  v2 = C − B
angle = atan2(cross(v1, v2), dot(v1, v2))   // signed, degrees
```

Torso and pelvis-line angles are computed against the true horizontal (valid because the level enforced camera roll ≈ 0).

**Implementation note:** all angle math runs on pixel coordinates, never on Vision's raw normalized coordinates — those are anisotropic (x/width vs. y/height) and skew any angle not near 0°/180° (a 42° torso reads ~58° on a 16:9 frame). Landmarks are stored normalized and converted via `LandmarkSeries.pixelSpace(width:height:)` before angle/distance computation.

### 5.4 Stroke segmentation (no crank sensor needed)

- The ankle landmark's Y position is periodic with the pedal stroke.
- Offline: band-pass / detrend the ankle-Y series, run peak detection → minima = BDC frames, maxima = TDC frames; ankle-X maxima = 3 o'clock (forward horizontal) crank position for KOPS.
- Stroke period → cadence. Require ≥ 8–10 complete strokes per session for stable statistics.
- Live mode: lightweight rolling min/max tracker approximates BDC/TDC in real time for live extrema readouts.

### 5.5 Aggregation & recommendation engine

- Per stroke, extract each metric at its defining frame (e.g., knee extension at BDC).
- Report mean ± range across strokes; flag high inter-stroke variance (unstable position or noisy detection).
- Rules map measured vs. target to adjustments, e.g.:
  - Knee extension mean < 140° → "Saddle likely too low. Estimated raise: X mm" (degrees→mm conversion uses leg geometry from the scale factor; start with ~2–3mm per degree heuristic, refine with testing).
  - Hip rocking amplitude > threshold (rear view) → "Saddle may be too high — cross-check knee extension from a side session."
- Recommendations always shown with the measured value, target range, and confidence caveat. Frame as guidance: comfort and symptoms outrank textbook angles.

### 5.6 Pixel-to-mm scaling

- User enters **crank length** (e.g., 172.5mm) in the bike profile.
- The ankle landmark traces a circle of diameter = 2 × crank length; fit a circle to the ankle path (side view) → px/mm scale factor. Implemented as a Kåsa least-squares fit on the **raw** (unsmoothed) ankle points — smoothing attenuates the circle radius, while the fit averages jitter out. The fit is rejected (session falls back to px units) when the RMS residual exceeds 15% of the radius.
- Front/rear views: implemented via an optional **rider hip width** field on the bike profile as the reference dimension (median hip-to-hip pixel distance ÷ entered width). Without it, front/rear distance metrics are reported in px and mm-based target judgments are suppressed.
- Enables: hip rocking in mm, knee deviation in mm, saddle adjustments in mm.

### 5.7 Discomfort tagging

- Pre-session checklist: numb hands, anterior knee pain, lateral/posterior knee pain, saddle discomfort, lower back pain, neck/shoulder pain, foot hot spots — plus free-text note.
- Stored per session; history view correlates symptom disappearance with adjustments ("knee pain resolved after saddle +5mm on 3/14").
- Philosophy surfaced in UI: fit changes should chase symptoms and comfort, not just target angles.

### 5.8 Bluetooth sensor sync (power, cadence, heart rate)

**Purpose:** overlay live effort data on the video, standardize session effort for comparability, and cross-validate vision-derived cadence.

**Protocols — all standard BLE GATT services, no vendor SDKs needed:**

| Service | UUID | Data | Typical devices |
|---|---|---|---|
| Cycling Power | 0x1818 | Instantaneous power (W); many meters also report crank cadence via crank revolution data | Power meter pedals (e.g., Assioma), smart trainers (e.g., Kickr) |
| Heart Rate | 0x180D | HR (bpm) | Chest straps, optical armbands |
| Cycling Speed & Cadence | 0x1816 | Crank/wheel revolutions | Standalone cadence sensors (fallback) |

Notes:
- The Kickr broadcasts Cycling Power over BLE, and Assioma pedals do as well — either works as the power/cadence source; let the user pick when both are visible. (One BLE quirk: some sensors allow only one concurrent BLE connection, so if TrainerRoad is connected to a sensor via BLE, the app may not see it — Assiomas and the Kickr support multiple BLE connections on recent firmware, but surface a clear "sensor busy?" hint in the pairing UI.)
- Cadence from the power meter's crank revolution data is authoritative; use it to validate/replace vision-derived cadence when present.

**`SensorService` design:**
- CoreBluetooth central: scan filtered by service UUIDs, remember paired peripherals (persist identifiers per bike profile), auto-reconnect on session start.
- Decode notifications → timestamped samples (`CLOCK_MONOTONIC`-based timestamps aligned with frame capture timestamps so telemetry maps onto exact video frames).
- Publish an `AsyncStream<TelemetrySample>`; consumers: live overlay, session recorder.
- Graceful degradation: sensors are optional — every flow works with zero, one, or all sensors connected. Show connection state chips in the recording UI.
- Sample rates differ (power ~1Hz, HR ~1Hz, video 60fps): hold last-known value per channel for overlay; store raw samples with timestamps for accurate export.

**Overlay & analysis integration:**
- Live mode and recorded playback show a data strip (power / cadence / HR) alongside angle readouts.
- Frame scrubber shows telemetry at the scrubbed timestamp.
- Session summary records avg/max power and HR; comparison view warns when comparing sessions recorded at substantially different power (angles aren't comparable across big effort differences).
- Annotated video export burns the data strip in.

---

## 6. User Experience Flows

### 6.1 Recording flow (guided)

1. Select bike profile + view mode (Side / Front / Rear).
2. Setup assistant: level indicators + yaw alignment guide + checklist → all green.
3. Sensors auto-reconnect (paired power meter / HR strap); connection chips show status. Optional — recording proceeds without them.
4. Optional discomfort check-in.
5. Tap record → countdown (10s, configurable) so rider can mount.
6. App detects pedaling start (ankle-Y becomes periodic), then records N complete strokes (default 15), then auto-stops.
7. Analysis runs with progress indicator → results screen.

### 6.2 Results screen (per session)

- Headline metrics vs. target ranges (colored in/below/above range).
- Recommendation cards with concrete adjustments.
- **Frame scrubber:** scrub the recorded video with skeleton overlay, live per-frame angle readouts, and the power/cadence/HR data strip at the scrubbed timestamp; buttons to jump to BDC / TDC / 3-o'clock frames. This is the trust feature — every reported number is verifiable by eye.
- Session effort summary (avg power, avg HR) when sensors were connected.
- Front view: knee path envelope plot (X–Y trace over strokes, L/R side by side).
- Rear view: hip-Y oscillation chart + pelvis tilt trace (Swift Charts).
- Add adjustment note ("raised saddle 5mm") — becomes the label for before/after comparison.

### 6.3 Comparison flow

- Pick any two sessions (same view mode) → side-by-side or ghost-overlay playback, stroke-aligned via BDC frames.
- Delta table: each metric A → B with change highlighted.
- Timeline/history view: metric trends across all sessions, annotated with adjustment notes and discomfort tags — the "fit log."

### 6.4 Full fit session

- Wizard records all three views in sequence (side → front → rear) and produces a combined one-page report: knee extension, knee tracking, hip stability, with all recommendations in one place.

### 6.5 Export

- Annotated video clip (skeleton + angle overlays burned in) via AVFoundation composition.
- One-page PDF summary: measured angles, targets, deltas vs. previous session, recommendations — shareable with a professional fitter.

---

## 7. Implementation Plan

> **Status (2026-07-08):** all six phases are code-complete — the checkboxes below track code existing, not exit criteria. Every exit criterion that needs a physical iPhone (live pose on the Kickr, rear-view confidence evaluation, real BLE sensors, before/after validation) is still unverified: Vision pose is not meaningful in the simulator. The analysis core is verified by unit tests against synthetic kinematic fixtures instead (`Bike Fit FriendTests`). The §5.1 rear-view risk (and the potential `VNDetectHumanBodyPose3DRequest` fallback) remains open until tested on-device.

### Phase 1 — Pose proof of concept (~1 weekend)

**Goal: de-risk the core technology.**

- [x] SwiftUI app skeleton, camera permission handling
- [x] `CaptureService`: AVCaptureSession at 60fps landscape, frame delivery
- [x] `PoseEstimator`: `VNDetectHumanBodyPoseRequest` on background queue
- [x] Live skeleton overlay (Canvas): joints + bones drawn over camera preview
- [x] `AngleEngine` with one metric: live knee angle readout
- [x] One Euro smoothing on landmarks

**Exit criteria:** stable, smooth live knee-angle readout while pedaling on the Kickr. Verify rear-view pose confidence here too (main model risk — see §5.1).

### Phase 2 — Side view: record & analyze

**Goal: the saddle-height workflow, end to end.**

- [x] Record mode: video capture + synchronized landmark series persistence (binary sidecar)
- [x] `StrokeAnalyzer`: ankle-Y peak detection, BDC/TDC/3-o'clock frames, cadence
- [x] Full offline analysis: all side-view metrics, per-stroke extrema, aggregation
- [x] Results screen v1: metrics vs. targets
- [x] Frame scrubber with per-frame skeleton + angle overlay
- [x] SwiftData `SessionStore`: sessions, bike profiles
- [x] Pixel-to-mm scaling from crank length (ankle-circle fit)
- [x] Guided recording flow: countdown, pedaling auto-detect, auto-stop after N strokes

**Exit criteria:** record a side session, get knee extension mean over ≥10 strokes, scrub to the BDC frame and visually confirm the number.

### Phase 3 — Setup assistant & recommendations

- [x] CoreMotion bubble level (roll + pitch), snap-to-green + haptics
- [x] Yaw axle-alignment guide overlays (per view mode) + setup checklists
- [x] `RecommendationEngine`: side-view rules (saddle height, setback, reach) with mm estimates
- [x] Discomfort tagging (pre-session checklist, stored per session)
- [x] Adjustment notes on sessions

**Exit criteria:** app recommends a saddle change in mm; you make the change; re-record shows the predicted direction of angle change.

### Phase 4 — Front & rear views

- [x] View mode selector; setup guidance, metric set, and results screen switch per mode (strategy pattern over the shared pipeline)
- [x] Front: knee path envelope computation + L/R plot, lateral deviation + asymmetry metrics
- [x] Rear: hip rocking amplitude, pelvis tilt oscillation, shoulder stability (with confidence-filtered fallback strategy from §5.1)
- [x] Scale factor derivation for front/rear views
- [x] Rear-view quality evaluation: if 2D landmarks are too noisy, trial `VNDetectHumanBodyPose3DRequest`

**Exit criteria:** all three views produce their metric sets on real recordings.

### Phase 5 — Longitudinal tracking & polish

- [x] Before/after comparison: side-by-side + ghost overlay, stroke-aligned; delta table
- [x] History/fit-log view: metric trends with adjustment + discomfort annotations (Swift Charts)
- [x] Full fit session wizard (side → front → rear → combined report)
- [x] Export: annotated video (including telemetry data strip), one-page PDF summary
- [x] Cadence display + "hold ~90rpm" session standardization prompt

### Phase 6 — Bluetooth sensor sync

- [x] `SensorService`: CoreBluetooth central, scan/pair for Cycling Power (0x1818) and Heart Rate (0x180D) services, persisted pairings per bike profile, auto-reconnect
- [x] GATT decoding: instantaneous power, crank-revolution cadence, HR
- [x] Timestamp alignment of telemetry samples with video frame timestamps
- [x] Live overlay data strip (power / cadence / HR) + connection state chips in recording UI
- [x] Telemetry persistence (sidecar), session avg/max summaries
- [x] Scrubber + playback telemetry display; comparison-view effort mismatch warning
- [x] Cross-validate vision cadence against sensor cadence

**Exit criteria:** record a session with Kickr or Assioma power + HR strap connected; scrub playback and see correct power/cadence/HR at each frame; export burns in the data strip.

(Phase 6 is independent of Phases 3–5 and could be pulled earlier — it only depends on the Phase 2 recording pipeline. Worth doing early if standardizing effort across sessions proves important for measurement consistency.)

### Sequencing rationale

Side view first because saddle height is the highest-value fit parameter and its pipeline (stroke segmentation, scrubber, scaling) is reused by everything else. Measurement-trust features (scrubber, scaling) come before longitudinal features (comparison, fit log) — a single session must be trustworthy before history is worth anything. Front and rear are additive strategy layers on an already-proven pipeline.

---

## 8. Technical Stack Summary

| Concern | Choice |
|---|---|
| Language / UI | Swift, SwiftUI, `@Observable` models |
| Camera | AVFoundation (`AVCaptureSession`, `AVCaptureVideoDataOutput`, 60fps) |
| Pose | Vision `VNDetectHumanBodyPoseRequest` (2D primary; 3D request as rear-view fallback) |
| Motion sensors | CoreMotion (`CMMotionManager` device attitude) |
| Bike sensors | CoreBluetooth — standard GATT: Cycling Power (0x1818), Heart Rate (0x180D), CSC (0x1816); no vendor SDKs |
| Charts | Swift Charts |
| Persistence | SwiftData + binary sidecar files for landmark series; videos in app documents |
| Playback / export | AVFoundation (`AVPlayer`, `AVAssetReader`, composition + export session), PDFKit |
| Testing | Swift Testing (`@Test`/`#expect`) for golden-file tests on `AngleEngine`/`StrokeAnalyzer` using recorded landmark fixtures; XCTest/XCUITest for UI automation |
| Distribution | Personal device via Xcode initially; TestFlight if shared |

**No server, no third-party dependencies, no ML training.** All processing on-device. Requires a physical iPhone for development (Vision pose is not meaningful in the simulator).

---

## 9. Risks & Mitigations

| Risk | Likelihood | Mitigation |
|---|---|---|
| Rear-view pose quality poor (back-facing bodies) | Medium | Test in Phase 1; hip/shoulder-only metrics; confidence gating; 3D pose request fallback |
| Landmark jitter → untrustworthy readouts | High (raw) | One Euro filtering; per-stroke aggregation; report ranges not single frames |
| Camera misalignment → skewed angles | High (unguided) | Setup assistant is a first-class feature: level + yaw guide + checklists, enforced before recording |
| Far-leg occlusion confuses side view | Medium | Near-side-only computation; confidence filtering |
| Degrees→mm saddle recommendations imprecise | Medium | Present as estimates with ranges; validate against before/after sessions; refine heuristic |
| 60fps + Vision thermal/battery load | Low–Medium | Sessions are short (~15s); drop to 30fps live preview with 60fps recording if needed |
| Poor indoor lighting degrades detection | Medium | Setup checklist lighting guidance; expose confidence to user during setup |
| BLE sensor busy (single-connection sensors held by TrainerRoad/head unit) | Medium | "Sensor busy?" hint in pairing UI; sensors fully optional; Kickr/Assioma support multiple BLE connections on recent firmware |

---

## 10. Future Ideas (explicitly out of scope for v1)

- Aero position / CdA estimation
- Multi-camera synchronized 3D reconstruction
- Automatic bike geometry detection
- Outdoor rolling capture with stabilization
- Cleat/foot-specific analysis (requires higher-resolution foot landmarks)
- Sharing/community fit database
