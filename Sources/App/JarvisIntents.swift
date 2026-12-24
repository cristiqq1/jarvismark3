import AppIntents
import Foundation

enum JarvisDeepLink: Equatable {
    case listen, command(String), timer(Int)

    static func parse(_ url: URL) -> JarvisDeepLink? {
        guard url.scheme == "jarvis" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func value(_ name: String) -> String? { items?.first { $0.name == name }?.value }
        switch url.host {
        case "listen": return .listen
        case "command": return value("q").map { .command($0) }
        case "timer": return value("sec").flatMap(Int.init).flatMap { $0 > 0 ? .timer($0) : nil }
        default: return nil
        }
    }
}

struct AskJarvisIntent: AppIntent {
    static var title: LocalizedStringResource = "Întreabă Jarvis"
    static var openAppWhenRun = true
    @Parameter(title: "Comandă") var query: String

    @MainActor func perform() async throws -> some IntentResult {
        JarvisCore.shared.run(query)
        return .result()
    }
}

struct OpenJarvisListenIntent: AppIntent {
    static var title: LocalizedStringResource = "Jarvis, ascultă"
    static var openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await JarvisCore.shared.startListening()
        return .result()
    }
}

struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenJarvisListenIntent(), phrases: ["Ascultă \(.applicationName)", "Listen \(.applicationName)"],
                    shortTitle: "Ascultă", systemImageName: "mic")
        AppShortcut(intent: AskJarvisIntent(), phrases: ["Întreabă \(.applicationName)", "Ask \(.applicationName)"],
                    shortTitle: "Întreabă", systemImageName: "bubble.left")
    }
}
