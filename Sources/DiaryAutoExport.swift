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

    private struct DeliveryStarts {
        var flights: [UUID: DeliveryIdentity] = [:]
        var deleting: Set<UUID> = []
        var writeEpochs: [UUID: UUID] = [:]
    }

    private let keychain: DiaryAutoExportKeychain
    private let protocolClasses: [AnyClass]?
    private let now: @Sendable () -> Date
    private let authorize: Authorization
    private let validateAccess: AccessValidation
    private let read: @Sendable (DiaryAutoExportBinding, DiaryExportRange, Date) async throws -> CompactDiaryExport
    private var flights: [UUID: Flight] = [:]
    private var pendingConsent: [UUID: UUID] = [:]
    private let deliveryStarts = Mutex(DeliveryStarts())
    #if DEBUG
        private var beforeRecordForTesting: (@Sendable () -> Void)?

        func setBeforeRecordForTesting(_ hook: (@Sendable () -> Void)?) {
            beforeRecordForTesting = hook
        }
    #endif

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
        headers: [String: String]? = nil,
        expectedWriteEpoch: UUID? = nil
    ) throws -> DiaryAutoExportProfile {
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(binding.diaryID),
                  expectedWriteEpoch == nil || state.writeEpochs[binding.diaryID] == expectedWriteEpoch
            else { throw DiaryAutoExportError.diaryUnavailable }
        }
        // One Keychain slot is shared by a diary UUID. A different binding is
        // not an empty profile: overwriting it would destroy unrelated data.
        if let stored = try keychain.configuration(for: binding.diaryID), stored.binding != binding {
            throw DiaryAutoExportError.diaryUnavailable
        }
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
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(binding.diaryID),
                  expectedWriteEpoch == nil || state.writeEpochs[binding.diaryID] == expectedWriteEpoch
            else { throw DiaryAutoExportError.diaryUnavailable }
            try keychain.write(configuration)
        }
        invalidateInFlight(for: binding.diaryID)

        return configuration.profile
    }

    func saveVerified(
        for binding: DiaryAutoExportBinding, url: String, token: DiaryAutoExportTokenChange,
        period: DiaryExportPeriod, format: (method: DiaryHTTPMethod, headers: [String: String]?)
    ) async throws -> DiaryAutoExportProfile {
        let epoch = try captureWriteEpoch(for: binding.diaryID)
        try await checkAccess(to: binding)
        try checkCancellation()
        return try save(
            for: binding, url: url, token: token, period: period, method: format.method, headers: format.headers,
            expectedWriteEpoch: epoch
        )
    }

    func setEnabled(_ enabled: Bool, for binding: DiaryAutoExportBinding,
                    revision: UUID) async throws -> DiaryAutoExportProfile
    {
        let writeEpoch = try captureWriteEpoch(for: binding.diaryID)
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
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(binding.diaryID),
                  state.writeEpochs[binding.diaryID] == writeEpoch else { throw DiaryAutoExportError.diaryUnavailable }
            try keychain.write(current)
        }
        cancelFlight(for: binding.diaryID)

        return current.profile
    }

    func remove(for binding: DiaryAutoExportBinding, revision: UUID) throws {
        _ = try configuration(for: binding, revision: revision)
        try removeLocalProfile(diaryID: binding.diaryID)
    }

    func deletionProfile(
        diaryID: UUID, expectedRecordURI: URL, expectedScope: String
    ) throws -> (scope: String, revision: UUID)? {
        guard let configuration = try keychain.configuration(for: diaryID),
              configuration.binding.expectedRecordURI == expectedRecordURI,
              configuration.binding.scope == expectedScope else { return nil }
        return (configuration.binding.scope, configuration.revision)
    }

    func hasConflictingProfile(
        diaryID: UUID, expectedRecordURI: URL, scope: String?, revision: UUID?
    ) throws -> Bool {
        guard let configuration = try keychain.configuration(for: diaryID) else { return false }
        return configuration.binding.expectedRecordURI != expectedRecordURI ||
            configuration.binding.scope != scope || configuration.revision != revision
    }

    func removeProfile(diaryID: UUID, expectedRecordURI: URL, scope: String?, revision: UUID?) throws {
        guard let configuration = try keychain.configuration(for: diaryID) else { return }
        guard configuration.binding.expectedRecordURI == expectedRecordURI,
              configuration.binding.scope == scope, configuration.revision == revision, let revision
        else { throw DiaryAutoExportError.diaryUnavailable }
        invalidateInFlight(for: diaryID)
        try keychain.remove(for: diaryID)
    }

    func revokeLocalConsent(diaryID: UUID, expectedWriteEpoch: UUID? = nil) throws {
        invalidateInFlight(for: diaryID)
        guard var current = try keychain.configuration(for: diaryID), current.isEnabled else { return }
        current.isEnabled = false
        current.revision = UUID()
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(diaryID),
                  expectedWriteEpoch == nil || state.writeEpochs[diaryID] == expectedWriteEpoch
            else { throw DiaryAutoExportError.diaryUnavailable }
            try keychain.write(current)
        }
    }

    func removeLocalProfile(diaryID: UUID, expectedWriteEpoch: UUID? = nil) throws {
        invalidateInFlight(for: diaryID)
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(diaryID),
                  expectedWriteEpoch == nil || state.writeEpochs[diaryID] == expectedWriteEpoch
            else { throw DiaryAutoExportError.diaryUnavailable }
            try keychain.remove(for: diaryID)
        }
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
        try deliveryStarts.withLock { state in
            guard state.deleting.isEmpty else { throw DiaryAutoExportError.diaryUnavailable }
            try keychain.removeAll()
        }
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
                $0.flights[diaryID] = nil
            } else {
                $0.flights.removeAll()
            }
        }
    }

    nonisolated func invalidateDeliveryStart(for diaryID: UUID, ifDeliveryIs deliveryID: UUID) {
        deliveryStarts.withLock {
            if $0.flights[diaryID]?.id == deliveryID {
                $0.flights[diaryID] = nil
            }
        }
    }

    /// Synchronous with task.resume and Keychain writes, before deletion awaits.
    nonisolated func blockDeletionTargets(_ targets: [(id: UUID, uri: URL?)]) {
        deliveryStarts.withLock { state in
            for target in targets {
                state.deleting.insert(target.id)
                state.writeEpochs[target.id] = UUID()
                if let flight = state.flights[target.id],
                   flight.expectedRecordURI == nil || flight.expectedRecordURI == target.uri
                {
                    state.flights[target.id] = nil
                }
            }
        }
    }

    nonisolated func unblockDeletionTargets(_ ids: Set<UUID>) {
        deliveryStarts.withLock { $0.deleting.subtract(ids) }
    }

    nonisolated func localMutationEpoch(for id: UUID) -> UUID? {
        try? captureWriteEpoch(for: id)
    }

    private nonisolated func captureWriteEpoch(for id: UUID) throws -> UUID {
        try deliveryStarts.withLock { state in
            guard !state.deleting.contains(id) else { throw DiaryAutoExportError.diaryUnavailable }
            if let epoch = state.writeEpochs[id] {
                return epoch
            }
            let epoch = UUID()
            state.writeEpochs[id] = epoch
            return epoch
        }
    }

    func invalidateInFlight(for diaryID: UUID, expectedRecordURI: URL?) {
        pendingConsent[diaryID] = nil
        guard let flight = flights[diaryID],
              flight.identity.expectedRecordURI == nil || flight.identity.expectedRecordURI == expectedRecordURI
        else { return }
        cancelFlight(for: diaryID)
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
        let identity = DeliveryIdentity(id: id, expectedRecordURI: binding.expectedRecordURI)
        flights[diaryID] = Flight(identity: identity)
        deliveryStarts.withLock { $0.flights[diaryID] = identity }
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
            guard !starts.deleting.contains(current.binding.diaryID),
                  starts.flights[current.binding.diaryID]?.id == id else { return false }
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
        guard flights[diaryID]?.identity.id == id, deliveryStarts.withLock({
            !$0.deleting.contains(diaryID) && $0.flights[diaryID]?.id == id
        })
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
        #if DEBUG
            beforeRecordForTesting?()
        #endif
        var current = current
        current.history = Array(([attempt] + current.history).prefix(20))
        let written = try deliveryStarts.withLock { state in
            guard !state.deleting.contains(current.binding.diaryID),
                  state.flights[current.binding.diaryID]?.id == attempt.id else { return false }
            if attempt.source == .test, attempt.failure == nil || (!current.isEnabled && current.hasSuccessfulTest) {
                current.hasSuccessfulTest = attempt.failure == nil
                try keychain.write(current)
            } else {
                // A local journal failure must not turn a completed delivery into a retryable failure.
                try? keychain.write(current)
            }
            return true
        }
        if !written, attempt.source == .test || attempt.failure != nil {
            throw DiaryAutoExportError.cancelled
        }
        return attempt
    }

    private func cancelFlight(for diaryID: UUID) {
        invalidateDeliveryStart(for: diaryID)
        flights.removeValue(forKey: diaryID)?.session?.invalidateAndCancel()
    }
}
