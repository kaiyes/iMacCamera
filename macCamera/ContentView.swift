import SwiftUI
import AVFoundation

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()
    @State private var showingSettings = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Camera Preview
            CameraPreviewView(cgImage: cameraManager.currentFrame)
                .aspectRatio(16/9, contentMode: .fit)
                .clipped()
                .cornerRadius(8)
                .padding()

            // Controls Overlay
            VStack {
                // Top Bar - Recording indicator and Settings button
                HStack {
                    // Recording indicator
                    if cameraManager.isRecording {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(.red)
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .fill(.red.opacity(0.5))
                                        .scaleEffect(1.5)
                                        .opacity(0.5)
                                )

                            Text(formatDuration(cameraManager.recordingDuration))
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial)
                        .cornerRadius(8)
                    }

                    Spacer()

                    // Settings button
                    Button(action: {
                        withAnimation {
                            showingSettings.toggle()
                        }
                    }) {
                        Image(systemName: "gearshape.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                    .cornerRadius(8)
                }
                .padding()

                Spacer()

                // Record Button - Always visible
                Button(action: {
                    if cameraManager.isRecording {
                        cameraManager.stopRecording()
                    } else {
                        cameraManager.startRecording()
                    }
                }) {
                    ZStack {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 70, height: 70)

                        if cameraManager.isRecording {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.red)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 54, height: 54)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.bottom, 30)
            }

            // Settings Panel
            if showingSettings {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation {
                            showingSettings = false
                        }
                    }

                SettingsPanel(cameraManager: cameraManager, isPresented: $showingSettings)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .onAppear {
            cameraManager.startSession()
        }
        .onDisappear {
            cameraManager.stopSession()
        }
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }
}

struct SettingsPanel: View {
    @ObservedObject var cameraManager: CameraManager
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button(action: {
                    withAnimation {
                        isPresented = false
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Camera Selection
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Camera", systemImage: "camera")
                            .font(.subheadline.bold())

                        Menu {
                            ForEach(cameraManager.availableCameras, id: \.uniqueID) { camera in
                                Button(action: {
                                    cameraManager.selectCamera(camera)
                                }) {
                                    HStack {
                                        Text(camera.localizedName)
                                        if camera.uniqueID == cameraManager.selectedCamera?.uniqueID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Text(cameraManager.selectedCamera?.localizedName ?? "Select Camera")
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.2))
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }

                    // Audio Selection
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Audio", systemImage: "mic")
                            .font(.subheadline.bold())

                        Menu {
                            Button(action: {
                                cameraManager.toggleAudio(false)
                            }) {
                                HStack {
                                    Text("No Audio")
                                    if !cameraManager.isAudioEnabled {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }

                            Divider()

                            ForEach(cameraManager.availableAudioDevices, id: \.uniqueID) { device in
                                Button(action: {
                                    cameraManager.toggleAudio(true)
                                    cameraManager.selectAudioDevice(device)
                                }) {
                                    HStack {
                                        Text(device.localizedName)
                                        if cameraManager.isAudioEnabled && device.uniqueID == cameraManager.selectedAudioDevice?.uniqueID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Image(systemName: cameraManager.isAudioEnabled ? "mic" : "mic.slash")
                                    .foregroundColor(cameraManager.isAudioEnabled ? .primary : .secondary)
                                Text(cameraManager.isAudioEnabled ? (cameraManager.selectedAudioDevice?.localizedName ?? "Select Audio") : "No Audio")
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.2))
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)

                        // Audio Level Meter
                        if cameraManager.isAudioEnabled {
                            AudioLevelMeter(level: cameraManager.audioLevel)
                                .frame(height: 24)
                        }
                    }

                    // Zoom Control
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Zoom", systemImage: "magnifyingglass")
                                .font(.subheadline.bold())
                            Spacer()
                            Text("\(cameraManager.zoomLevel, specifier: "%.1f")x")
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        HStack {
                            Image(systemName: "minus")
                                .foregroundColor(.secondary)
                                .font(.caption)

                            Slider(value: Binding(
                                get: { cameraManager.zoomLevel },
                                set: { cameraManager.setZoom($0) }
                            ), in: 1...5, step: 0.1)

                            Image(systemName: "plus")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }

                    // Pan Controls
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Pan", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                                .font(.subheadline.bold())
                            Spacer()
                            Button("Center") {
                                withAnimation {
                                    cameraManager.setPan(x: 0.5, y: 0.5)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        VStack(spacing: 12) {
                            HStack {
                                Text("X")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 20)
                                Slider(value: Binding(
                                    get: { cameraManager.panX },
                                    set: { cameraManager.setPan(x: $0, y: cameraManager.panY) }
                                ), in: 0...1)
                            }

                            HStack {
                                Text("Y")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .frame(width: 20)
                                Slider(value: Binding(
                                    get: { cameraManager.panY },
                                    set: { cameraManager.setPan(x: cameraManager.panX, y: $0) }
                                ), in: 0...1)
                            }
                        }
                    }

                    // Recording Format
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Format", systemImage: "film")
                            .font(.subheadline.bold())

                        Picker("Format", selection: $cameraManager.recordingFormat) {
                            ForEach(RecordingFormat.allCases, id: \.self) { format in
                                Text(format.rawValue).tag(format)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    // Save Location
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Save Location", systemImage: "folder")
                            .font(.subheadline.bold())

                        HStack {
                            Text(cameraManager.saveLocation.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Button("Choose...") {
                                chooseSaveLocation()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.2))
                        .cornerRadius(8)

                        Text(cameraManager.saveLocation.path)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .padding()
            }
        }
        .frame(width: 300)
        .background(.ultraThickMaterial)
        .cornerRadius(12)
        .shadow(radius: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding()
    }

    private func chooseSaveLocation() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select"
        panel.message = "Choose where to save recordings"
        panel.directoryURL = cameraManager.saveLocation

        if panel.runModal() == .OK, let url = panel.url {
            cameraManager.setSaveLocation(url)
        }
    }
}

struct CameraPreviewView: View {
    let cgImage: CGImage?

    var body: some View {
        GeometryReader { geometry in
            if let image = cgImage {
                Image(decorative: image, scale: 1.0, orientation: .up)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                ZStack {
                    Color.black

                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.5)
                        Text("Starting camera...")
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }
}

struct AudioLevelMeter: View {
    let level: Float
    private let barCount = 15

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "mic.fill")
                .font(.caption)
                .foregroundColor(.secondary)

            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(0..<barCount, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(barColor(for: index))
                            .opacity(isBarActive(index) ? 1.0 : 0.3)
                    }
                }
            }
        }
    }

    private func isBarActive(_ index: Int) -> Bool {
        let threshold = Float(index) / Float(barCount)
        return level > threshold
    }

    private func barColor(for index: Int) -> Color {
        let ratio = Float(index) / Float(barCount)
        if ratio < 0.6 {
            return .green
        } else if ratio < 0.8 {
            return .yellow
        } else {
            return .red
        }
    }
}

#Preview {
    ContentView()
}
