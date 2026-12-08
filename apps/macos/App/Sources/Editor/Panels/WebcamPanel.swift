import ProjectKit
import SwiftUI

struct WebcamPanel: View {
    let model: EditorModel

    private static let sizes: [(String, Double)] = [("S", 0.15), ("M", 0.2), ("L", 0.3)]
    /// Camera-aspect corrections offered by name; anything else is Custom.
    private static let cameraAspects: [(String, Double)] = [("16:9", 16.0 / 9.0), ("4:3", 4.0 / 3.0)]

    /// The camera-aspect picker's choice: as recorded, a named ratio, or custom (shows the slider).
    private enum CameraAspect: Hashable {
        case recorded
        case ratio(Double)
        case custom
    }

    /// Custom was picked, so the slider stays visible even when its value matches a named ratio.
    @State private var customCameraAspect = false

    private enum Shape: String, CaseIterable, Identifiable {
        case square, rounded, circle
        var id: Self { self }
        var title: String { rawValue.capitalized }
    }

    private var shape: Binding<Shape> {
        Binding(
            get: {
                let r = model.edit.webcam.cornerRadius
                return r <= 0.001 ? .square : (r >= 0.499 ? .circle : .rounded)
            },
            set: { shape in
                let radius: Double =
                    switch shape {
                    case .square: 0
                    case .rounded: 0.1
                    case .circle: 0.5
                    }
                model.update("Webcam Shape") { $0.webcam.cornerRadius = radius }
            })
    }

    var body: some View {
        Form {
            if !model.hasWebcam {
                Section { NotRecordedNote(text: "No webcam was recorded with this recording.") }
            }
            Group {
                Section {
                    Toggle("Show webcam", isOn: model.binding(\.webcam.enabled, "Toggle Webcam"))
                    Toggle("Mirror", isOn: model.binding(\.webcam.mirrored, "Mirror Webcam"))
                    Toggle("Shadow", isOn: model.binding(\.webcam.shadow, "Webcam Shadow"))
                }

                Section("Background") {
                    WebcamBackgroundControls(source: model)
                }

                Section("Position") {
                    HStack {
                        ForEach(EditorModel.WebcamCorner.allCases) { corner in
                            Button {
                                model.placeWebcam(corner)
                            } label: {
                                Image(systemName: corner.systemImage)
                                    .frame(maxWidth: .infinity)
                            }
                            .help(corner.title)
                        }
                    }
                    ValueSlider(
                        title: "X", value: model.binding(\.webcam.origin.x, "Move Webcam"), range: 0...1,
                        format: percent, model: model)
                    ValueSlider(
                        title: "Y", value: model.binding(\.webcam.origin.y, "Move Webcam"), range: 0...1,
                        format: percent, model: model)
                }

                Section("Size and shape") {
                    Picker("Size", selection: sizePreset) {
                        ForEach(Self.sizes, id: \.1) { name, value in Text(name).tag(Optional(value)) }
                        if sizePreset.wrappedValue == nil { Text("Custom").tag(Double?.none) }
                    }
                    .pickerStyle(.segmented)
                    ValueSlider(
                        title: "Width", value: model.binding(\.webcam.width, "Resize Webcam"),
                        range: EditLimits.webcamWidth, format: percent, model: model)
                    Group {
                        Picker("Shape", selection: shape) {
                            ForEach(Shape.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        ValueSlider(
                            title: "Corner radius",
                            value: model.binding(\.webcam.cornerRadius, "Webcam Corner Radius"),
                            range: EditLimits.webcamCornerRadius, format: percent, model: model)
                    }
                    .disabled(model.edit.webcam.background.isCutout)
                    .help(
                        model.edit.webcam.background.isCutout
                            ? "A cut-out has no frame, so its shape doesn't apply" : "")
                    Picker("Aspect", selection: aspect) {
                        Text("Full").tag(WebcamSettings.Aspect.wide)
                        Text("4:3").tag(WebcamSettings.Aspect.standard)
                        Text("1:1").tag(WebcamSettings.Aspect.square)
                        Text("3:4").tag(WebcamSettings.Aspect.portrait)
                    }
                    .pickerStyle(.segmented)
                    .help("Show the whole camera image, or crop it to 4:3, square or portrait")
                }

                Section("Camera image") {
                    Picker("Camera aspect", selection: cameraAspect) {
                        Text("Auto").tag(CameraAspect.recorded)
                        ForEach(Self.cameraAspects, id: \.1) { name, ratio in
                            Text(name).tag(CameraAspect.ratio(ratio))
                        }
                        Text("Custom").tag(CameraAspect.custom)
                    }
                    .pickerStyle(.segmented)
                    if cameraAspect.wrappedValue == .custom {
                        ValueSlider(
                            title: "Ratio", value: customRatio, range: EditLimits.webcamSourceAspect, step: 0.01,
                            format: { String(format: "%.2f : 1", $0) }, model: model)
                    }
                    Text(
                        "If faces look too wide or too narrow, pick the shape the camera really has. Auto shows the "
                            + "image as recorded."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section("Sync") {
                    ValueSlider(
                        title: "Offset", value: model.binding(\.webcam.syncOffset, "Webcam Sync"),
                        range: EditLimits.webcamSyncOffset, step: 0.05, format: { String(format: "%+.2f s", $0) },
                        model: model)
                    HStack {
                        Text("Positive delays the webcam. You can also drag the Webcam row in the timeline.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset") { model.update("Reset Webcam Sync") { $0.webcam.syncOffset = 0 } }
                            .disabled(model.edit.webcam.syncOffset == 0)
                    }
                }
            }
            .disabled(!model.hasWebcam)
        }
    }

    private var percent: (Double) -> String { { String(format: "%.0f%%", $0 * 100) } }

    /// Changing the overlay's aspect keeps its centre.
    private var aspect: Binding<WebcamSettings.Aspect> {
        Binding(
            get: { model.edit.webcam.aspect },
            set: { value in model.reshapeWebcam("Webcam Aspect") { $0.aspect = value } })
    }

    /// The recorded camera's width ÷ height.
    private var recordedCameraAspect: Double {
        let size = model.cameraSize
        return size.height > 0 ? size.width / size.height : 16.0 / 9.0
    }

    private var cameraAspect: Binding<CameraAspect> {
        Binding(
            get: {
                guard let value = model.edit.webcam.sourceAspect else {
                    return customCameraAspect ? .custom : .recorded
                }
                if !customCameraAspect, let named = Self.cameraAspects.first(where: { abs($0.1 - value) < 0.001 }) {
                    return .ratio(named.1)
                }
                return .custom
            },
            set: { choice in
                customCameraAspect = choice == .custom
                let value: Double?
                switch choice {
                case .recorded: value = nil
                case .ratio(let ratio): value = ratio
                case .custom: value = model.edit.webcam.sourceAspect ?? recordedCameraAspect
                }
                guard value != model.edit.webcam.sourceAspect else { return }
                model.reshapeWebcam("Camera Aspect") { $0.sourceAspect = value }
            })
    }

    private var customRatio: Binding<Double> {
        Binding(
            get: { model.edit.webcam.sourceAspect ?? recordedCameraAspect },
            set: { value in
                model.reshapeWebcam("Camera Aspect", coalesce: "webcam.sourceAspect") { $0.sourceAspect = value }
            })
    }

    private var sizePreset: Binding<Double?> {
        Binding(
            get: { Self.sizes.map(\.1).first { abs($0 - model.edit.webcam.width) < 0.001 } },
            set: { value in if let value { model.setWebcamWidth(value) } })
    }
}
