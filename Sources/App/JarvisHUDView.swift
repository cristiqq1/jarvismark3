import SwiftUI

@main
struct JarvisApp: App {
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark).tint(.cyan) }
    }
}

struct RootView: View {
    @ObservedObject var core = JarvisCore.shared

    var body: some View {
        TabView {
            HUDView(core: core).tabItem { Label("HUD", systemImage: "circle.hexagongrid") }
            ConfigView(core: core).tabItem { Label("Config", systemImage: "gear") }
        }
        .onOpenURL { url in
            switch JarvisDeepLink.parse(url) {
            case .listen: Task { await core.startListening() }
            // Doar completează câmpul: un link extern nu execută nimic singur.
            case .command(let q): core.draft = q
            case .timer(let s): core.run("timer \(s) sec")
            case nil: break
            }
        }
    }
}

struct HUDView: View {
    @ObservedObject var core: JarvisCore

    var body: some View {
        VStack(spacing: 20) {
            Text("J.A.R.V.I.S.").font(.title.monospaced().bold())
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .stroke(.cyan.opacity(0.9 - Double(i) * 0.2),
                                    style: StrokeStyle(lineWidth: 6, dash: [30, 12]))
                            .padding(Double(i) * 24)
                            .rotationEffect(.degrees(t * (i == 1 ? -40 : 25)))
                    }
                    Circle().fill(.cyan.gradient).padding(80).shadow(color: .cyan, radius: 20)
                }
            }
            .frame(width: 220, height: 220)
            .onTapGesture { core.toggle() }
            .accessibilityLabel("Microfon")
            Text(core.listening ? "Ascult…" : "Atinge reactorul").foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 12) {
                    Text(core.transcript).foregroundStyle(.secondary)
                    Text(core.reply).font(.title3)
                }.frame(maxWidth: .infinity)
            }
            if let end = core.timerEnd {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if end > context.date {
                        Button { core.cancelTimer() } label: {
                            Label { Text(end, style: .timer) } icon: { Image(systemName: "xmark.circle") }
                        }
                    }
                }
            }
            HStack {
                TextField("Comandă", text: $core.draft).textFieldStyle(.roundedBorder)
                Button("Run") { core.run(core.draft); core.draft = "" }.disabled(core.draft.isEmpty)
            }
        }
        .padding()
    }
}

struct ConfigView: View {
    @ObservedObject var core: JarvisCore
    @State private var key = ""

    var body: some View {
        Form {
            Picker("Provider", selection: $core.provider) {
                ForEach(Provider.allCases) { Text($0.rawValue).tag($0) }
            }
            TextField("Model", text: $core.model).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("API Key", text: $key)
            Button("Salvează cheia") { SecurityVault.save(key, for: core.provider.rawValue); key = "" }
                .disabled(key.isEmpty)
            Toggle("Wake word „Jarvis”", isOn: $core.wakeWord)
            Picker("Limbă", selection: $core.language) {
                Text("Română").tag("ro-RO")
                Text("English").tag("en-US")
            }
            VStack(alignment: .leading) {
                Text("Pauză de tăcere: \(core.silence, specifier: "%.1f") s")
                Slider(value: $core.silence, in: 0.8...4)
            }
        }
        .onChange(of: core.provider) { _, p in core.model = p.defaultModel; key = "" }
    }
}
