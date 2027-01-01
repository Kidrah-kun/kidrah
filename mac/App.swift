import AppKit
import ApplicationServices
import Carbon
import SwiftUI

private final class LoopbackSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct ChatMessage: Encodable, Identifiable {
    let id = UUID()
    let role: String
    let content: String
}

private struct QueueRequest: Encodable {
    let mode: String?
    let site: String
    let command: String?
    let spoken: Bool
    let useCurrentTab: Bool
    let localOnly: Bool
    let history: [ChatMessage]
}

private struct ScreenRequest: Encodable {
    let question: String
    let image: Data
    let visibleText: String
    let draft: Bool
}

@MainActor
private final class BuddyModel: ObservableObject {
    @Published var state = RunState(stage: "idle", message: "Talk to K, or try a form.")
    @Published var site = UserDefaults.standard.string(forKey: "kidrahFormOrigin") ?? "" {
        didSet { saveFormSite() }
    }
    @Published var typedCommand = ""
    @Published private(set) var conversation: [ChatMessage] = []
    @Published var useHistory = !UserDefaults.standard.bool(forKey: "kidrahPrivateChat") {
        didSet {
            UserDefaults.standard.set(!useHistory, forKey: "kidrahPrivateChat")
            if !useHistory { clearConversation() }
        }
    }
    func clearConversation() {
        conversation.removeAll()
        pendingTyping = nil
        typedCommand = ""
    }
    @Published var editingSite = UserDefaults.standard.bool(forKey: "kidrahUseAnotherSite") {
        didSet {
            UserDefaults.standard.set(editingSite, forKey: "kidrahUseAnotherSite")
            if !editingSite { site = "" }
        }
    }
    @Published var unhingedLook = UserDefaults.standard.bool(forKey: "kidrahUnhingedLook") {
        didSet { UserDefaults.standard.set(unhingedLook, forKey: "kidrahUnhingedLook") }
    }
    @Published var allowExternalDestinations = false
    @Published var allowMusicStreaming = UserDefaults.standard.bool(forKey: "kidrahAllowMusicStreaming") {
        didSet { UserDefaults.standard.set(allowMusicStreaming, forKey: "kidrahAllowMusicStreaming") }
    }
    var localOnly: Bool { !allowExternalDestinations }
    @Published var error: String?
    @Published var submitting = false
    @Published private(set) var pendingTyping: PendingTyping?
    @Published private(set) var typingTestStatus: String?
    let screenReactions = ScreenReactions()
    private let desktop = DesktopControl()
    private var earlyOpening: (id: UUID, name: String, task: Task<String?, Never>)?
    var onReply: ((String) -> Void)?
    var onPlay: ((KidrahPlay) -> Void)?
    var onComeHere: (() -> Void)?
    var onChromeTab: ((Int) -> Void)?
    private var lastBrowserMotionID: Int?
    let quickTools = QuickTools(file: DesktopControl.personalFile("notes.local.json"))
    let skills = InteractiveSkills(file: DesktopControl.personalFile("checklist.local.json"))
    private var updatedAt = Date.now
    var feedbackIsOld: Bool { Date.now.timeIntervalSince(updatedAt) > 13 }
    private let endpoint = URL(string: "http://127.0.0.1:43173")!
    private let token = (try? String(contentsOf: KidrahWorkspace.build.appending(path: "token"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
    private let managed = ProcessInfo.processInfo.environment["KIDRAH_MANAGED"] == "1"
    private var hasConnected = false
    private var consecutiveFailures = 0
    private let session = URLSession(configuration: .ephemeral, delegate: LoopbackSessionDelegate(), delegateQueue: nil)
    private var queueRevision = 0

    private func saveFormSite() {
        let address = site.trimmingCharacters(in: .whitespacesAndNewlines)
        var origin = ""
        if editingSite, let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
           let host = url.host, !host.isEmpty, url.user == nil, url.password == nil {
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.port = url.port
            origin = components.string ?? ""
        }
        UserDefaults.standard.set(origin, forKey: "kidrahFormOrigin")
    }

    func demo() {
        site = ""
        editingSite = false
        let url = endpoint.appending(path: "demo")
        if let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func editProfile() {
        let profile = DesktopControl.personalFile("profile.local.json")
        do {
            if !FileManager.default.fileExists(atPath: profile.path) {
                let keys = ["fullName", "firstName", "lastName", "email", "phone", "country", "city", "startDate", "portfolio"]
                let blank = Dictionary(uniqueKeysWithValues: keys.map { ($0, "") })
                let data = try JSONSerialization.data(withJSONObject: blank, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: profile, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profile.path)
            }
            if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
                NSWorkspace.shared.open([profile], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([profile])
            }
        } catch {
            self.error = "Couldn’t open the local form profile: " + error.localizedDescription
        }
    }

    func poll() async {
        guard !submitting else { return }
        let revision = queueRevision
        do {
            let updated = try await request("state")
            if let motion = updated.browserMotion {
                if lastBrowserMotionID != motion.id {
                    lastBrowserMotionID = motion.id
                    onChromeTab?(motion.direction)
                }
            } else {
                lastBrowserMotionID = nil
            }
            hasConnected = true
            consecutiveFailures = 0
            if revision == queueRevision { update(updated) }
        } catch {
            if revision == queueRevision {
                consecutiveFailures += 1
                if managed && hasConnected && consecutiveFailures >= 4 {
                    NSApplication.shared.terminate(nil)
                }
                update(RunState(stage: "offline", message: "Can’t reach the local service. Check that Node.js and Ollama are installed, then relaunch Kidrah."))
            }
        }
    }

    func queue(_ mode: String? = nil, command: String? = nil, spoken: Bool = false, utterance: UUID? = nil) async {
        guard !submitting else { return }
        let value = command.map { spoken ? $0 : wakeCommand(in: $0) ?? $0 }?.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == nil, value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { return }
        if let value, ["come here", "come over here"].contains(
            value.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            if command == typedCommand { typedCommand = "" }
            onComeHere?()
            return
        }
        if let value {
            if let reply = LocalResponseSkills.reply(value) {
                if command == typedCommand { typedCommand = "" }
                addReply(reply, to: value)
                return
            }
            let style = value.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            if ["unhinged mode", "enable unhinged mode", "turn on unhinged mode",
                "normal mode", "disable unhinged mode", "turn off unhinged mode"].contains(style) {
                unhingedLook = !["normal mode", "disable unhinged mode", "turn off unhinged mode"].contains(style)
                addReply(unhingedLook ? "Devil costume on." : "Back to my usual look.", to: value)
                if command == typedCommand { typedCommand = "" }
                return
            }
        }
        if let value, let reply = KidrahIdentity.reply(to: value) {
            addReply(reply, to: value)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let interaction = KidrahPlay.parse(value) {
            if command == typedCommand { typedCommand = "" }
            onPlay?(interaction)
            return
        }
        if let value, let communication = CommunicationCommand.parse(value) {
            await runDesktop([.communication(communication)], as: value, utterance: utterance)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let handoff = ClaudeHandoff.parse(value) {
            await runDesktop([.claude(handoff)], as: value, utterance: utterance)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, case .type(let literal) = ScreenCommand.parse(value), localOnly {
            await handleLocalDictation(literal, as: value)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let screen = ScreenCommand.parse(value) {
            await handleScreen(screen, command: value, spoken: spoken)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let local = QuickCommand.parse(value) {
            error = nil
            addReply(quickTools.run(local), to: value)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let skill = SkillCommand.parse(value) {
            useSkill(skill, as: value)
            if command == typedCommand { typedCommand = "" }
            return
        }
        if let value, let plan = DesktopCommand.plan(value, site: desktop.recentSite) {
            await runDesktop(plan, as: value, utterance: utterance)
            if command == typedCommand { typedCommand = "" }
            return
        }
        submitting = true
        queueRevision += 1
        error = nil
        defer { submitting = false }
        do {
            let data = try JSONEncoder().encode(QueueRequest(mode: mode, site: site, command: value,
                                                             spoken: spoken, useCurrentTab: !localOnly, localOnly: localOnly,
                                                             history: useHistory ? Array(conversation.suffix(8)) : []))
            let updated = try await request(mode == nil ? "command" : "queue", data: data)
            if updated.stage == "desktop", let value, let selection = updated.desktopCommand,
               let action = DesktopCommand.modelSelection(selection) {
                addReply(await desktop.run([action], localOnly: localOnly, musicStreaming: allowMusicStreaming), to: value)
            } else if updated.stage == "chat", let value {
                addReply(updated.message, to: value)
            } else {
                update(updated, acknowledged: true)
            }
            if command == typedCommand { typedCommand = "" }
        } catch {
            self.error = error.localizedDescription
            onReply?("I couldn’t start that request. Open Kidrah to see what happened.")
        }
    }

    func openEarly(_ app: String, utterance: UUID) {
        guard !submitting else { return }
        earlyOpening = (utterance, app, Task {
            await desktop.openEarly(app)
        })
    }

    private func runDesktop(_ plan: [DesktopCommand], as input: String, utterance: UUID? = nil) async {
        submitting = true
        error = nil
        defer { submitting = false }
        if let opening = earlyOpening, opening.id == utterance {
            earlyOpening = nil
            let message = await opening.task.value
            if let message, case .open(let name) = plan.first, name.lowercased() == opening.name {
                guard desktop.remainsFrontmost(opening.name) else {
                    addReply(message + " Focus changed before the rest of the command could run.", to: input)
                    return
                }
                let rest = await desktop.run(Array(plan.dropFirst()), localOnly: localOnly, musicStreaming: allowMusicStreaming)
                addReply(rest.isEmpty ? message : message + " " + rest, to: input)
                return
            }
        }
        addReply(await desktop.run(plan, localOnly: localOnly, musicStreaming: allowMusicStreaming), to: input)
    }

    private func handleLocalDictation(_ literal: String, as input: String) async {
        pendingTyping = PendingTyping(text: literal, recipient: nil, target: nil)
        await runDesktop([.type(literal)], as: input)
    }

    func setExternalDestinations(_ allowed: Bool) async {
        guard !submitting else { return }
        allowExternalDestinations = allowed
        guard !allowed else { return }
        submitting = true
        queueRevision += 1
        defer { submitting = false }
        if let updated = try? await request("private", data: Data("{}".utf8)) {
            update(updated)
        }
    }

    func saveDraftLocally() {
        guard let pendingTyping else { return }
        do {
            try DesktopControl.writePrivateDraft(pendingTyping.text)
            addReply("Saved your draft in Kidrah’s local data folder.", to: "Save draft")
        } catch {
            self.error = "I couldn’t save a local draft."
        }
    }

    func useSkill(_ skill: SkillCommand, as label: String) {
        error = nil
        addReply(skills.run(skill), to: label)
    }

    private func handleScreen(_ command: ScreenCommand, command input: String, spoken: Bool) async {
        error = nil
        if case .type(let literal) = command {
            pendingTyping = PendingTyping(text: literal, recipient: nil, target: nil)
            if spoken {
                await typePending(as: input)
            } else if !AXIsProcessTrusted() {
                addReply(TypingFailure.permission.rawValue, to: input)
            } else {
                addReply("Click your destination field, then choose Type pending text from the K menu.", to: input)
            }
            return
        }
        let target = TypingTarget.focused()
        guard let frame = screenReactions.windowFrame else {
            addReply(screenReactions.enabled
                ? "I’m waiting for the first frame from that window. Try again in a moment."
                : "Open Kidrah and turn on Share screen or window. Pick what you want me to see.", to: input)
            return
        }
        submitting = true
        queueRevision += 1
        defer { submitting = false }
        let sharedSession = screenReactions.sessionID
        let sessionPID = screenReactions.ownerPID
        let sessionTitle = screenReactions.windowTitle
        do {
            let data = try JSONEncoder().encode(ScreenRequest(question: String(input.prefix(1000)),
                image: frame.jpeg, visibleText: frame.text, draft: command == .draft))
            let answer = try await request("screen", data: data)
            guard screenReactions.enabled, screenReactions.sessionID == sharedSession else { return }
            if let reply = answer.draft, let recipient = answer.recipient {
                let sameWindow = target?.app.processIdentifier == sessionPID && sessionPID != nil &&
                    target?.windowTitle == sessionTitle && sessionTitle != nil
                pendingTyping = PendingTyping(text: reply, recipient: recipient, target: sameWindow ? target : nil)
            }
            addReply(answer.message, to: input)
        } catch {
            addReply(error.localizedDescription, to: input)
        }
    }

    func typePending(as input: String = "Type pending text") async {
        guard !submitting, !localOnly, let pendingTyping, pendingTyping.recipient == nil else { return }
        submitting = true
        error = nil
        defer { submitting = false }
        do {
            let target = try TypingTarget.capture()
            if let document = pendingTyping.practiceDocument {
                let names = [document.lastPathComponent, document.deletingPathExtension().lastPathComponent]
                guard target.app.bundleIdentifier == "com.apple.TextEdit",
                      target.windowTitle.map(names.contains) == true else { throw TypingFailure.wrongPracticeField }
            }
            try await target.insert(pendingTyping.text)
            self.pendingTyping = nil
            if pendingTyping.practiceDocument != nil { typingTestStatus = "Test text sent to the TextEdit practice document." }
            addReply("I typed that in \(target.app.localizedName ?? "the app").", to: input)
        } catch {
            if pendingTyping.practiceDocument != nil { typingTestStatus = error.localizedDescription }
            addReply(error.localizedDescription, to: input)
        }
    }

    func prepareTypingTest() {
        guard !localOnly else { return }
        guard AXIsProcessTrusted() else {
            typingTestStatus = TypingFailure.permission.rawValue
            return
        }
        guard let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            typingTestStatus = "TextEdit is unavailable on this Mac."
            return
        }
        do {
            let directory = FileManager.default.temporaryDirectory.appending(path: "Kidrah-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let document = directory.appending(path: "Kidrah Typing Test.txt")
            try Data().write(to: document)
            pendingTyping = PendingTyping(text: "Hello from Kidrah!", recipient: nil, target: nil, practiceDocument: document)
            typingTestStatus = "Click in the TextEdit document, then choose K → Type pending text in the menu bar."
            NSWorkspace.shared.open([document], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                let description = error.localizedDescription
                Task { @MainActor in
                    guard self.pendingTyping?.practiceDocument == document else { return }
                    self.pendingTyping = nil
                    self.typingTestStatus = "TextEdit couldn’t open the practice document. " + description
                }
            }
        } catch {
            typingTestStatus = "Kidrah couldn’t create the practice document."
        }
    }

    func insertDraft() async {
        guard !submitting, !localOnly, let pendingTyping, let target = pendingTyping.target else { return }
        submitting = true
        error = nil
        defer { submitting = false }
        do {
            try await target.insert(pendingTyping.text)
            self.pendingTyping = nil
            addReply("I inserted the text. It’s ready to review in the app.", to: "Insert draft")
        } catch {
            self.error = error.localizedDescription + " You can also copy the draft."
        }
    }

    func copyDraft() {
        guard !localOnly, let pendingTyping else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pendingTyping.text, forType: .string)
    }

    func discardDraft() { pendingTyping = nil }

    private func addReply(_ message: String, to input: String) {
        if !useHistory { conversation.removeAll() }
        conversation.append(ChatMessage(role: "user", content: input))
        conversation.append(ChatMessage(role: "assistant", content: message))
        if conversation.count > 40 { conversation.removeFirst(conversation.count - 40) }
        onReply?(message)
    }

    private func update(_ next: RunState, acknowledged: Bool = false) {
        let reply = next.reply(after: state, acknowledged: acknowledged)
        if next.stage != state.stage || next.message != state.message || next.source != state.source || next.browserHost != state.browserHost {
            updatedAt = .now
            state = next
        }
        if let reply { onReply?(reply) }
    }

    private func request(_ path: String, data: Data? = nil) async throws -> RunState {
        var request = URLRequest(url: endpoint.appending(path: "api").appending(path: path))
        request.timeoutInterval = path == "screen" ? 105 : path == "command" ? 55 : 3
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let data {
            request.httpMethod = "POST"
            request.httpBody = data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (body, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let detail = (try? JSONDecoder().decode([String: String].self, from: body))?["error"]
            throw NSError(domain: "Kidrah", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: detail ?? "The request failed."
            ])
        }
        return try JSONDecoder().decode(RunState.self, from: body)
    }
}

private let teal = Color(red: 0.54, green: 0.87, blue: 0.76)
private let chromeInk = Color(red: 0.075, green: 0.105, blue: 0.12)
private let cardFill = Color.white.opacity(0.055)
private let cardBorder = Color.white.opacity(0.10)
private let dimText = Color(red: 0.67, green: 0.74, blue: 0.75)

private struct BuddyView: View {
    static let size = CGSize(width: 440, height: 598)

    private enum Page: String, CaseIterable {
        case chat = "Chat", skills = "Skills", settings = "Settings"

        var symbol: String {
            switch self {
            case .chat: "bubble.left.and.bubble.right"
            case .skills: "square.grid.2x2"
            case .settings: "slider.horizontal.3"
            }
        }
    }

    @ObservedObject var model: BuddyModel
    @ObservedObject var wake: WakeListener
    @ObservedObject var voice: KidrahVoice
    @ObservedObject var screenReactions: ScreenReactions
    @ObservedObject var music: MusicReactions
    @ObservedObject var skills: InteractiveSkills
    @ObservedObject var motion: CompanionMotion
    let collapse: () -> Void
    let play: () -> Void
    let interact: (KidrahPlay) -> Void
    @AppStorage("kidrahPanelPage") private var page: Page = .chat
    @State private var showsVoices = false
    @State private var showsTools = false
    @AppStorage("kidrahFocusMinutes") private var focusMinutes = 25
    @State private var taskTitle = ""
    @State private var choices = ""
    @State private var skillFeedback = ""
    @AppStorage("kidrahShowCompletedTasks") private var showsCompleted = false
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 15)
            navigation
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
            switch page {
            case .chat: chat
            case .skills: scrollPage { skillCards }
            case .settings: scrollPage { settings }
            }
            if page == .chat { composer }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.94))
        .tint(teal)
        .environment(\.colorScheme, .dark)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            LinearGradient(colors: [Color(red: 0.103, green: 0.153, blue: 0.165), chromeInk, chromeInk],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 23).strokeBorder(Color.white.opacity(0.13)).allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            KidrahCharacter(mood: avatarMood, micOn: wake.visibleMicrophoneActivity.capturesAudio, musicPlaying: music.playing, unhinged: model.unhingedLook)
                .frame(width: 42, height: 42)
                .background(teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(teal.opacity(0.16)) }
            VStack(alignment: .leading, spacing: 4) {
                Text("Kidrah").font(.system(size: 22, weight: .semibold, design: .rounded))
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 5, height: 5).accessibilityHidden(true)
                    Text(voice.caption ?? statusLabel)
                        .font(.system(size: voice.caption == nil ? 11 : 9, weight: .medium))
                        .foregroundStyle(dimText)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 10)
            iconButton(voice.enabled ? "speaker.wave.2" : "speaker.slash",
                       label: voice.enabled ? "Mute spoken replies" : "Enable spoken replies",
                       active: voice.enabled, action: voice.toggle)
            iconButton(wake.enabled ? "mic.fill" : "mic.slash",
                       label: wake.enabled ? "Stop listening" : "Enable microphone",
                       active: wake.enabled, action: wake.toggle)
            iconButton("chevron.down", label: "Collapse Kidrah", action: collapse)
        }
    }

    private var avatarMood: KidrahMood {
        mood == .listening && !wake.avatarIsListening ? .calm : mood
    }

    private var statusLabel: String {
        if voice.speaking { return "Speaking · mic paused" }
        if wake.needsMicrophonePermission { return "Mic permission needed" }
        return wake.visibleMicrophoneActivity.label
    }

    private var statusColor: Color {
        model.state.stage == "offline" ? .orange : wake.enabled || voice.speaking ? teal : dimText
    }

    private var mood: KidrahMood {
        model.state.mood(working: model.submitting, listening: wake.enabled,
                         speaking: voice.speaking, hasError: model.error != nil)
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases, id: \.self) { destination in
                Button { page = destination } label: {
                    Label(destination.rawValue, systemImage: destination.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(page == destination ? .white : dimText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(page == destination ? Color.white.opacity(0.095) : .clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(.rect)
                }
                .buttonStyle(ConsoleButtonStyle())
                .accessibilityAddTraits(page == destination ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(cardBorder).allowsHitTesting(false) }
    }

    private var chat: some View {
        ScrollViewReader { proxy in
            scrollPage {
                if model.conversation.isEmpty && model.pendingTyping == nil &&
                    model.state.result == nil && model.error == nil && model.state.stage == "idle" {
                    welcome
                } else {
                    chatHistory
                }
                Color.clear.frame(height: 1).id("conversation-end").accessibilityHidden(true)
            }
            .onChange(of: model.conversation.last?.id) { _, _ in proxy.scrollTo("conversation-end", anchor: .bottom) }
            .onAppear {
                if !model.conversation.isEmpty { proxy.scrollTo("conversation-end", anchor: .bottom) }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 17)
                    .fill(LinearGradient(colors: [Color(red: 0.14, green: 0.24, blue: 0.25),
                                                  Color(red: 0.085, green: 0.15, blue: 0.17)],
                                         startPoint: .topTrailing, endPoint: .bottomLeading))
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("How can I help?")
                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                            .minimumScaleFactor(0.8)
                            .lineLimit(2)
                        Text("Say “K” or type a request.")
                            .font(.system(size: 12)).foregroundStyle(dimText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ZStack {
                        ForEach([102.0, 124.0, 146.0], id: \.self) { diameter in
                            Circle().strokeBorder(teal.opacity(0.12)).frame(width: diameter, height: diameter)
                        }
                        Circle().fill(RadialGradient(colors: [teal.opacity(0.22), .clear],
                                                     center: .center, startRadius: 0, endRadius: 70))
                            .frame(width: 145, height: 145)
                        Button(action: play) {
                            KidrahCharacter(face: KidrahFace(mood: avatarMood),
                                            pose: .standing, gaze: CGPoint(x: -0.15, y: 0.1), micOn: wake.visibleMicrophoneActivity.capturesAudio,
                                            musicPlaying: music.playing, unhinged: model.unhingedLook)
                                .frame(width: 140, height: 145)
                                .contentShape(Circle())
                        }
                        .buttonStyle(ConsoleButtonStyle())
                        .help("Say hello to K").accessibilityLabel("Say hello to K")
                    }
                    .frame(width: 148, height: 149)
                }
                .padding(.horizontal, 19)
                .padding(.vertical, 11)
            }
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(teal.opacity(0.16)).allowsHitTesting(false) }
            HStack(spacing: 8) {
                quickAction("Focus session", symbol: "scope") { page = .skills }
                quickAction("Look at my screen", symbol: "macwindow") {
                    if screenReactions.enabled { perform("What’s on my screen?") }
                    else { screenReactions.toggle() }
                }
            }
        }
    }

    private var chatHistory: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let problem = model.error ?? screenReactions.status {
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.state.stage != "idle" && model.state.stage != "chat" {
                Label(model.state.message, systemImage: model.state.stage == "done" ? "checkmark.circle" : "bolt.circle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(dimText)
            }
            if let pending = model.pendingTyping {
                card {
                    Text(pending.recipient.map { "Draft for " + $0 } ?? "Text to insert").font(.headline)
                    Text(pending.text).textSelection(.enabled)
                    HStack {
                        if !model.localOnly, let target = pending.target {
                            Button("Insert in " + (target.app.localizedName ?? "app")) { Task { await model.insertDraft() } }
                        } else if !model.localOnly && pending.recipient == nil && !AXIsProcessTrusted() {
                            Button("Enable typing", action: TypingTarget.requestAccess)
                        }
                        if model.localOnly {
                            Button("Save locally", action: model.saveDraftLocally)
                        } else {
                            Button("Copy", action: model.copyDraft)
                        }
                        Button("Dismiss", action: model.discardDraft)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let result = model.state.result { card { details(result) } }
            ForEach(model.conversation) { message in
                let mine = message.role == "user"
                VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                    Text(mine ? "You" : "K")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(dimText)
                    Text(message.content)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 12)
                        .background(mine ? teal.opacity(0.13) : cardFill, in: RoundedRectangle(cornerRadius: 11))
                }
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                .padding(mine ? .leading : .trailing, 32)
            }
            if model.submitting {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working…") }
                    .foregroundStyle(dimText).accessibilityLabel("Kidrah is working")
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            Image(systemName: "bubble.left").foregroundStyle(dimText).accessibilityHidden(true)
            TextField("Talk to K…", text: $model.typedCommand)
                .textFieldStyle(.plain)
                .onSubmit(sendCommand)
                .accessibilityLabel("Command for Kidrah")
            Button(action: sendCommand) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(chromeInk)
                    .frame(width: 31, height: 31)
                    .background(teal, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(ConsoleButtonStyle())
            .accessibilityLabel("Run command")
            .disabled(model.typedCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(model.submitting)
        .padding(.leading, 12)
        .padding([.trailing, .vertical], 5)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(cardBorder).allowsHitTesting(false) }
        .padding(.horizontal, 22)
        .padding(.top, 7)
        .padding(.bottom, 17)
    }

    private var skillCards: some View {
        VStack(alignment: .leading, spacing: 12) {
            card {
                cardTitle("Play with K", symbol: "sparkles")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                    ForEach(KidrahPlay.allCases, id: \.self) { action in
                        Button(action.rawValue) { interact(action) }
                    }
                }
            }
            focusCard
            checklistCard
            choiceCard
            card {
                cardTitle("Notes & timers", symbol: "note.text")
                Text("Save a thought or set a countdown by asking K.").foregroundStyle(dimText)
                Button("View notes and timers") { showsTools.toggle() }
                    .popover(isPresented: $showsTools, arrowEdge: .trailing) { QuickToolsView(tools: model.quickTools) }
            }
            card {
                cardTitle("Screen", symbol: "macwindow")
                HStack {
                    quickAction("What’s on screen?", symbol: "eye") { perform("What’s on my screen?") }
                    quickAction("Draft a reply", symbol: "pencil") { perform("Draft a reply to this chat") }
                }
                .disabled(model.submitting)
            }
            card {
                cardTitle("Chrome forms", symbol: "list.bullet.rectangle")
                Text(model.state.browserHost.map { "Connected to " + $0 } ?? "Click Kidrah on the Chrome form tab to connect.")
                    .font(.caption).foregroundStyle(dimText)
                HStack {
                    Button("Suggest answers") { page = .chat; Task { await model.queue("suggest") } }
                    primaryAction("Fill form") { page = .chat; Task { await model.queue("fill") } }
                    Spacer()
                    Button("Sample form", action: model.demo)
                }
                .disabled(model.submitting || model.state.stage == "running")
                Toggle("Use another site", isOn: $model.editingSite).disabled(model.localOnly)
                if model.editingSite && !model.localOnly {
                    TextField("Active tab or an HTTPS URL", text: $model.site).accessibilityLabel("Allowed site origin")
                }
                Button("Edit profile", action: model.editProfile)
            }
        }
        .buttonStyle(.bordered)
    }

    private var focusCard: some View {
        card {
            cardTitle("Focus session", symbol: "scope")
            if let focus = skills.focus {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let left = focus.remaining(at: timeline.date)
                    HStack(alignment: .firstTextBaseline) {
                        Text(Duration.seconds(ceil(left)).formatted(.time(pattern: .minuteSecond)))
                            .font(.system(size: 31, weight: .medium, design: .rounded)).monospacedDigit()
                            .accessibilityLabel("Focus time remaining")
                            .accessibilityValue(QuickTools.describe(Int(ceil(left))))
                        Spacer()
                        Text(focus.end == nil ? "Paused" : "In focus").font(.caption.weight(.medium)).foregroundStyle(teal)
                    }
                    ProgressView(value: 1 - left / focus.length).tint(teal).accessibilityLabel("Focus progress")
                }
                HStack {
                    Button(focus.end == nil ? "Resume" : "Pause") {
                        model.useSkill(focus.end == nil ? .resumeFocus : .pauseFocus, as: focus.end == nil ? "Resume focus" : "Pause focus")
                    }
                    Button("End") { model.useSkill(.stopFocus, as: "End focus") }
                }
            } else {
                Text(skills.focusNotice ?? "Set aside time for one thing. K will tell you when it’s up.")
                    .foregroundStyle(skills.focusNotice == nil ? dimText : teal)
                HStack {
                    Picker("Duration", selection: $focusMinutes) {
                        ForEach([5, 15, 25, 45, 60], id: \.self) { Text("\($0) min").tag($0) }
                    }
                    .pickerStyle(.menu).fixedSize()
                    Spacer()
                    primaryAction("Start focus") {
                        model.useSkill(.startFocus(focusMinutes), as: "Focus for \(focusMinutes) minutes")
                    }
                }
            }
        }
    }

    private var checklistCard: some View {
        card {
            cardTitle("Checklist", symbol: "checkmark.circle")
            HStack(spacing: 7) {
                TextField("Add a task", text: $taskTitle).onSubmit(addTask)
                iconButton("plus", label: "Add task", active: true, action: addTask)
                    .disabled(taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let pending = skills.checklist.filter { !$0.done }
            let completed = skills.checklist.filter(\.done)
            ForEach(pending) { checklistRow($0) }
            if pending.isEmpty { Text("Nothing to do yet.").foregroundStyle(dimText) }
            if !completed.isEmpty {
                DisclosureGroup("\(completed.count) completed", isExpanded: $showsCompleted) {
                    VStack(alignment: .leading) {
                        ForEach(completed) { checklistRow($0) }
                        Button("Clear completed", role: .destructive) { confirmClear = true }
                    }
                }
                .confirmationDialog("Clear completed tasks?", isPresented: $confirmClear) {
                    Button("Clear completed", role: .destructive) { skillFeedback = skills.clearCompleted() }
                }
            }
            if !skillFeedback.isEmpty { Text(skillFeedback).font(.caption).foregroundStyle(dimText) }
        }
    }

    private func checklistRow(_ item: InteractiveSkills.ChecklistItem) -> some View {
        Button { skillFeedback = skills.toggle(item.id) } label: {
            Label(item.title, systemImage: item.done ? "checkmark.circle.fill" : "circle")
                .strikethrough(item.done).foregroundStyle(item.done ? dimText : .white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(item.done ? "Completed" : "Open")
        .accessibilityHint(item.done ? "Reopen task" : "Mark complete")
    }

    private func addTask() {
        let value = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let before = skills.checklist.count
        skillFeedback = skills.run(.addTask(value))
        if skills.checklist.count > before { taskTitle = "" }
    }

    private var choiceCard: some View {
        card {
            cardTitle("Pick for me", symbol: "dice")
            HStack(spacing: 8) {
                TextField("Tea, coffee, or water", text: $choices)
                    .accessibilityLabel("Options to pick from")
                    .onSubmit(makeChoice)
                Button("Pick", action: makeChoice)
                    .disabled(SkillCommand.options(in: choices).count < 2)
            }
            if let picked = skills.lastChoice {
                Label(picked, systemImage: "sparkle").foregroundStyle(teal).textSelection(.enabled)
            }
        }
    }

    private func makeChoice() {
        let options = SkillCommand.options(in: choices)
        guard options.count >= 2 else { return }
        model.useSkill(.choose(options), as: "Pick between " + options.joined(separator: ", "))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            card {
                cardTitle("Appearance", symbol: "sparkles")
                Toggle("Unhinged mode", isOn: $model.unhingedLook)
                    .help("Wear the devil costume")
            }
            card {
                cardTitle("Voice & listening", symbol: "waveform")
                Button { voice.refreshVoices(); showsVoices.toggle() } label: {
                    Label("Choose K’s voice", systemImage: "waveform")
                }
                .accessibilityLabel("Voice options")
                .popover(isPresented: $showsVoices, arrowEdge: .leading) { voiceOptions }
                Picker("Speech engine", selection: Binding(get: { wake.speechEngine }, set: { wake.selectSpeechEngine($0) })) {
                    ForEach(SpeechEngine.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.menu)
                Text("English · \(wake.speechEngineLabel)")
                    .font(.caption).foregroundStyle(dimText)
                Toggle("Hold to talk only", isOn: Binding(get: { wake.holdOnly }, set: { wake.setHoldOnly($0) }))
                Picker("Microphone", selection: Binding(get: { wake.microphoneID }, set: { wake.selectMicrophone($0) })) {
                    Text("Automatic · Avoid Bluetooth").tag("")
                    ForEach(wake.availableMicrophones) { microphone in Text(microphone.name + (microphone.bluetooth ? " · Call audio" : "")).tag(microphone.id) }
                    if !wake.microphoneID.isEmpty, !wake.availableMicrophones.contains(where: { $0.id == wake.microphoneID }) {
                        Text("Selected microphone unavailable").tag(wake.microphoneID)
                    }
                }
                .onAppear { wake.refreshMicrophones() }
                Text(wake.visibleMicrophoneActivity.label).font(.caption.weight(.medium))
                if let status = wake.status, !status.hasPrefix("Listening for") {
                    Text(status).font(.caption).foregroundStyle(dimText)
                }
                if let heard = wake.lastHeard {
                    Text("Last heard: \(heard)").font(.caption).foregroundStyle(dimText).lineLimit(2)
                }
                Button("Listen now") { voice.stop(); wake.listenNow() }
                Toggle("Use recent chat as context", isOn: $model.useHistory)
                Text("Off keeps only the latest exchange on screen. Saved notes and checklists are separate.")
                    .font(.caption).foregroundStyle(dimText)
                Button("Clear chat and draft") { voice.stop(); model.clearConversation() }
                    .disabled(model.submitting)
                Text(wake.holdOnly ? "Hold Control–Option–K and say “K” followed by your request." :
                     "Say “K” and your request. If you pause after “K,” wait for “Heard K · speak now.”")
                    .font(.caption).foregroundStyle(dimText)
                if wake.needsMicrophonePermission {
                    Button("Open Microphone Settings", action: wake.openMicrophoneSettings)
                }
            }
            card {
                cardTitle("Desktop access", symbol: "lock.shield")
                Toggle("Allow external destinations", isOn: Binding(
                    get: { model.allowExternalDestinations },
                    set: { allowed in Task { await model.setExternalDestinations(allowed) } }
                ))
                .disabled(model.submitting)
                Text(model.localOnly
                    ? "Local only. Dictation stays in Kidrah. Form tools use the sample form."
                    : "Websites and other apps may transmit data they receive. This permission resets when Kidrah closes.")
                    .font(.caption).foregroundStyle(dimText)
                Toggle("Allow music streaming", isOn: $model.allowMusicStreaming)
                    .disabled(model.submitting)
                    .help("Send only the requested song and artist to the music service.")
                Toggle("Share screen or window", isOn: Binding(get: { screenReactions.enabled },
                                                               set: { _ in screenReactions.toggle() }))
                    .help("Choose which window or display to share with Kidrah")
                    .disabled(screenReactions.choosingWindow)
                if let status = screenReactions.status { Text(status).font(.caption).foregroundStyle(dimText) }
                Toggle("Dance to music", isOn: Binding(get: { music.enabled }, set: { _ in music.toggle() }))
                    .disabled(music.starting)
                Toggle("Walk between windows", isOn: $motion.followsWindows)
                if let problem = music.problem { Text(problem).font(.caption).foregroundStyle(dimText) }
            }
            card { typingSetup }
        }
        .buttonStyle(.bordered)
    }

    private var typingSetup: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let trusted = AXIsProcessTrusted()
            VStack(alignment: .leading, spacing: 9) {
                cardTitle("Keyboard typing", symbol: "keyboard")
                Label(trusted ? "Accessibility access granted" : "Accessibility access is off",
                      systemImage: trusted ? "checkmark.circle.fill" : "lock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(trusted ? teal : dimText)
                if trusted {
                    Text("Click a text field and say “K, type this: hello.” Test typing in TextEdit without the microphone.")
                        .foregroundStyle(dimText)
                    Button("Test in TextEdit", action: model.prepareTypingTest).disabled(model.submitting || model.localOnly)
                } else {
                    Text("In Privacy & Security → \(TypingTarget.permissionPaneName), turn on Kidrah. If it already shows on, remove that entry and add Kidrah from Applications again.")
                        .foregroundStyle(dimText)
                    Button("Open Privacy & Security", action: TypingTarget.requestAccess)
                }
                if let status = model.typingTestStatus { Text(status).font(.caption).foregroundStyle(dimText) }
            }
        }
    }

    private func scrollPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 5)
                .padding(.bottom, 14)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: .infinity)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(cardFill, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(cardBorder).allowsHitTesting(false) }
    }

    private func cardTitle(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).font(.system(size: 15, weight: .semibold))
        } icon: {
            Image(systemName: symbol).foregroundStyle(teal).frame(width: 18)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func iconButton(_ symbol: String, label: String, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? teal : dimText)
                .frame(width: 30, height: 30)
                .background(active ? teal.opacity(0.11) : cardFill, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ConsoleButtonStyle())
        .help(label).accessibilityLabel(label)
    }

    private func quickAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(cardFill, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(cardBorder).allowsHitTesting(false) }
                .contentShape(.rect)
        }
        .buttonStyle(ConsoleButtonStyle())
    }

    private func primaryAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(chromeInk)
                .padding(.horizontal, 12)
                .frame(minHeight: 29)
                .background(teal, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ConsoleButtonStyle())
    }

    private func perform(_ command: String) {
        page = .chat
        Task { await model.queue(command: command) }
    }

    private var voiceOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("K’s voice").font(.headline)
            if voice.availablePresets.isEmpty {
                Text("Install a male English voice in System Settings → Accessibility → Read & Speak.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(voice.availablePresets) { preset in
                        HStack(spacing: 12) {
                            Button {
                                voice.select(preset)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: voice.selectedID == preset.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(voice.selectedID == preset.id ? teal : .secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.label)
                                        Text(preset.style).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Use \(preset.label), \(preset.style)")
                            .accessibilityAddTraits(voice.selectedID == preset.id ? .isSelected : [])

                            Button { voice.preview(preset) } label: {
                                Image(systemName: "play.fill")
                            }
                            .help("Preview \(preset.label)")
                            .accessibilityLabel("Preview \(preset.label)")
                        }
                    }
                }
                .padding(.vertical, 3)
                .padding(.trailing, 8)
            }
            .frame(height: min(360, CGFloat(max(1, voice.availablePresets.count)) * 42))

        }
        .padding(14)
        .frame(width: 252)
    }

