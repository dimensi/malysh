import Foundation
import Synchronization

actor DiaryAutoExport {
    typealias Authorization = @Sendable () async -> Bool
    typealias AccessValidation = @Sendable (DiaryAutoExportBinding, Authorization) async throws -> Void

    struct DeliveryIdentity: Sendable {
        let id: UUID
        let expectedRecordURI: URL?
    }

    private struct Flight {
        let identity: DeliveryIdentity
        var session: URLSession?
    }

    private let keychain: DiaryAutoExportKeychain
    private let protocolClasses: [AnyClass]?
    private let now: @Sendable () -> Date
    private let authorize: Authorization
    private let validateAccess: AccessValidation
    private let read: @Sendable (DiaryAutoExportBinding, DiaryExportRange, Date) async throws -> CompactDiaryExport
    private var flights: [UUID: Flight] = [:]
    private var pendingConsent: [UUID: UUID] = [:]
    private let deliveryStarts = Mutex<[UUID: UUID]>([:])

    init(
        authorize: @escaping Authorization,
        revalidate: @escaping @Sendable (DiaryAutoExportBinding) async throws -> Void,
        read: @escaping @Sendable (DiaryAutoExportBinding, DiaryExportRange, Date) async throws -> CompactDiaryExport,
        keychainService: String = "\(Bundle.main.bundleIdentifier ?? "dev.dimensi.malysh").diary-auto-export",
        protocolClasses: [AnyClass]? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            authorize: authorize,
            validateAccess: { binding, authorize in
                try await revalidate(binding)
                guard await authorize() else { throw DiaryAutoExportError.notEntitled }
            },
            read: read, keychainService: keychainService, protocolClasses: protocolClasses, now: now
        )
    }

    init(
        authorize: @escaping Authorization,
        validateAccess: @escaping AccessValidation,
        read: @escaping @Sendable (DiaryAutoExportBinding, DiaryExportRange, Date) async throws -> CompactDiaryExport,
        keychainService: String = "\(Bundle.main.bundleIdentifier ?? "dev.dimensi.malysh").diary-auto-export",
        protocolClasses: [AnyClass]? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        keychain = DiaryAutoExportKeychain(service: keychainService)
        self.protocolClasses = protocolClasses
        self.now = now
        self.authorize = authorize
        self.validateAccess = validateAccess
        self.read = read
    }

    func profile(for binding: DiaryAutoExportBinding) throws -> DiaryAutoExportProfile? {
        try configuration(for: binding)?.profile
    }

    func hasLocalProfile(for diaryID: UUID) throws -> Bool {
        try keychain.contains(diaryID: diaryID)
    }

    func history(for binding: DiaryAutoExportBinding) throws -> [DiaryAutoExportAttempt] {
        try configuration(for: binding)?.history ?? []
    }

    func editableHeaders(for binding: DiaryAutoExportBinding, revision: UUID) async throws -> [String: String] {
        _ = try configuration(for: binding, revision: revision)
        try await checkAccess(to: binding)
        try checkCancellation()

        return try configuration(for: binding, revision: revision).effectiveHeaders
    }

    func shortcutProfiles() throws -> [(binding: DiaryAutoExportBinding, profile: (id: UUID, revision: UUID))] {
        try keychain.configurations().filter(\.isEnabled).map { ($0.binding, ($0.id, $0.revision)) }
    }

    func save(
        for binding: DiaryAutoExportBinding,
        url address: String,
        token change: DiaryAutoExportTokenChange,
        period: DiaryExportPeriod,
        method: DiaryHTTPMethod = .post,
        headers: [String: String]? = nil
    ) throws -> DiaryAutoExportProfile {
        guard let url = URL(
                  string: address.trimmingCharacters(in: .whitespacesAndNewlines),
                  encodingInvalidCharacters: false
              ),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
              url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil,
              url.fragment(percentEncoded: true) == nil,
              components.rangeOfPort == nil || components.port.map({ (1 ... 65535).contains($0) }) == true
        else { throw DiaryAutoExportError.invalidURL }
        guard period != .custom else { throw DiaryAutoExportError.invalidPeriod }

        let previous = try configuration(for: binding)
        let sameReceiver = previous?.url == url
        let token: String?
        switch change {
        case .keep: token = sameReceiver ? previous?.token : nil
        case .remove: token = nil
        case let .replace(value):
            guard !value.isEmpty, value.utf8.allSatisfy({ (33 ... 126).contains($0) })
            else { throw DiaryAutoExportError.invalidToken }
            token = value
        }
        let headers = headers ?? (sameReceiver ? previous?.headers ?? [:] : [:])
        try DiaryAutoExportTransport.validateHeaders(headers, hasToken: token != nil)

        if let previous, sameReceiver, previous.period == period, previous.token == token,
           previous.method == method, previous.headers == headers
        {
            return previous.profile
        }
        func normalized(_ headers: [String: String]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        }
        let effectiveHeaders = DiaryAutoExportConfiguration.effectiveHeaders(headers, token: token)
        let sameDestination = sameReceiver
            && normalized(previous?.effectiveHeaders ?? [:]) == normalized(effectiveHeaders)
        let configuration = DiaryAutoExportConfiguration(
            binding: binding, id: (sameDestination ? previous?.id : nil) ?? UUID(), revision: UUID(),
            url: url, period: period, token: token, method: method, headers: headers,
            isEnabled: false, hasSuccessfulTest: false,
            history: sameDestination ? previous?.history ?? [] : []
        )
        try keychain.write(configuration)
        invalidateInFlight(for: binding.diaryID)

        return configuration.profile
    }

    func setEnabled(_ enabled: Bool, for binding: DiaryAutoExportBinding,
                    revision: UUID) async throws -> DiaryAutoExportProfile
    {
        var current = try configuration(for: binding, revision: revision)
        if enabled {
            guard current.hasSuccessfulTest else { throw DiaryAutoExportError.testRequired }
            let operationID = UUID()
            pendingConsent[binding.diaryID] = operationID
            defer {
                if pendingConsent[binding.diaryID] == operationID {
                    pendingConsent[binding.diaryID] = nil
                }
            }
            try await checkAccess(to: binding)
            try checkCancellation()
            guard pendingConsent[binding.diaryID] == operationID else { throw DiaryAutoExportError.cancelled }
            current = try configuration(for: binding, revision: revision)
        }
        if !enabled {
            invalidateInFlight(for: binding.diaryID)
        }
        guard current.isEnabled != enabled else { return current.profile }

        current.isEnabled = enabled
        current.revision = UUID()
        try keychain.write(current)
        cancelFlight(for: binding.diaryID)

        return current.profile
    }

    func remove(for binding: DiaryAutoExportBinding, revision: UUID) throws {
        _ = try configuration(for: binding, revision: revision)
        try removeLocalProfile(diaryID: binding.diaryID)
    }

    func revokeLocalConsent(diaryID: UUID) throws {
        invalidateInFlight(for: diaryID)
        guard var current = try keychain.configuration(for: diaryID), current.isEnabled else { return }
        current.isEnabled = false
        current.revision = UUID()
        try keychain.write(current)
    }

    func removeLocalProfile(diaryID: UUID) throws {
        invalidateInFlight(for: diaryID)
        try keychain.remove(for: diaryID)
    }

    func removeProfiles(for diaryIDs: Set<UUID>) throws {
        var firstError: (any Error)?
        for diaryID in diaryIDs {
            do {
                try removeLocalProfile(diaryID: diaryID)
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw firstError
        }
    }

    func removeAllProfiles() throws {
        invalidateInFlight()
        try keychain.removeAll()
    }

    func invalidateInFlight(for diaryID: UUID) {
        pendingConsent[diaryID] = nil
        cancelFlight(for: diaryID)
    }

    func activeDeliveries() -> [UUID: DeliveryIdentity] {
        flights.mapValues(\.identity)
    }

    nonisolated func invalidateDeliveryStart(for diaryID: UUID? = nil) {
        deliveryStarts.withLock {
            if let diaryID {
                $0[diaryID] = nil
            } else {
                $0.removeAll()
            }
        }
    }

    nonisolated func invalidateDeliveryStart(for diaryID: UUID, ifDeliveryIs deliveryID: UUID) {
        deliveryStarts.withLock {
            if $0[diaryID] == deliveryID {
                $0[diaryID] = nil
            }
        }
    }

    func invalidateInFlight(for diaryID: UUID, ifDeliveryIs deliveryID: UUID) {
        guard flights[diaryID]?.identity.id == deliveryID else { return }
        cancelFlight(for: diaryID)
    }

    func invalidateInFlight() {
        invalidateDeliveryStart()
        pendingConsent.removeAll()
        let current = flights
        flights.removeAll()
        for flight in current.values {
            flight.session?.invalidateAndCancel()
        }
    }

    func testConnection(for binding: DiaryAutoExportBinding, revision: UUID) async throws -> DiaryAutoExportAttempt {
        let current = try configuration(for: binding, revision: revision)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let fixtureDate = Date(timeIntervalSince1970: 1_704_110_400)
        let range = try DiaryExportPeriod.today.resolve(now: fixtureDate, calendar: calendar)

        return try await deliver(current, range: range, cutoff: fixtureDate, source: .test)
    }

    func send(
        for binding: DiaryAutoExportBinding,
        profileID: UUID,
        period: DiaryExportPeriod? = nil,
        expectedRevision: UUID? = nil,
        source: DiaryAutoExportSource
    ) async throws -> DiaryAutoExportAttempt {
        guard let current = try configuration(for: binding), current.id == profileID,
              expectedRevision == nil || current.revision == expectedRevision
        else {
            throw DiaryAutoExportError.profileChanged
        }
        let period = period ?? current.period
        guard period != .custom else { throw DiaryAutoExportError.invalidPeriod }
        guard source == .manual || source == .shortcut else { throw DiaryAutoExportError.retryUnavailable }
        let cutoff = now()
        let range = try period.resolve(now: cutoff, calendar: .current, customStart: nil, customEnd: nil)

        return try await deliver(current, range: range, cutoff: cutoff, source: source)
    }

    func sendAll(for binding: DiaryAutoExportBinding, profileID: UUID,
                 expectedRevision: UUID, source: DiaryAutoExportSource = .manual) async throws -> DiaryAutoExportAttempt
    {
        let current = try configuration(for: binding, revision: expectedRevision)
        guard current.id == profileID else { throw DiaryAutoExportError.profileChanged }
        guard source == .manual || source == .shortcut else { throw DiaryAutoExportError.retryUnavailable }
        let cutoff = now()
        let range = DiaryExportRange(start: .distantPast, endExclusive: cutoff, timeZone: TimeZone.current.identifier)

        return try await deliver(current, range: range, cutoff: cutoff, source: source)
    }

    func sendRange(for binding: DiaryAutoExportBinding, profileID: UUID,
                   expectedRevision: UUID, range: DiaryExportRange) async throws -> DiaryAutoExportAttempt
    {
        let current = try configuration(for: binding, revision: expectedRevision)
        guard current.id == profileID else { throw DiaryAutoExportError.profileChanged }
        guard range.start < range.endExclusive else { throw DiaryAutoExportError.invalidPeriod }

        return try await deliver(current, range: range, cutoff: now(), source: .manual)
    }

    func retry(_ attemptID: UUID, for binding: DiaryAutoExportBinding,
               revision: UUID) async throws -> DiaryAutoExportAttempt
    {
        let current = try configuration(for: binding, revision: revision)
        guard let attempt = current.history.first(where: { $0.id == attemptID }),
              attempt.failure != nil, attempt.source != .test, let range = attempt.range
        else { throw DiaryAutoExportError.retryUnavailable }

        return try await deliver(current, range: range, cutoff: now(), source: .retry)
    }

    private func deliver(
        _ configuration: DiaryAutoExportConfiguration,
        range: DiaryExportRange,
        cutoff: Date,
        source: DiaryAutoExportSource
    ) async throws -> DiaryAutoExportAttempt {
        let binding = configuration.binding
        let diaryID = binding.diaryID
        let id = UUID()
        let attemptedAt = source == .test ? now() : cutoff
        let journalRange = source == .test ? nil : range
        guard flights[diaryID] == nil else { throw DiaryAutoExportError.alreadySending }
        guard source == .test || configuration.isEnabled else { throw DiaryAutoExportError.notEnabled }
        flights[diaryID] = Flight(identity: DeliveryIdentity(id: id, expectedRecordURI: binding.expectedRecordURI))
        deliveryStarts.withLock { $0[diaryID] = id }
        defer {
            if flights[diaryID]?.identity.id == id {
                cancelFlight(for: diaryID)
            }
        }

        func attempt(summary: DiaryExportSummary? = nil, status: Int? = nil,
                     failure: DiaryAutoExportError?) -> DiaryAutoExportAttempt
        {
            DiaryAutoExportAttempt(
                id: id, attemptedAt: attemptedAt, range: journalRange, eventCount: summary?.eventCount,
                measurementCount: summary?.measurementCount, source: source, httpStatus: status, failure: failure
            )
        }

        func checkDeliveryAccess(summary: DiaryExportSummary? = nil) async throws {
            do {
                try await checkAccess(to: binding)
            } catch {
                let failure = sanitizedDiaryError(error)
                let current = try checkFlight(id, configuration: configuration)
                if failure != .cancelled, failure != .profileChanged {
                    _ = try record(attempt(summary: summary, failure: failure), in: current)
                }
                throw failure
            }
        }

        try await checkDeliveryAccess()
        _ = try checkFlight(id, configuration: configuration)
        let payload: CompactDiaryExport
        do {
            if source == .test {
                payload = try CompactDiaryExport.sample(range: range, asOf: cutoff)
            } else {
                payload = try await read(binding, range, cutoff)
            }
        } catch {
            let current = try checkFlight(id, configuration: configuration)
            let failure = sanitizedDiaryError(error)
            if failure == .cancelled || failure == .profileChanged {
                throw failure
            }

            return try record(attempt(failure: failure), in: current)
        }

        _ = try checkFlight(id, configuration: configuration)
        try await checkDeliveryAccess(summary: payload.summary)
        let current = try checkFlight(id, configuration: configuration)
        let (task, responses) = try startRequest(current, payload: payload.data, id: id, isTest: source == .test)
        let result = try await receiveResponse(from: task, responses: responses)
        if source == .test, result.failure == nil {
            _ = try checkFlight(id, configuration: configuration)
            try await checkDeliveryAccess(summary: payload.summary)
        }
        let attempt = attempt(summary: payload.summary, status: result.status, failure: result.failure)
        if source != .test, result.failure == nil {
            // Once the receiver accepted the request, losing journal access cannot make it unsent.
            guard let afterRequest = try? checkFlight(id, configuration: configuration) else { return attempt }

            return try record(attempt, in: afterRequest)
        }

        return try record(attempt, in: checkFlight(id, configuration: configuration))
    }

    private func receiveResponse(
        from task: URLSessionDataTask,
        responses: AsyncStream<DiaryAutoExportTransport.Result>
    ) async throws -> DiaryAutoExportTransport.Result {
        try await withTaskCancellationHandler {
            for await response in responses {
                if response.failure == .cancelled {
                    throw DiaryAutoExportError.cancelled
                }
                return response
            }
            throw DiaryAutoExportError.cancelled
        } onCancel: {
            task.cancel()
        }
    }

    private func startRequest(
        _ current: DiaryAutoExportConfiguration,
        payload: Data,
        id: UUID,
        isTest: Bool
    ) throws -> (URLSessionDataTask, AsyncStream<DiaryAutoExportTransport.Result>) {
        var request = URLRequest(url: current.url)
        request.httpMethod = current.method.rawValue
        request.httpBody = payload
        for (name, value) in current.effectiveHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        request.setValue(isTest ? "test" : "diary", forHTTPHeaderField: "X-Malysh-Delivery")
        if !isTest {
            request.setValue(current.id.uuidString, forHTTPHeaderField: "X-Malysh-Diary")
        }
        let (responses, continuation) = AsyncStream<DiaryAutoExportTransport.Result>.makeStream()
        let session = URLSession(
            configuration: DiaryAutoExportTransport.configuration(protocolClasses: protocolClasses),
            delegate: DiaryAutoExportTransport(response: continuation), delegateQueue: nil
        )
        let task = session.dataTask(with: request)
        flights[current.binding.diaryID]?.session = session
        try checkCancellation()
        let started = deliveryStarts.withLock { starts in
            guard starts[current.binding.diaryID] == id else { return false }
            task.resume()
            return true
        }
        guard started else { throw DiaryAutoExportError.cancelled }

        return (task, responses)
    }

    private func configuration(for binding: DiaryAutoExportBinding) throws -> DiaryAutoExportConfiguration? {
        guard let current = try keychain.configuration(for: binding.diaryID),
              current.binding == binding else { return nil }

        return current
    }

    private func configuration(for binding: DiaryAutoExportBinding,
                               revision: UUID) throws -> DiaryAutoExportConfiguration
    {
        guard let current = try configuration(for: binding), current.revision == revision else {
            throw DiaryAutoExportError.profileChanged
        }

        return current
    }

    private func checkFlight(_ id: UUID,
                             configuration current: DiaryAutoExportConfiguration) throws -> DiaryAutoExportConfiguration
    {
        try checkCancellation()
        let diaryID = current.binding.diaryID
        guard flights[diaryID]?.identity.id == id, deliveryStarts.withLock({ $0[diaryID] == id })
        else { throw DiaryAutoExportError.cancelled }

        return try configuration(for: current.binding, revision: current.revision)
    }

    private func checkCancellation() throws {
        if Task.isCancelled {
            throw DiaryAutoExportError.cancelled
        }
    }

    private func checkAccess(to binding: DiaryAutoExportBinding) async throws {
        guard await authorize() else { throw DiaryAutoExportError.notEntitled }
        do {
            try await validateAccess(binding, authorize)
        } catch {
            throw sanitizedDiaryError(error)
        }
    }

    private func sanitizedDiaryError(_ error: any Error) -> DiaryAutoExportError {
        if let error = error as? DiaryAutoExportError {
            return error
        }
        if error is CancellationError {
            return .cancelled
        }

        return .diaryUnavailable
    }

    private func record(
        _ attempt: DiaryAutoExportAttempt, in current: DiaryAutoExportConfiguration
    ) throws -> DiaryAutoExportAttempt {
        var current = current
        current.history = Array(([attempt] + current.history).prefix(20))
        if attempt.source == .test, attempt.failure == nil || (!current.isEnabled && current.hasSuccessfulTest) {
            current.hasSuccessfulTest = attempt.failure == nil
            try keychain.write(current)
        } else {
            // A local journal failure must not turn a completed delivery into a retryable failure.
            try? keychain.write(current)
        }

        return attempt
    }

    private func cancelFlight(for diaryID: UUID) {
        invalidateDeliveryStart(for: diaryID)
        flights.removeValue(forKey: diaryID)?.session?.invalidateAndCancel()
    }
}
