import AppKit
import Foundation
import Testing
@testable import NitKit

/// A repository in memory. Answers for one token and records what it is told.
private final class FakeGitHub: @unchecked Sendable {
    struct Issue {
        var title = "Old title"
        var body: String
        var comments: [Int: String] = [:]
        /// The comments someone else wrote.
        var strangers: Set<Int> = []
        var isPullRequest = false
        var createdAt = "2030-01-01T00:00:00Z"
    }
    struct Call {
        let method, path: String
        let body: [String: Any]
        let contentType: String
        var name: String { "\(method) \(path)" }
    }

    let token = "ghp_\(UUID().uuidString.replacing("-", with: ""))"
    private let lock = NSLock()
    private var stored: [Int: Issue]
    private var head: String?
    private var log: [Call] = []
    private var made = 0
    private let failing: String?
    private var conflicts: [Int]
    private var held: DispatchSemaphore?
    private let branch: (message: String, entries: [String])
    /// Answers a call with this name instead.
    private var answers: [String: (status: Int, json: String)] = [:]
    private var changes: [String: (inout Issue) -> Void] = [:]

    /// - Parameters:
    ///   - head: The commit the branch for screenshots is at. Nil when there is no such branch.
    ///   - failing: How the calls start that always fail.
    ///   - conflicts: What moving the branch answers before it works.
    init(_ issues: [Int: Issue] = [:], head: String? = nil, failing: String? = nil, conflicts: [Int] = [], branch: (String, [String]) = ("Renn: upload screenshots", ["renn"])) {
        self.branch = branch
        (stored, self.head, self.failing, self.conflicts) = (issues, head, failing, conflicts)
        StubbedServer.answer(token) { request in
            let answer = try self.answer(request)
            if let held = self.lock.withLock({ self.held }) { _ = held.wait(timeout: .now() + 10) }
            return answer
        }
    }

    var client: GitHubClient { GitHubClient(urlSession: StubbedServer.session) }
    var calls: [Call] { lock.withLock { log } }
    var writes: [String] { calls.filter { $0.method != "GET" }.map(\.name) }
    subscript(_ number: Int) -> Issue { lock.withLock { stored[number]! } }
    var issueCount: Int { lock.withLock { stored.count } }
    func bodies(of name: String) -> [[String: Any]] { calls.filter { $0.name == name }.map(\.body) }
    /// Everything anyone could read in the issues.
    var everything: String { lock.withLock { stored.values.map { $0.title + $0.body + $0.comments.values.joined() }.joined() } }

    func answer(_ name: String, _ json: String, status: Int = 200) { lock.withLock { answers[name] = (status, json) } }
    /// Someone changes issue 1 as soon as this is called.
    func on(_ name: String, change: @escaping (inout Issue) -> Void) { lock.withLock { changes[name] = change } }
    func issueJSON(_ number: Int, repo: String = "acme/web", body: String) throws -> String {
        try json(fields(number, Issue(body: body), repo: repo)).1
    }

    func hold() { lock.withLock { held = DispatchSemaphore(value: 0) } }
    func release() {
        lock.withLock {
            held?.signal()
            held = nil
        }
    }

