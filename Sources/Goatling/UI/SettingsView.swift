import SwiftUI
import GoatlingCore

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var openAI = ""
    @State private var anthropic = ""
    @State private var statuses: [String: String] = [:]
    private let keys = KeyStore()
    var body: some View {
        Form {
            Section("API keys") {
                keyRow("OpenAI", provider: .openai, text: $openAI)
                keyRow("Anthropic", provider: .anthropic, text: $anthropic)
                Text("Stored keys are never shown in these fields. Saving replaces the stored key.").font(.caption)
            }
            Section("Transcription") {
                Picker("Language", selection: Binding(get: { model.settings.transcriptionLanguage ?? "auto" }, set: { model.settings.transcriptionLanguage = $0 == "auto" ? nil : $0 })) {
                    Text("English (en)").tag("en"); Text("French (fr)").tag("fr"); Text("Spanish (es)").tag("es")
                    Text("German (de)").tag("de"); Text("Chinese (zh)").tag("zh"); Text("Auto").tag("auto")
                }
                if model.settings.transcriptionLanguage == nil { Text("Auto can choose the wrong language. Prefer an explicit language for reliable transcription.").foregroundStyle(.orange) }
                Text("Whisper model: whisper-1")
            }
            Section("Claude analysis") {
                TextField("Model", text: $model.settings.anthropicModel)
                Menu("Suggested models") { ForEach(["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"], id: \.self) { name in Button(name) { model.settings.anthropicModel = name } } }
                Toggle("Run Claude after I transcribe", isOn: $model.settings.llmEnabledByDefault)
            }
            Section("Defaults for new projects") {
                Toggle("Cut silences", isOn: $model.settings.defaultCleanup.cutSilences)
                TextField("Minimum silence (seconds)", value: $model.settings.defaultCleanup.minSilence, format: .number)
                Toggle("Cut fillers", isOn: $model.settings.defaultCleanup.cutFillers)
                Toggle("Cut retakes", isOn: $model.settings.defaultCleanup.cutRetakes)
            }
            Button("Save settings") { Task { await model.saveSettings() } }.keyboardShortcut(.defaultAction)
        }.formStyle(.grouped).padding().frame(width: 570, height: 680)
    }
    private func keyRow(_ title: String, provider: APIProvider, text: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            SecureField("\(title) API key", text: text)
            HStack {
                Button("Save key") { Task { do { try await keys.write(text.wrappedValue, for: provider); text.wrappedValue = ""; statuses[provider.rawValue] = "Saved" } catch { statuses[provider.rawValue] = error.localizedDescription } } }.disabled(text.wrappedValue.isEmpty)
                Button("Test stored key") { Task { await test(provider) } }
                Button("Clear") { Task { do { try await keys.clear(provider); statuses[provider.rawValue] = "Unset" } catch { statuses[provider.rawValue] = error.localizedDescription } } }
                Text(statuses[provider.rawValue] ?? "Not tested").font(.caption)
            }
        }
    }
    private func test(_ provider: APIProvider) async {
        do {
            guard let key = try await keys.read(provider) else { statuses[provider.rawValue] = "Unset"; return }
            var request = URLRequest(url: URL(string: provider == .openai ? "https://api.openai.com/v1/models" : "https://api.anthropic.com/v1/models")!)
            request.timeoutInterval = 30
            if provider == .openai { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            else { request.setValue(key, forHTTPHeaderField: "x-api-key"); request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version") }
            _ = try await HTTPClient().send(request); statuses[provider.rawValue] = "Valid · …\(key.suffix(4))"
        } catch { statuses[provider.rawValue] = error.localizedDescription }
    }
}