    private func sendCommand() {
        page = .chat
        Task { await model.queue(command: model.typedCommand) }
    }

    private func details(_ result: RunResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !result.filled.isEmpty {
                Label("Filled and verified", systemImage: "checkmark.circle").font(.subheadline.weight(.semibold))
                Text(result.filled.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            if let suggestions = result.spokenSuggestions {
                Button("Read suggestions aloud") { voice.say(suggestions) }
                    .disabled(!voice.enabled)
            }
            ForEach(Array(result.suggestions.enumerated()), id: \.offset) { _, item in
                detailRow(item.label, item.detail)
            }
            ForEach(Array(result.failed.enumerated()), id: \.offset) { _, item in
                detailRow(item.label, item.detail)
            }
            if result.limitReached { Text("Run Fill again to continue.").foregroundStyle(.secondary) }
            DisclosureGroup("Tool trace") {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(result.trace.enumerated()), id: \.offset) { _, event in
                        Text(event.tool).font(.caption.monospaced())
                        Text(event.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
        .font(.callout)
    }

    private func detailRow(_ label: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.isEmpty ? "Unnamed field" : label).fontWeight(.medium)
            Text(detail).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}

private struct ConsoleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.44)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

private struct QuickToolsView: View {
    @ObservedObject var tools: QuickTools

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Timers").font(.headline)
                if let alert = tools.lastAlert { Text(alert).font(.callout).foregroundStyle(teal) }
                if tools.timers.isEmpty { Text("No active timers").foregroundStyle(.secondary) }
                ForEach(tools.timers) { timer in
                    Text(timer.end, style: .timer).monospacedDigit()
                }
                if !tools.timers.isEmpty {
                    Button("Cancel all timers") { _ = tools.run(.cancelTimers) }
                }
                Divider()
                Text("Notes").font(.headline)
                if tools.notes.isEmpty { Text("No saved notes").foregroundStyle(.secondary) }
                ForEach(tools.notes) { note in
                    Text(note.text).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .frame(width: 270, height: 270)
    }
}

private struct FloatingKidrah: View {
    @ObservedObject var model: BuddyModel
    @ObservedObject var wake: WakeListener
    @ObservedObject var voice: KidrahVoice
    @ObservedObject var motion: CompanionMotion
    @ObservedObject var screenReactions: ScreenReactions
    @ObservedObject var music: MusicReactions
    @ObservedObject var skills: InteractiveSkills
    let open: () -> Void
    let move: (CGPoint, CGPoint) -> Void
    let drop: (CGPoint) -> Void
    let greet: () -> Void
    let reset: () -> Void

    private var microphoneBadge: some View {
        let activity = wake.visibleMicrophoneActivity
        let symbol: String = switch activity {
        case .off: "mic.slash"
        case .paused: "pause.fill"
        case .unavailable: "exclamationmark.circle"
        case .heard, .armed: "checkmark.circle.fill"
        case .missed: "mic.badge.xmark"
        case .held, .checking: "waveform"
        default: "mic.fill"
        }
        let tint: Color = switch activity {
        case .paused, .unavailable, .missed: .orange
        case .off: .white.opacity(0.8)
        default: .mint
        }
        return Label(activity.label, systemImage: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(red: 0.09, green: 0.13, blue: 0.15), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 1) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    var body: some View {
        let mood = model.state.mood(
            working: model.submitting, listening: wake.enabled,
            speaking: voice.speaking, hasError: model.error != nil
        )
        let ambient = mood == .calm || mood == .listening || (mood == .happy || mood == .concerned) && model.feedbackIsOld
        let passive: KidrahFace = switch screenReactions.cue {
        case .success: .happy
        case .problem: .concerned
        case nil: motion.ambientFace
        }
        let face: KidrahFace = voice.speaking ? .speaking
            : wake.avatarIsListening || motion.pose == .walking ? .listening
            : motion.pose == .carried || motion.ambientFace == .delighted ? .delighted
            : motion.preview ?? (ambient && music.playing ? .grooving
            : ambient && skills.focus?.end != nil ? .focused
            : ambient ? passive : KidrahFace(mood: mood))
        let dancing = face == .grooving
        let pose: KidrahPose = face == .sleepy ? .sleeping : face == .sipping ? .sitting : motion.pose
        Button(action: open) {
            KidrahCharacter(face: face, pose: pose, gaze: motion.gaze, micOn: wake.visibleMicrophoneActivity.capturesAudio,
                            musicPlaying: dancing, groove: music.bounce, unhinged: model.unhingedLook)
                .frame(width: DesktopPlacement.characterSize.width, height: DesktopPlacement.characterSize.height)
                .overlay(alignment: .top) {
                    if let caption = voice.caption {
                        Text(caption)
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 7))
                            .frame(maxWidth: 128)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    microphoneBadge.padding(.bottom, 3)
                }
                .contentShape(Rectangle().inset(by: 12))
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            DragGesture(minimumDistance: 5)
                .onChanged { move($0.location, $0.startLocation) }
                .onEnded { drop($0.location) }
        )
        .contextMenu {
            if voice.speaking { Button("Stop speaking", action: voice.stop) }
            Button("Say hello", action: greet)
            Toggle("Unhinged mode", isOn: $model.unhingedLook)
            ForEach(KidrahPlay.allCases, id: \.self) { action in
                Button(action.rawValue) { motion.preview(action.face) }
            }
            Button("Return to corner", action: reset)
        }
        .accessibilityLabel("Open Kidrah")
        .accessibilityValue("\(KidrahAvatar.select(face: face, pose: pose, musicPlaying: dancing, unhinged: model.unhingedLook).name), \(pose.rawValue), \(wake.visibleMicrophoneActivity.label)")
        .help("Click to open. Drag to move.")
    }
}

@MainActor
private final class BuddyApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let panel = BuddyPanel()
    private let model = BuddyModel()
    private let service = LocalCompanionService()
    private var menuItem: NSStatusItem?
    private var listenHotKey: EventHotKeyRef?
    private var pushToTalkKey: EventHotKeyRef?
    private var listenHotKeyHandler: EventHandlerRef?
    private let wake = WakeListener()
    private let voice = KidrahVoice()
    private let motion = CompanionMotion()
    private var screenReactions: ScreenReactions { model.screenReactions }
    private let music = MusicReactions()
    private var expanded = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["KIDRAH_MANAGED"] != nil,
           let bundleID = Bundle.main.bundleIdentifier {
            let path = Bundle.main.bundleURL.resolvingSymlinksInPath()
            let ownPID = ProcessInfo.processInfo.processIdentifier
            for instance in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                where instance.processIdentifier != ownPID && instance.bundleURL?.resolvingSymlinksInPath() == path {
                instance.terminate()
            }
        }
        service.startIfNeeded()
        installListenHotKey()
        installMenu()
        panel.styleMask = [.borderless, .nonactivatingPanel]
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.title = "Kidrah"
        panel.delegate = self
        model.onReply = { [weak voice] text in voice?.say(text) }
        model.onPlay = { [weak self] action in self?.playInteraction(action) }
        model.onComeHere = { [weak self] in self?.summonFromMenu() }
        model.onChromeTab = { [weak self] direction in
            guard let self, !expanded else { return }
            motion.chromeTabChanged(direction: direction)
        }
        let announce: (String) -> Void = { [weak self] alert in
            self?.motion.play()
            self?.voice.say(alert)
        }
        model.quickTools.onAlert = announce
        model.skills.onAlert = announce
        model.skills.onChoice = { [weak motion] in motion?.play() }
        voice.onPlaybackChange = { [weak wake] speaking in wake?.setPausedForReply(speaking) }
        wake.previewOpening = DesktopCommand.earlyOpening
        wake.onEarlyOpen = { [weak model] app, id in model?.openEarly(app, utterance: id) }
        wake.onWake = { [weak self] command, id in
            guard let self else { return }
            Task { await model.queue(command: command, spoken: true, utterance: id) }
        }
        motion.restore()
        if UserDefaults.standard.bool(forKey: "kidrahPanelExpanded") { showPanel() }
        else { showCharacter() }
        wake.restoreListening()
        music.restore()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(desktopSpaceChanged),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        Task {
            while !Task.isCancelled {
                if !expanded {
                    let pointer = NSEvent.mouseLocation
                    if motion.isCarrying && NSEvent.pressedMouseButtons & 1 == 0 {
                        motion.release(at: CGPoint(x: motion.frame.midX, y: motion.frame.midY))
                    }
                    motion.tick(pointer: pointer, lively: voice.speaking || model.submitting ||
                                model.state.stage == "running" || model.state.stage == "queued" ||
                                screenReactions.cue != nil || music.playing || model.skills.focus?.end != nil)
                    applyCharacterFrame()
                }
                try? await Task.sleep(for: .milliseconds(motion.pose == .walking ? 32 : 180))
            }
        }
        Task {
            while !Task.isCancelled {
                music.refresh()
                try? await Task.sleep(for: .milliseconds(music.enabled ? 75 : 350))
            }
        }
        Task {
            while !Task.isCancelled {
                await model.poll()
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let listenHotKey { UnregisterEventHotKey(listenHotKey) }
        if let pushToTalkKey { UnregisterEventHotKey(pushToTalkKey) }
        if let listenHotKeyHandler { RemoveEventHandler(listenHotKeyHandler) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if expanded { savePanelPosition() }
        service.stop()
    }

    @objc private func desktopSpaceChanged() {
        motion.desktopSpaceChanged()
    }

    func windowDidMove(_ notification: Notification) {
        if expanded { savePanelPosition() }
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.title = "K"
        item.button?.toolTip = "Kidrah"
        let menu = NSMenu()
        for (title, action, key) in [
            ("Open Kidrah", #selector(openFromMenu), ""),
            ("Show companion", #selector(showFromMenu), ""),
            ("Come here", #selector(summonFromMenu), ""),
            (listenHotKey == nil ? "Listen now" : "Listen now (⌥K)", #selector(listenFromMenu), ""),
            ("Type pending text", #selector(typeFromMenu), ""),
            ("Quit Kidrah", #selector(quitFromMenu), "q"),
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            menu.addItem(entry)
        }
        item.menu = menu
        menuItem = item
    }

    private func installListenHotKey() {
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr,
                  hotKey.signature == 0x4B445248 else { return OSStatus(eventNotHandledErr) }
            let buddy = Unmanaged<BuddyApp>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == kEventHotKeyPressed
            let identifier = hotKey.id
            Task { @MainActor in
                if identifier == 1, pressed { buddy.listenFromMenu() }
                if identifier == 2 {
                    if pressed { buddy.voice.stop(); buddy.wake.beginPushToTalk() }
                    else { buddy.wake.endPushToTalk() }
                }
            }
            return noErr
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &listenHotKeyHandler)
        guard status == noErr else { return }
        let id = EventHotKeyID(signature: 0x4B445248, id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &listenHotKey)
        let held = EventHotKeyID(signature: 0x4B445248, id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey), held,
                            GetApplicationEventTarget(), 0, &pushToTalkKey)
    }

    @objc private func openFromMenu() { showPanel() }
    @objc private func showFromMenu() { showCharacter() }
    @objc private func listenFromMenu() {
        voice.stop()
        wake.listenNow()
        voice.signalWake(standalone: true)
    }
    @objc private func summonFromMenu() {
        if expanded { showCharacter() }
        motion.comeHere(near: NSEvent.mouseLocation)
        applyCharacterFrame()
    }
    @objc private func typeFromMenu() { Task { await model.typePending() } }
    @objc private func quitFromMenu() { NSApplication.shared.terminate(nil) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(typeFromMenu) else { return true }
        return !model.submitting && !model.localOnly && model.pendingTyping.map { $0.recipient == nil } == true
    }

    private func showPanel() {
        guard !expanded else {
            panel.orderFrontRegardless()
            return
        }
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        let view = BuddyView(model: model, wake: wake, voice: voice, screenReactions: screenReactions, music: music,
                             skills: model.skills, motion: motion, collapse: { [weak self] in self?.showCharacter() },
                             play: { [weak self] in self?.greet() },
                             interact: { [weak self] action in self?.playInteraction(action) })
        panel.contentView = NSHostingView(rootView: view.clipShape(.rect(cornerRadius: 23)))
        let size = BuddyView.size
        let defaultOrigin = CGPoint(x: motion.frame.maxX - size.width, y: motion.frame.minY)
        let saved = UserDefaults.standard.array(forKey: "kidrahPanelOrigin") as? [Double]
        let restoredOrigin = saved.flatMap { coordinates -> CGPoint? in
            guard coordinates.count == 2, coordinates.allSatisfy(\.isFinite) else { return nil }
            return CGPoint(x: coordinates[0], y: coordinates[1])
        }
        let restoredScreen = restoredOrigin.flatMap { origin in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)) }
        }
        let screen = restoredScreen ?? NSScreen.screens.first {
            $0.frame.contains(CGPoint(x: motion.frame.midX, y: motion.frame.midY))
        } ?? NSScreen.main
        let origin = restoredScreen == nil ? defaultOrigin : restoredOrigin ?? defaultOrigin
        let frame = CGRect(origin: origin, size: size)
        panel.setFrame(screen.map { DesktopPlacement.clamp(frame, to: $0.visibleFrame) } ?? frame, display: true)
        expanded = true
        UserDefaults.standard.set(true, forKey: "kidrahPanelExpanded")
        savePanelPosition()
        panel.orderFrontRegardless()
    }

    private func showCharacter() {
        if expanded { savePanelPosition() }
        expanded = false
        UserDefaults.standard.set(false, forKey: "kidrahPanelExpanded")
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        let view = FloatingKidrah(model: model, wake: wake, voice: voice, motion: motion, screenReactions: screenReactions, music: music,
            skills: model.skills,
            open: { [weak self] in
                guard let self else { return }
                if voice.speaking && wake.enabled { voice.stop() }
                else { showPanel() }
            },
            move: { [weak self] location, start in
                guard let self else { return }
                let anchor = CGPoint(x: start.x, y: panel.frame.height - start.y)
                motion.carry(at: characterScreenPoint(location), grabbedAt: anchor)
                applyCharacterFrame()
            },
            drop: { [weak self] location in
                guard let self else { return }
                motion.release(at: characterScreenPoint(location))
                applyCharacterFrame()
            },
            greet: { [weak self] in self?.greet() },
            reset: { [weak self] in
                self?.motion.resetPosition()
                self?.applyCharacterFrame()
            })
        panel.contentView = NSHostingView(rootView: view)
        applyCharacterFrame()
        if panel.isKeyWindow { panel.resignKey() }
        panel.orderFrontRegardless()
    }

    private func savePanelPosition() {
        let origin = panel.frame.origin
        UserDefaults.standard.set([Double(origin.x), Double(origin.y)], forKey: "kidrahPanelOrigin")
    }

    private func greet() {
        motion.play()
        voice.say("Hey there!")
    }

    private func playInteraction(_ action: KidrahPlay) {
        if expanded { showCharacter() }
        motion.preview(action.face)
    }

    private func characterScreenPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: panel.frame.minX + location.x, y: panel.frame.maxY - location.y)
    }

    private func applyCharacterFrame() {
        if panel.frame != motion.frame { panel.setFrame(motion.frame, display: true) }
    }
}

@main
private enum Launcher {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.contains("--list-devices") {
            for device in VoiceInput.devices() { print(device.name) }
            return
        }
        if arguments.contains("--dry-run"), let index = arguments.firstIndex(of: "--text"),
           arguments.indices.contains(arguments.index(after: index)) {
            let command = arguments[arguments.index(after: index)]
            if let plan = DesktopCommand.plan(command) {
                for action in plan { print(action) }
            } else {
                print("No built-in desktop action matched.")
            }
            return
        }
        let app = NSApplication.shared
        let delegate = BuddyApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