    private func answer(_ request: StubbedServer.Request) throws -> (status: Int, json: String) {
        try lock.withLock {
            let prefix = "https://api.github.com/repos/acme/web/"
            guard request.url.hasPrefix(prefix) else { return (404, #"{"message":"Not Found"}"#) }
            let path = String(request.url.dropFirst(prefix.count).prefix { $0 != "?" })
            let method = request.method
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let call = Call(method: method, path: path, body: body, contentType: request.contentType)
            log.append(call)
            if let answer = answers[call.name] { return answer }
            if let change = changes[call.name] { change(&stored[1]!) }
            if let failing, call.name.hasPrefix(failing) { return (500, #"{"message":"GitHub is down"}"#) }
            made += 1
            let sha = String(format: "%040x", made)
            let parts = path.split(separator: "/").map(String.init)
            switch (method, parts[0], parts.count) {
            case ("GET", "git", _) where parts[1] == "ref":
                return try head.map { try json(["object": ["sha": $0]]) } ?? (404, #"{"message":"Not Found"}"#)
            case ("GET", "git", _) where parts[1] == "trees":
                return try json(["tree": branch.entries.map { ["path": $0, "type": $0.contains(".") ? "blob" : "tree"] }])
            case ("GET", "git", _): return try json(["message": branch.message, "tree": ["sha": "tree-of-\(parts[2])"]])
            case (_, "git", _) where parts[1] == "refs":
                if !conflicts.isEmpty {
                    head = "theirs"
                    return (conflicts.removeFirst(), #"{"message":"Reference update failed"}"#)
                }
                head = body["sha"] as? String
                return try json(["object": ["sha": head!]])
            case (_, "git", _): return try json(["sha": sha])
            case ("GET", "issues", 1): return try json(stored.sorted { $0.key > $1.key }.map { issue($0.key) })
            case ("POST", "issues", 1):
                let number = (stored.keys.max() ?? 0) + 1
                stored[number] = Issue(title: body["title"] as! String, body: body["body"] as! String)
                return try json(issue(number))
            case (_, "issues", 3) where parts[1] == "comments":
                let id = Int(parts[2])!
                guard let owner = stored.first(where: { $0.value.comments[id] != nil })?.key else { return (404, #"{"message":"Not Found"}"#) }
                if method == "PATCH" { stored[owner]!.comments[id] = (body["body"] as! String) }
                return try json(comment(id, of: owner))
            case ("GET", "issues", 3): return try json(stored[Int(parts[1])!]!.comments.keys.map { comment($0, of: Int(parts[1])!) })
            case (_, "issues", 3):
                stored[Int(parts[1])!]!.comments[100 + made] = (body["body"] as! String)
                return try json(["id": 100 + made])
            default:
                let number = Int(parts[1])!
                guard stored[number] != nil else { return (404, #"{"message":"Not Found"}"#) }
                if method == "PATCH" { (stored[number]!.title, stored[number]!.body) = (body["title"] as! String, body["body"] as! String) }
                return try json(issue(number))
            }
        }
    }

    private func comment(_ id: Int, of number: Int) -> [String: Any] {
        [
            "id": id, "body": stored[number]!.comments[id]!, "issue_url": "https://api.github.com/repos/acme/web/issues/\(number)",
            "user": ["id": stored[number]!.strangers.contains(id) ? 2 : 1],
        ]
    }

    private func issue(_ number: Int) -> [String: Any] { fields(number, stored[number]!, repo: "acme/web") }

    private func fields(_ number: Int, _ issue: Issue, repo: String) -> [String: Any] {
        var fields: [String: Any] = [
            "number": number, "title": issue.title, "body": issue.body, "created_at": issue.createdAt,
            "html_url": "https://github.com/\(repo)/issues/\(number)", "repository_url": "https://api.github.com/repos/\(repo)", "user": ["id": 1],
        ]
        if issue.isPullRequest { fields["pull_request"] = ["url": "u"] }
        return fields
    }

    private func json(_ value: Any) throws -> (Int, String) {
        (200, String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self))
    }
}

/// Saves events into a session, as the controller does.
private final class Saved: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: QASession
    init(_ session: QASession) { stored = session }
    var session: QASession { lock.withLock { stored } }
    @Sendable func record(_ event: LinearShipEvent) { lock.withLock { stored.record(event, in: .github) } }
}

private func tracked(_ key: String) -> String { "Old\n\n_Tracked by Renn · `\(key)`_" }
private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), jpeg = Data([0xFF, 0xD8, 0xFF])
private func context(_ key: String) -> String { "Old context\n\n_Renn context · `\(key)`_" }

@Suite struct GitHubTests {
    private static let files = ["pins/1.png", "pins/1-crop.jpg", "pins/2.png", "pins/2-crop.jpg", "recording.mp4"]

    /// Alpha and Bravo, with a story around them.
    private func session() -> QASession {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        var session = QASession(
            id: "s", startedAt: start, endedAt: start + 60, title: "Generated name", isAutoGeneratedTitle: true,
            pins: zip(1..., ["Alpha", "Bravo"]).map { index, name in
                PinItem(
                    index: index, createdAt: start + Double(index), title: name, note: "\(name) is broken.", appName: "Arc",
                    annotatedImagePath: "pins/\(index).png", croppedImagePath: "pins/\(index)-crop.jpg", consoleErrors: ["\(name)Error"]
                )
            },
            transcriptSegments: [TranscriptSegment(offsetSeconds: 1, text: "Spoken story.")], videoPath: "recording.mp4"
        )
        session.summary = "The whole summary."
        return session
    }

    private func key(_ kind: String, _ pin: PinItem) -> String { "renn-\(kind)-s-\(pin.id.uuidString.lowercased())" }

    /// As filed earlier, each highlight in the issue with this number.
    private func filed(_ numbers: [Int], grouped: Bool) -> QASession {
        var session = session()
        for (index, number) in numbers.enumerated() {
            session.pins[index].githubIssueNumber = number
            session.pins[index].githubIssueRepo = "acme/web"
            session.pins[index].githubIncludesWalkthrough = grouped
            session.pins[index].githubSubmissionKey = key(grouped ? "session" : "pin", session.pins[grouped ? 0 : index])
            session.pins[index].githubAssetURLs = [:]
        }
        return session
    }

    private func withFiles(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "nit-github-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory.appending(path: "pins"), withIntermediateDirectories: true)
        for name in Self.files {
            let start = name.hasSuffix("png") ? png : name.hasSuffix("jpg") ? jpeg : Data()
            try (start + Data(name.utf8)).write(to: directory.appending(path: name))
        }
        try await body(directory)
    }

    @discardableResult
    private func ship(_ session: QASession, to github: FakeGitHub, grouped: Bool = false, label: String = "", in directory: URL? = nil) async throws -> QASession {
        let saved = Saved(session)
        _ = try await github.client.shipSession(
            session, directory: directory ?? URL(filePath: "/nonexistent"), token: github.token, repo: "acme/web", label: label,
            grouped: grouped, onProgress: saved.record
        )
        return saved.session
    }

    private func update(_ session: QASession, in github: FakeGitHub, pinIDs: [UUID]? = nil) async throws -> [LinearIssueResult] {
        try await github.client.updateShippedIssues(in: session, pinIDs: pinIDs, directory: URL(filePath: "/nonexistent"), token: github.token)
    }

    // MARK: Login and repository

    @Test func theSavedTokenComesFirstThenTheEnvironmentThenTheCLI() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "nit-github-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let old = FakeKeychain([KeychainHelper.githubAccount: "from-keychain"])
        let keys = KeychainHelper(credentials: CredentialsStore(baseURL: base), legacy: old.legacy)
        let both = ["GITHUB_TOKEN": "one", "GH_TOKEN": "two"]
        #expect(keys.resolveGitHubToken(environment: [:], cli: { nil }) == .missing)
        #expect(keys.resolveGitHubToken(environment: [:], cli: { " gho_cli\n" }) == .found(key: "gho_cli", source: .githubCLI))
        #expect(keys.resolveGitHubToken(environment: ["GH_TOKEN": "two"], cli: { "gho_cli" }).key == "two")
        #expect(keys.resolveGitHubToken(environment: both, cli: { "gho_cli" }) == .found(key: "one", source: .environment))
        try keys.forGitHub.saveKey("saved", account: KeychainHelper.githubAccount)
        var asked = false
        #expect(keys.resolveGitHubToken(environment: both, cli: { asked = true; return nil }) == .found(key: "saved", source: .saved))
        #expect(!asked)
        let file = base.appending(path: CredentialsStore.fileName)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        try Data("broken".utf8).write(to: file)
        #expect(keys.resolveGitHubToken(environment: both, cli: { "gho_cli" }) == .denied)
        // The Keychain was neither read nor changed.
        #expect(old.reads == 0 && old.accounts == [KeychainHelper.githubAccount])
    }

    @Test func theCLIRunsWithoutAShellAndNeverForLong() {
        #expect(CommandLineTool.output(of: "/bin/echo", ["$HOME; id"]) == "$HOME; id\n")
        #expect(CommandLineTool.output(of: "/usr/bin/false", []) == nil && CommandLineTool.output(of: "/nonexistent/gh", []) == nil)
        let start = ContinuousClock.now
        #expect(CommandLineTool.output(of: "/bin/sleep", ["20"], within: 0.2) == nil)
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test func onlyARealRepositoryNameIsAccepted() async throws {
        for name in ["acme/web", "A-1/b_c.d", "acme/.github"] { #expect(GitHubRepository(name)?.name == name) }
        let invalid = [
            "", "acme", "/web", "acme/", "acme/web/x", "acme/..", "../web", "acme/a..b", "./web", "acme/.", "acme/web?x", "acme/web#x",
            "acme/we b", " acme/web", "acme/web\n", "acme/%2e", "acme\\web", "https://github.com/acme/web", "acmé/web",
        ]
        let github = FakeGitHub()
        for name in invalid {
            #expect(GitHubRepository(name) == nil, "\(name)")
            await #expect(throws: NitError.githubRepoInvalid) {
                _ = try await github.client.shipSession(
                    session(), directory: URL(filePath: "/nonexistent"), token: github.token, repo: name, grouped: false
                )
            }
        }
        var tampered = filed([1, 1], grouped: true)
        for index in 0...1 { tampered.pins[index].githubIssueRepo = "acme/web/../../user" }
        await #expect(throws: NitError.self) { _ = try await update(tampered, in: github) }
        #expect(github.calls.isEmpty)
    }

    // MARK: Screenshots

    @Test func theFirstScreenshotsStartABranchWithoutHistory() async throws {
        try await withFiles { directory in
            let github = FakeGitHub()
            var session = session()
            session.pins[1].isSelectedForExport = false
            let saved = try await ship(session, to: github, in: directory)
            #expect(github.writes == [
                "POST git/blobs", "POST git/blobs", "POST git/trees", "POST git/commits", "POST git/refs", "POST issues", "POST issues/1/comments",
            ])
            #expect(github.bodies(of: "POST git/commits")[0]["parents"] as? [String] == [])
            #expect(github.bodies(of: "POST git/refs")[0]["ref"] as? String == "refs/heads/renn-assets")
            let tree = github.bodies(of: "POST git/trees")[0]
            #expect(tree["base_tree"] == nil)
            #expect((tree["tree"] as? [[String: String]])?.map { $0["path"] } == ["renn/s/1.png", "renn/s/1-crop.jpg"])
            // Neither the recording nor what is unchecked.
            let blobs = github.bodies(of: "POST git/blobs").compactMap { Data(base64Encoded: $0["content"] as! String) }
            #expect(blobs == [png + Data("pins/1.png".utf8), jpeg + Data("pins/1-crop.jpg".utf8)])
            let commit = try #require(github.bodies(of: "POST git/refs")[0]["sha"] as? String)
            let url = "https://github.com/acme/web/blob/\(commit)/renn/s/1.png?raw=true"
            #expect(github[1].body.contains("![Annotated](\(url))"))
            #expect(github[1].comments.values.joined().contains("blob/\(commit)/renn/s/1-crop.jpg?raw=true)"))
            #expect(saved.pins[0].githubAssetURLs?["pins/1.png"] == url && saved.pins[0].uploadedAssetURLs.isEmpty)
            #expect(!github.everything.contains("mp4") && !github.everything.contains("ecording"))
        }
    }

    @Test(arguments: [[], [409], [422]], [nil, "abc"])
    func laterScreenshotsGoOnTopOfTheBranch(conflicts: [Int], head: String?) async throws {
        try await withFiles { directory in
            let github = FakeGitHub(head: head, conflicts: conflicts)
            try await ship(session(), to: github, grouped: true, in: directory)
            let latest = conflicts.isEmpty ? head : "theirs"
            #expect(github.bodies(of: "POST git/commits").count == conflicts.count + 1 && github.issueCount == 1)
            #expect(github.bodies(of: "POST git/commits").last?["parents"] as? [String] == [latest].compactMap(\.self))
            #expect(github.bodies(of: "POST git/trees").last?["base_tree"] as? String == latest.map { "tree-of-\($0)" })
            if latest != nil { #expect(github.bodies(of: "PATCH git/refs/heads/renn-assets").last?["force"] as? Bool == false) }
            // Only ever that one branch, and the files themselves once.
            #expect(github.calls.filter { $0.path.contains("ref") }.allSatisfy { $0.path.hasSuffix("/renn-assets") || $0.body["ref"] as? String == "refs/heads/renn-assets" })
            #expect(github.writes.count { $0 == "POST git/blobs" } == 4)
        }
    }

    @Test func aSecondConflictFilesNothing() async throws {
        try await withFiles { directory in
            let github = FakeGitHub(head: "abc", conflicts: [409, 422])
            await #expect(throws: NitError.githubRequestFailed("Reference update failed", status: 422)) {
                try await ship(session(), to: github, in: directory)
            }
            #expect(github.issueCount == 0)
        }
    }

    // MARK: Shipping

    @Test func anIssueHasTwoLayersAndNoSecrets() async throws {
        let github = FakeGitHub()
        var session = session()
        let secret = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        session.pins[0].note = "Alpha is broken with \(secret)."
        session.pins[0].consoleErrors = ["Bad token \(secret)"]
        session.pins[0].linearIssueIdentifier = "ACME-1"
        let saved = try await ship(session, to: github, grouped: true, label: " bug ")
        let issue = github[1]
        #expect(issue.title == "Generated name" && github.bodies(of: "POST issues")[0]["labels"] as? [String] == ["bug"])
        #expect(issue.body.contains("The whole summary.") && issue.body.contains("Bravo is broken.") && !issue.body.contains("BravoError"))
        #expect(issue.body.hasSuffix("\n\n_Tracked by Renn · `\(key("session", session.pins[0]))`_"))
        let comment = try #require(issue.comments.values.first)
        #expect(comment.hasPrefix("## Full Walkthrough & Technical Context") && comment.contains("Spoken story.") && comment.contains("BravoError"))
        #expect(comment.hasSuffix("\n\n_Renn context · `\(key("session", session.pins[0]))`_"))
        #expect(!github.everything.contains(secret))
        #expect(saved.pins.allSatisfy { $0.githubIssueNumber == 1 && $0.githubIssueRepo == "acme/web" && $0.githubIncludesWalkthrough == true })
        #expect(saved.pins[0].githubIssueURL == "https://github.com/acme/web/issues/1")
        // What is known about Linear stays as it is.
        #expect(saved.pins.map(\.linearIssueIdentifier) == ["ACME-1", nil] && saved.pins.allSatisfy { $0.linearSubmissionKey == nil })
        #expect(try JSONDecoder.nit.decode(QASession.self, from: JSONEncoder.nit.encode(saved)).pins == saved.pins)
    }

    @Test func leavingAHighlightOutKeepsTheStoryPrivate() async throws {
        let github = FakeGitHub()
        var session = session()
        session.pins[0].apply(StructuredTicketResult(title: "T", note: "Rewritten knowing Bravo."), context: [UUID()])
        session.pins[1].isSelectedForExport = false
        let saved = try await ship(session, to: github, grouped: true)
        #expect(github.everything.contains("Alpha is broken.") && saved.pins[0].githubIncludesWalkthrough == false)
        // Not even once what was left out is deleted.
        var later = saved
        later.pins.remove(at: 1)
        _ = try await update(later, in: github)
        for text in ["Bravo", "summary", "Spoken", "Generated"] { #expect(!github.everything.contains(text), "\(text)") }
    }

    @Test func aWalkthroughWithoutHighlightsIsOneIssue() async throws {
        let github = FakeGitHub()
        var session = session()
        session.pins = []
        var saved = try await ship(session, to: github)
        #expect(saved.githubIssueNumber == 1 && saved.githubIncludesWalkthrough == true && saved.walkthroughIssueIdentifier == nil)
        #expect(github[1].body.hasSuffix("`renn-walkthrough-s`_"))
        saved.summary = "Newer summary."
        #expect(try await update(saved, in: github).map(\.identifier) == ["#1"] && github[1].body.contains("Newer summary."))
        session.transcriptSegments = []
        await #expect(throws: NitError.self) { try await ship(session, to: github) }
        #expect(github.issueCount == 1)
    }

    /// The first attempt filed the issue, but that was never saved.
    @Test(arguments: [true, false])
    func aRetryFindsTheIssueInsteadOfFilingItAgain(hasComment: Bool) async throws {
        var session = session()
        let keys = session.pins.map { key("pin", $0) }
        session.pins[0].githubSubmissionKey = keys[0]
        let github = FakeGitHub([
            4: .init(body: tracked(keys[0]), comments: hasComment ? [9: context(keys[0])] : [:]),
            5: .init(body: "> " + tracked(keys[0]).replacing("\n", with: "\n> ") + "\n\nSame here"),
            6: .init(body: tracked(keys[0]), isPullRequest: true), 7: .init(body: tracked(keys[0] + "b")),
        ])
        let saved = try await ship(session, to: github)
        #expect(saved.pins.map(\.githubIssueNumber) == [4, 8] && github[8].title == "Bravo")
        #expect(github.writes == (hasComment ? [] : ["POST issues/4/comments"]) + ["POST issues", "POST issues/8/comments"])
    }

    @Test func aFailedCommentIsReportedOnceEverythingIsFiled() async throws {
        let github = FakeGitHub(failing: "POST issues/")
        let session = session()
        let saved = Saved(session)
        let error = await #expect(throws: NitError.self) {
            _ = try await github.client.shipSession(
                session, directory: URL(filePath: "/nonexistent"), token: github.token, repo: "acme/web", grouped: false, onProgress: saved.record
            )
        }
        #expect(error?.errorDescription == "Created #1, #2. Couldn’t add the context comment to #1, #2: GitHub is down")
        #expect(saved.session.pins.map(\.githubIssueNumber) == [1, 2])
    }

    @Test func aCancelledShipWritesNothingMore() async throws {
        let github = FakeGitHub()
        let session = session()
        await #expect(throws: CancellationError.self) {
            _ = try await github.client.shipSession(
                session, directory: URL(filePath: "/nonexistent"), token: github.token, repo: "acme/web", grouped: false
            ) { event in
                if case .submitting = event { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(github.calls.isEmpty)
    }

    /// Filed when Renn was called Nit: found by a retry, and updated in place with its key and its screenshots.
    @Test func issuesFiledByNitStayOurs() async throws {
        func former(_ text: String) -> String { text.replacing("Renn ", with: "Nit ") }
        let sha = String(repeating: "a", count: 40), url = "https://github.com/acme/web/blob/\(sha)/nit/s/1.png?raw=true"
        var session = filed([1], grouped: false)
        let key = key("pin", session.pins[0]).replacing("renn-", with: "nit-")
        session.pins[0].githubSubmissionKey = key
        session.pins[0].githubAssetURLs = ["pins/1.png": url]
        let github = FakeGitHub([1: .init(body: former(tracked(key)), comments: [9: former(context(key))])])
        _ = try await update(session, in: github)
        #expect(github.writes == ["PATCH issues/1", "PATCH issues/comments/9"])
        #expect(github[1].body.contains(url) && github[1].body.hasSuffix("_Tracked by Renn · `\(key)`_"))
        _ = try await update(session, in: github)
        #expect(github.writes.count == 4)

        var unsaved = self.session()
        unsaved.pins.removeLast()
        unsaved.pins[0].githubSubmissionKey = key
        let retried = FakeGitHub([4: .init(body: former(tracked(key)), comments: [9: former(context(key))])])
        #expect(try await ship(unsaved, to: retried).pins.map(\.githubIssueNumber) == [4] && retried.writes.isEmpty)

        var walkthrough = self.session()
        walkthrough.pins = []
        (walkthrough.githubIssueNumber, walkthrough.githubIssueRepo) = (1, "acme/web")
        let whole = FakeGitHub([1: .init(body: former(tracked("nit-walkthrough-s")))])
        #expect(try await update(walkthrough, in: whole).map(\.identifier) == ["#1"])
        #expect(whole[1].body.hasSuffix("_Tracked by Renn · `nit-walkthrough-s`_"))
    }

    @Test func aLongTextIsCutButKeepsItsMarker() {
        let body = GitHubClient.body(String(repeating: "Line 🙂\n", count: 20_000), "_marker_")
        #expect(body.utf16.count < 65_536 && body.hasSuffix("Line 🙂\n\n_The rest was too long for GitHub._\n\n_marker_"))
    }

    // MARK: Updating

    @Test func onlyItsOwnIssueAndCommentsAreRewritten() async throws {
        let session = filed([1, 2], grouped: false)
        let keys = session.pins.map { key("pin", $0) }
        let foreign = [
            21: "Theirs", 22: context(keys[1]), 23: "> _Renn context · `\(keys[0])`_\n\nThanks!", 24: context(keys[0]) + "\n\nThanks!",
        ]
        let github = FakeGitHub([
            1: .init(body: tracked(keys[0]).replacing("\n", with: "\r\n"), comments: foreign.merging([20: context(keys[0])]) { $1 }),
            2: .init(body: tracked(keys[1])),
        ])
        #expect(try await update(session, in: github).map(\.identifier) == ["#1", "#2"])
        #expect(github.writes == ["PATCH issues/1", "PATCH issues/comments/20", "PATCH issues/2", "POST issues/2/comments"])
        #expect(github[1].title == "Alpha" && github[1].comments[20]?.contains("AlphaError") == true)
        for (id, body) in foreign { #expect(github[1].comments[id] == body) }
        #expect(!github[1].body.contains("Bravo") && github[1].body.hasSuffix("_Tracked by Renn · `\(keys[0])`_"))
    }

    @Test(arguments: ["Theirs", "marker of another", "quoted", "another after it", "text after it"])
    func anIssueWithoutTheExactMarkerIsLeftAlone(what: String) async throws {
        let session = filed([1, 1], grouped: true)
        let key = key("session", session.pins[0])
        let body = switch what {
        case "marker of another": tracked(key + "b")
        case "quoted": "> _Tracked by Renn · `\(key)`_"
        case "another after it": tracked(key) + "\n\n" + tracked("renn-session-other-a")
        case "text after it": tracked(key) + "\n\nCopied from the other one."
        default: what
        }
        let github = FakeGitHub([1: .init(body: body)])
        let error = await #expect(throws: NitError.self) { _ = try await update(session, in: github) }
        #expect(error?.errorDescription?.contains("#1 doesn’t end with this session’s Renn marker") == true)
        #expect(github.writes.isEmpty)
    }

    @Test func uncheckedHighlightsAreNeverSentAgain() async throws {
        try await withFiles { directory in
            var session = filed([1, 1], grouped: true)
            let key = key("session", session.pins[0])
            let github = FakeGitHub([1: .init(body: tracked(key), comments: [5: context(key)])])
            session.pins[1].isSelectedForExport = false
            _ = try await github.client.updateShippedIssues(in: session, pinIDs: nil, directory: directory, token: github.token)
            #expect(github.everything.contains("Alpha is broken.") && github.writes.count { $0 == "POST git/blobs" } == 2)
            for text in ["Bravo", "summary", "Spoken", "s/2"] { #expect(!github.everything.contains(text), "\(text)") }
            let count = github.calls.count
            session.pins[0].isSelectedForExport = false
            for ids in [nil, session.pins.map(\.id)] { #expect(try await update(session, in: github, pinIDs: ids).isEmpty) }
            #expect(try await github.client.shipSession(
                session, directory: directory, token: github.token, repo: "acme/web", grouped: true
            ).isEmpty)
            #expect(github.calls.count == count)
        }
    }

    /// #1: acme/web#4 became acme/new#9, and acme/web has a #9 of its own.
    @Test(arguments: ["followed", "redirect"])
    func aTransferredIssueNeverLeadsToAnother(how: String) async throws {
        try await withFiles { directory in
            let session = filed([4], grouped: false)
            let key = key("pin", session.pins[0])
            let github = FakeGitHub([9: .init(body: "Theirs")])
            if how == "redirect" {
                github.answer("GET issues/4", "https://api.github.com/repos/acme/web/issues/9", status: 301)
                github.answer("GET issues/9", try github.issueJSON(4, body: tracked(key)))
            } else {
                github.answer("GET issues/4", try github.issueJSON(9, repo: "acme/new", body: tracked(key)))
            }
            let error = await #expect(throws: NitError.self) {
                _ = try await github.client.updateShippedIssues(in: session, pinIDs: nil, directory: directory, token: github.token)
            }
            #expect(error?.errorDescription?.contains("moved") == true)
            #expect(github.calls.map(\.name) == ["GET issues/4"] && github[9].body == "Theirs")
        }
    }

    /// #2
    @Test func aRewriteNeverReachesAnotherRepository() async throws {
        var session = filed([1, 2], grouped: false)
        session.pins[0].apply(StructuredTicketResult(title: "T", note: "Rewritten knowing Bravo."), context: [UUID()])
        for (repo, isShared) in [("acme/other", false), ("acme/web", true)] {
            session.pins[1].githubIssueRepo = repo
            let github = FakeGitHub([1: .init(body: tracked(key("pin", session.pins[0])))])
            _ = try await update(session, in: github, pinIDs: [session.pins[0].id])
            #expect(github.everything.contains("Alpha is broken.") != isShared && github.everything.contains("Bravo") == isShared)
        }
    }

    /// #3
    @Test func onlyTheCommentNitWroteIsRewritten() async throws {
        var session = filed([1], grouped: false)
        session.pins.remove(at: 1)
        let key = key("pin", session.pins[0])
        func github(_ comments: [Int: String], strangers: Set<Int> = []) -> FakeGitHub {
            FakeGitHub([1: .init(body: tracked(key), comments: comments, strangers: strangers)])
        }
        // Not known which one it is: a second one, or the only one is someone else's.
        for unclear in [github([5: context(key), 6: context(key)]), github([6: context(key)], strangers: [6])] {
            await #expect(throws: NitError.linearCommentsOutdated(["#1"], updated: ["#1"], reason: "It isn’t clear which comment is Renn’s, so all were left unchanged.")) {
                _ = try await update(session, in: unclear)
            }
            #expect(unclear.writes == ["PATCH issues/1"])
        }
        let saved = Saved(session)
        func updateSaving(_ github: FakeGitHub) async throws {
            _ = try await github.client.updateShippedIssues(
                in: saved.session, pinIDs: nil, directory: URL(filePath: "/nonexistent"), token: github.token, onProgress: saved.record
            )
        }
        try await updateSaving(github([5: context(key)]))
        #expect(saved.session.pins[0].githubCommentID == 5)
        #expect(try JSONDecoder.nit.decode(QASession.self, from: JSONEncoder.nit.encode(saved.session)).pins[0].githubCommentID == 5)
        let copied = github([5: context(key), 6: context(key)])
        try await updateSaving(copied)
        #expect(copied.writes == ["PATCH issues/1", "PATCH issues/comments/5"])
        // Its own, but reused for something else since.
        let reused = github([5: "Mine now", 6: context(key)])
        await #expect(throws: NitError.self) { try await updateSaving(reused) }
        #expect(reused.writes == ["PATCH issues/1"])
    }

    /// #3
    @Test func aRetryRefusesToChooseBetweenCopies() async throws {
        var session = session()
        let key = key("pin", session.pins[0])
        session.pins[0].githubSubmissionKey = key
        let copies = FakeGitHub([4: .init(body: tracked(key)), 5: .init(body: tracked(key))])
        let error = await #expect(throws: NitError.self) { try await ship(session, to: copies) }
        #expect(error?.errorDescription?.contains("#4, #5 end with the same Renn marker") == true && copies.writes.isEmpty)
        let quoted = FakeGitHub([4: .init(body: tracked(key) + "\n\nMore of my own.")])
        #expect(try await ship(session, to: quoted).pins.map(\.githubIssueNumber) == [5, 6])
    }

    /// #4: neither a link to another file in the session nor something that only is called an image.
    @Test func onlyRealImagesAreUploaded() async throws {
        try await withFiles { directory in
            let files = FileManager.default
            for (name, target) in [("pins/1.png", "../recording.mp4"), ("pins/1-crop.jpg", "2-crop.jpg")] {
                try files.removeItem(at: directory.appending(path: name))
                try files.createSymbolicLink(atPath: directory.appending(path: name).path, withDestinationPath: target)
            }
            try Data("recording".utf8).write(to: directory.appending(path: "pins/2.png"))
            var session = session()
            session.pins[1].croppedImagePath = nil
            let github = FakeGitHub()
            try await ship(session, to: github, in: directory)
            #expect(github.issueCount == 2 && !github.calls.contains { $0.path.hasPrefix("git/") })
        }
    }

    /// M6
    @Test(arguments: [("Release", ["renn"]), ("Renn: upload screenshots", ["renn", "src"]), ("Renn: upload screenshots", ["renn.txt"])])
    func aBranchNitDidNotMakeIsLeftAlone(message: String, entries: [String]) async throws {
        try await withFiles { directory in
            let github = FakeGitHub(head: "abc", branch: (message, entries))
            let error = await #expect(throws: NitError.self) { try await ship(session(), to: github, in: directory) }
            #expect(error?.errorDescription?.contains("renn-assets branch that Renn didn’t make") == true && github.writes.isEmpty)
        }
    }

    /// M7
    @Test func onlyTheExactAddressOfAScreenshotIsReused() async throws {
        let sha = String(repeating: "a", count: 40), start = "https://github.com/acme/web/blob/"
        let good = "\(start)\(sha)/renn/s/1.png?raw=true"
        let bad = [
            good.replacing("/s/", with: "/other/"), good.replacing("1.png", with: "2.png"), good.replacing(sha, with: "main"), good + "&x",
            good.replacing("acme/web", with: "acme/webs"), "\(start)\(sha)/x/renn/s/1.png?raw=true",
        ]
        for url in [good] + bad {
            var session = filed([1], grouped: false)
            session.pins[0].githubAssetURLs = ["pins/1.png": url]
            let github = FakeGitHub([1: .init(body: tracked(key("pin", session.pins[0])))])
            _ = try await update(session, in: github)
            #expect(github[1].body.contains("![Annotated]") == (url == good), "\(url)")
        }
    }

    /// M8
    @Test func aMarkerRemovedDuringTheUploadsStopsTheUpdate() async throws {
        try await withFiles { directory in
            let session = filed([1], grouped: false)
            let github = FakeGitHub([1: .init(body: tracked(key("pin", session.pins[0])))])
            github.on("POST git/refs") { $0.body = "Taken over" }
            await #expect(throws: NitError.self) {
                _ = try await github.client.updateShippedIssues(in: session, pinIDs: nil, directory: directory, token: github.token)
            }
            #expect(github[1].body == "Taken over" && github.writes.last == "POST git/refs")
        }
    }

    /// M10
    @Test func errorsNeverShowASecret() async throws {
        let secret = "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        let session = filed([1], grouped: false)
        let github = FakeGitHub()
        for json in [#"{"message":"Bad \#(secret)"}"#, #"{"message":"password: hunter2horse"}"#, #"{"message":"Bad \#(github.token)"}"#] {
            github.answer("GET issues/1", json, status: 500)
            let text = try #require(await #expect(throws: NitError.self) { _ = try await update(session, in: github) }?.errorDescription)
            #expect(text.contains("REDACTED") && !text.contains(secret) && !text.contains("hunter2") && !text.contains(github.token))
        }
        struct Offline: LocalizedError { let errorDescription: String? }
        let token = "offline-\(UUID().uuidString)"
        StubbedServer.answer(token) { _ in throw Offline(errorDescription: "No route with \(secret)") }
        let offline = await #expect(throws: NitError.self) {
            _ = try await github.client.updateShippedIssues(in: session, pinIDs: nil, directory: URL(filePath: "/nonexistent"), token: token)
        }
        #expect(offline?.errorDescription?.contains(secret) == false)
        let invalid = await #expect(throws: NitError.self) {
            _ = try await github.client.shipSession(session, directory: URL(filePath: "/"), token: github.token, repo: secret, grouped: false)
        }
        #expect(invalid.map { "\($0) \($0.localizedDescription)" }?.contains(secret) == false)
    }

    /// L11
    @Test func everythingSentIsLabelledAsJSON() async throws {
        let github = FakeGitHub()
        try await ship(session(), to: github)
        #expect(github.calls.allSatisfy { $0.contentType == ($0.method == "GET" ? "" : "application/json; charset=utf-8") })
    }

    /// L12
    @Test func theSameNumberInTwoRepositoriesIsToldApart() async throws {
        var session = filed([42, 42], grouped: false)
        #expect(session.linked(to: .github).linearIssueIdentifiers() == ["#42"])
        session.pins[1].githubIssueRepo = "acme/api"
        #expect(session.linked(to: .github).linearIssueIdentifiers() == ["acme/web#42", "acme/api#42"])
        let error = await #expect(throws: NitError.self) { _ = try await update(session, in: FakeGitHub()) }
        #expect(error?.errorDescription?.contains("acme/web#42, acme/api#42") == true)
    }

    @Test func anOutdatedCommentIsReported() async throws {
        let session = filed([1, 1], grouped: true)
        let key = key("session", session.pins[0])
        let github = FakeGitHub([1: .init(body: tracked(key), comments: [5: context(key)])], failing: "PATCH issues/comments")
        await #expect(throws: NitError.linearCommentsOutdated(["#1"], updated: ["#1"], reason: "GitHub is down")) {
            _ = try await update(session, in: github)
        }
    }

    @Test func olderSessionsAndSettingsStillLoad() throws {
        let json = String(decoding: try JSONEncoder.nit.encode(session()), as: UTF8.self)
        #expect(!json.contains("github"))
        #expect(try JSONDecoder.nit.decode(QASession.self, from: Data(json.utf8)).pins[0].githubIssueNumber == nil)
        #expect(try JSONDecoder().decode(NitSettings.self, from: Data("{}".utf8)).githubRepo == "")
        var settings = NitSettings()
        (settings.githubRepo, settings.githubLabel) = ("acme/web", "bug")
        #expect(try JSONDecoder().decode(NitSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }
}

// MARK: - Review

private struct Rewriter: TicketPolishing {
    var availability = OnDeviceAvailability.available
    var gate: RenderGate?

    func polish(_ ticket: TicketInput) async throws -> StructuredTicketResult {
        await gate?.pass()
        return StructuredTicketResult(title: "Rewritten title", note: "Rewritten note.")
    }

    func summarizeSessionTitle(for input: SessionTitleInput) async throws -> String? { "Rewritten session" }
}

@MainActor
@Suite(.serialized) struct GitHubReviewTests {
    /// Two dictated highlights, shipped to GitHub one by one through the review and the real client.
    private func withReview(
        _ github: FakeGitHub, polisher: Rewriter = Rewriter(), isShipped: Bool = true, cli: (@Sendable () -> String?)? = nil, _ body: @MainActor (SessionReviewModel, SessionController, SessionStore) async throws -> Void
    ) async throws {
        var environment = SessionEnvironment(polisher: polisher)
        environment.github = github.client
        environment.githubCLIToken = cli ?? { nil }
        try await withController(environment, configure: { $0.githubRepo = "acme/web" }) { controller, store, _ in
            if cli == nil {
                try KeychainHelper(credentials: CredentialsStore(baseURL: store.baseURL)).forGitHub
                    .saveKey(github.token, account: KeychainHelper.githubAccount)
            }
            let id = try await store.createSession().id
            for offset in 0...1 {
                let segment = TranscriptSegment(offsetSeconds: Double(offset), text: "Button \(offset + 1) does nothing.")
                try await store.addTranscriptSegment(segment, sessionID: id)
                var pin = dictatedPin(segment.text, from: [segment.id])
                (pin.linearIssueIdentifier, pin.linearIssueURL) = ("ACME-\(offset)", "https://linear.app/x/issue/ACME-\(offset)")
                try await store.addPin(pin, annotatedPNG: isShipped ? nil : png, croppedPNG: nil, sessionID: id)
            }
            let model = SessionReviewModel(
                session: try await store.finalizeSession(id: id) { MarkdownExporter.renderSession($0, sessionDirectory: $1) },
                directory: store.directory(for: id), totalBytes: 0, groupIssues: false,
                actions: controller.reviewActions(for: id), polisher: polisher
            )
            model.trackers = [.linear, .github]
            controller.review.model = model
            #expect(model.shipTitle(for: .github) == "Ship to GitHub" && !model.canShip && model.canShip(to: .github))
            if isShipped { await model.ship(to: .github).value }
            #expect(model.errorMessage == nil)
            try await body(model, controller, store)
            model.cancelPolishing()
        }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func shippingShowsTheLinksNextToThoseOfLinear() async throws {
        let github = FakeGitHub()
        try await withReview(github) { model, _, store in
            #expect(model.issues(in: .github).map(\.identifier) == ["#1", "#2"] && model.linearIssues.map(\.identifier) == ["ACME-0", "ACME-1"])
            #expect(model.canUpdate(in: .github) && model.shipTitle(for: .github) == "Update in GitHub")
            let stored = try await store.loadSession(id: model.session.id)
            #expect(stored.pins.map(\.githubIssueNumber) == [1, 2] && stored.pins.map(\.linearIssueIdentifier) == ["ACME-0", "ACME-1"])
            model.binding(model.session.pins[1].id, \.isSelectedForExport, default: true).wrappedValue = false
            #expect(model.shipTitle(for: .github) == "Update #1")
            model.binding(model.session.pins[0].id, \.note, default: "").wrappedValue = "Mine"
            await model.updateIssues(in: .github).value
            #expect(model.linearNotice == "Updated #1 in GitHub" && github[1].body.contains("Mine") && github.issueCount == 2)
        }
    }

    /// Linear has no key here, so what happens there is told next to it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment[KeychainHelper.linearAccount] == nil))
    func aRewriteUpdatesTheIssueAndHidesNoFailure() async throws {
        let github = FakeGitHub()
        try await withReview(github) { model, _, _ in
            model.polish(model.session.pins[1].id)
            await waitUntil { model.linearNotice != nil }
            #expect(model.linearNotice == """
                Rewritten — couldn’t update ACME-1: Add a Linear API key in Settings first.
                Updated #2 in GitHub
                """)
            #expect(github[2].title == "Rewritten title" && github[1].title != "Rewritten title" && !model.isUpdatingLinear)
        }
    }

    @Test(arguments: ["edit", "highlight", "leave", "delete"])
    func anUpdateUnderWayStopsOnceTheUserMovedOn(action: String) async throws {
        let github = FakeGitHub()
        try await withReview(github) { model, controller, _ in
            let (writes, calls) = (github.writes, github.calls.count)
            github.hold()
            model.polish(model.session.pins[0].id)
            await waitUntil { github.calls.count > calls }
            #expect(github.calls.last?.name == "GET issues/1" && model.isUpdatingLinear)
            switch action {
            case "edit": model.binding(model.session.pins[1].id, \.note, default: "").wrappedValue = "Half a sent"
            case "highlight": model.delete(model.session.pins[1].id)
            case "leave": controller.review.model = nil
            default: controller.deleteSession(model.session.id)
            }
            github.release()
            await waitUntil { !model.isUpdatingLinear }
            try? await Task.sleep(for: .milliseconds(100))
            #expect(github.writes == writes && model.linearNotice == nil && model.errorMessage == nil)
        }
    }

    /// #5: a ship under way is held at the login or at its first screenshot.
    @Test(arguments: ["uncheck", "edit", "transcript", "highlight", "delete"], [true, false])
    func shippingStopsOnceTheUserTakesSomethingBack(action: String, isAtLogin: Bool) async throws {
        let github = FakeGitHub(), login = DispatchSemaphore(value: 0)
        let (asked, ask) = AsyncStream<Void>.makeStream()
        let cli: @Sendable () -> String? = {
            ask.finish()
            _ = login.wait(timeout: .now() + 10)
            return github.token
        }
        try await withReview(github, isShipped: false, cli: isAtLogin ? cli : nil) { model, controller, _ in
            if !isAtLogin { github.hold() }
            let shipping = model.ship(to: .github)
            if isAtLogin { for await _ in asked {} } else { await waitUntil { !github.calls.isEmpty } }
            switch action {
            case "uncheck": model.binding(model.session.pins[1].id, \.isSelectedForExport, default: true).wrappedValue = false
            case "edit": model.binding(model.session.pins[1].id, \.note, default: "").wrappedValue = "Mine"
            case "transcript": model.removeTranscriptSegment(model.session.transcriptSegments[0].id)
            case "highlight": model.delete(model.session.pins[1].id)
            default: controller.deleteSession(model.session.id)
            }
            login.signal()
            github.release()
            await shipping.value
            #expect(github.issueCount == 0 && github.writes.isEmpty && !model.isShipping && model.errorMessage == nil)
            #expect(isAtLogin ? github.calls.isEmpty : github.calls.count == 1)
            #expect(model.linearNotice?.hasPrefix("Stopped") == true)
        }
    }

    /// #5: a ship is held at its first request while its review closes. Returns that ship.
    private func shipAndClose(_ model: SessionReviewModel, _ controller: SessionController, _ github: FakeGitHub) async -> Task<Void, Never> {
        github.hold()
        let shipping = model.ship(to: .github)
        await waitUntil { !github.calls.isEmpty }
        #expect(github.calls.map(\.name) == ["GET git/ref/heads/renn-assets"])
        #expect(await controller.review.finishEditing())
        controller.review.model = nil
        return shipping
    }

    @Test func deletingASessionStopsAShipWhoseReviewIsClosed() async throws {
        let github = FakeGitHub()
        try await withReview(github, isShipped: false) { model, controller, _ in
            let shipping = await shipAndClose(model, controller, github)
            controller.deleteSession(model.session.id)
            github.release()
            await shipping.value
            #expect(github.writes.isEmpty && github.calls.count == 1 && github.issueCount == 0)
        }
    }

    @Test(arguments: ["uncheck", "edit", "transcript", "highlight", "nothing"])
    func aReopenedReviewStopsTheShipOfTheClosedOne(change: String) async throws {
        let github = FakeGitHub()
        try await withReview(github, isShipped: false) { model, controller, store in
            let shipping = await shipAndClose(model, controller, github)
            let id = model.session.id
            let reopened = SessionReviewModel(
                session: try await store.loadSession(id: id), directory: store.directory(for: id), totalBytes: 0, groupIssues: false,
                actions: controller.reviewActions(for: id)
            )
            controller.review.model = reopened
            let second = reopened.session.pins[1].id
            switch change {
            case "uncheck": reopened.binding(second, \.isSelectedForExport, default: true).wrappedValue = false
            case "edit": reopened.binding(second, \.note, default: "").wrappedValue = "Mine"
            case "transcript": reopened.removeTranscriptSegment(reopened.session.transcriptSegments[1].id)
            case "highlight": reopened.delete(second)
            default: break
            }
            #expect(await reopened.finishEditing())
            if change == "uncheck" {
                #expect(try await store.loadSession(id: id).pins.map(\.isSelectedForExport) == [true, false])
            }
            github.release()
            await shipping.value
            if change == "nothing" {
                #expect(github.issueCount == 2 && reopened.issues(in: .github).count == 2 && reopened.linearNotice == nil)
            } else {
                #expect(github.writes.isEmpty && github.calls.count == 1 && github.issueCount == 0)
                #expect(reopened.linearNotice?.hasPrefix("Stopped") == true && reopened.errorMessage == nil)
            }
        }
    }

    /// #5: also while an update the user asked for is under way.
    @Test func uncheckingStopsAnUpdateByHand() async throws {
        let github = FakeGitHub()
        try await withReview(github) { model, _, _ in
            let (writes, calls) = (github.writes, github.calls.count)
            github.hold()
            let updating = model.updateIssues(in: .github)
            await waitUntil { github.calls.count > calls }
            model.binding(model.session.pins[1].id, \.isSelectedForExport, default: true).wrappedValue = false
            github.release()
            await updating.value
            #expect(github.writes == writes && model.errorMessage == nil && model.linearNotice?.hasPrefix("Stopped") == true)
        }
    }

    /// M9
    @Test(arguments: [true, false])
    func clearingTheRepositoryEndsUpdates(isUnderWay: Bool) async throws {
        let github = FakeGitHub()
        try await withReview(github) { model, controller, _ in
            let (writes, calls) = (github.writes, github.calls.count)
            var settings = controller.settingsStore.load()
            settings.githubRepo = " "
            if isUnderWay { github.hold() } else { try controller.applySettings(settings) }
            model.polish(model.session.pins[1].id)
            await waitUntil { isUnderWay ? github.calls.count > calls : model.linearNotice != nil }
            if isUnderWay { try controller.applySettings(settings) }
            github.release()
            await waitUntil { !model.isUpdatingLinear }
            #expect(model.session.pins[1].note == "Rewritten note." && github.writes == writes)
            #expect(github.calls.count == calls + (isUnderWay ? 1 : 0) && model.linearNotice?.contains("GitHub") != true)
        }
    }
}
