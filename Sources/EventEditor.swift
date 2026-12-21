import SwiftUI

struct EventEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft: CareEvent
    @State private var showsStoolDetails: Bool
    @State private var stoolObservationContext = StoolObservationContext()
    @State private var confirmsDelete = false
    @State private var errorMessage: String?
    @State private var volumeText: String
    @State private var editedLeftMinutes: String?
    @State private var editedRightMinutes: String?
    @FocusState private var volumeInputFocused: Bool

    private let isNew: Bool
    private let store: AppStore
    private let openedStart: Date
    private let creatorLabel: String?
    private let lastEditorLabel: String?
    private let onSave: (CareEvent) async throws -> Void
    @State private var mutationInFlight = false
    private let onDelete: (() async throws -> Void)?

    private var usesDiaperToolbarIcons: Bool {
        draft.kind == .diaper && (!isNew || dynamicTypeSize.isAccessibilitySize)
    }

    init(
        event: CareEvent,
        isNew: Bool = false,
        opensStoolDetails: Bool = false,
        store: AppStore,
        creatorLabel: String? = nil,
        lastEditorLabel: String? = nil,
        onSave: @escaping (CareEvent) async throws -> Void,
        onDelete: (() async throws -> Void)? = nil
    ) {
        _draft = State(initialValue: event)
        _showsStoolDetails = State(initialValue: opensStoolDetails || isNew || event.stoolDetails != nil)
        _volumeText =
            State(initialValue: isNew ? (store.lastBottleVolumeML.map(String.init) ?? "") : String(event.volumeML))
        self.isNew = isNew
        self.store = store
        openedStart = event.start
        self.creatorLabel = creatorLabel
        self.lastEditorLabel = lastEditorLabel
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Время") {
                    DatePicker(
                        "Начало",
                        selection: $draft.start,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .accessibilityIdentifier("editor.start")
                    if draft.kind == .sleep {
                        DatePicker(
                            "Пробуждение",
                            selection: sleepEnd,
                            in: draft.start ... max(draft.start, Date()),
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .accessibilityIdentifier("editor.end")
                    }
                }

                switch draft.kind {
                case .breast:
                    Section {
                        labeledNumberField(
                            label: "Левая грудь, минуты",
                            prompt: "Минуты",
                            id: "editor.breast.left",
                            text: leftMinutesText
                        )
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        labeledNumberField(
                            label: "Правая грудь, минуты",
                            prompt: "Минуты",
                            id: "editor.breast.right",
                            text: rightMinutesText
                        )
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    } header: {
                        Text("Кормление грудью")
                    } footer: {
                        Text(
                            "Укажите время кормления для каждой груди. Окончание рассчитывается от начала по общей длительности."
                        )
                    }
                case .bottle:
                    Section("Бутылочка") {
                        bottleTypeControl
                        labeledNumberField(
                            label: "Объём, мл",
                            prompt: "",
                            id: "editor.volume",
                            text: $volumeText,
                            focus: $volumeInputFocused
                        )
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        .onAppear {
                            if isNew, volumeText.isEmpty {
                                volumeInputFocused = true
                            }
                        }
                    }
                case .diaper:
                    Section("Подгузник") {
                        Picker("Тип", selection: $draft.diaperType) {
                            ForEach(DiaperType.allCases, id: \.self) { type in
                                Text(type.label).tag(type)
                            }
                        }
                        .accessibilityIdentifier("editor.diaper.type")
                    }
                    if draft.diaperType != .wet {
                        if showsStoolDetails {
                            StoolDetailsSections(
                                event: $draft,
                                store: store,
                                observationContext: stoolObservationContext
                            )
                        } else {
                            Section {
                                Button("Указать подробности") { showsStoolDetails = true }
                                    .accessibilityIdentifier("editor.stool.details")
                            }
                        }
                    }
                case .sleep:
                    Section {
                        Text("Продолжительность: \(sleepDurationText(from: draft.start, to: sleepEnd.wrappedValue))")
                    }
                }

                if draft.kind == .bottle || draft.kind == .breast {
                    Section {
                        Toggle("Не учитывать для напоминаний", isOn: $draft.excludedFromReminders)
                            .accessibilityIdentifier("editor.reminder.excluded")
                    } footer: {
                        Text(
                            "Запись останется в истории и статистике. Отсчёт продолжится от последнего учтённого кормления."
                        )
                    }
                }

                Section("Заметка") {
                    TextField("Необязательно", text: $draft.note, axis: .vertical)
                        .lineLimit(3 ... 8)
                        .accessibilityLabel("Заметка о событии")
                }

                if onDelete != nil {
                    Section("История записи") {
                        LabeledContent("Автор", value: creatorLabel ?? "Автор не указан")
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("editor.created-by")
                        if draft.createdBy != nil {
                            LabeledContent(
                                "Создано",
                                value: draft.createdAt.formatted(date: .abbreviated, time: .shortened)
                            )
                        }
                        if let lastEditorLabel {
                            LabeledContent("Последний редактор", value: lastEditorLabel)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("editor.edited-by")
                            LabeledContent(
                                "Изменено",
                                value: draft.modifiedAt.formatted(date: .abbreviated, time: .shortened)
                            )
                        }
                    }
                }
            }
            .alert("Удалить запись?", isPresented: $confirmsDelete) {
                Button("Удалить", role: .destructive, action: delete)
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Запись будет удалена без возможности восстановления.")
            }
            .modifier(StoolHistoryLoader(
                event: showsStoolDetails ? draft : nil,
                store: store,
                context: $stoolObservationContext
            ))
            .navigationTitle(draft.kind.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if usesDiaperToolbarIcons {
                        Button("Отмена", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("editor.cancel")
                    } else {
                        Button("Отмена") { dismiss() }
                            .accessibilityIdentifier("editor.cancel")
                    }
                }
                if onDelete != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Удалить запись", systemImage: "trash", role: .destructive) {
                            confirmsDelete = true
                        }
                        .accessibilityIdentifier("editor.toolbar.delete")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if usesDiaperToolbarIcons {
                        Button("Сохранить", systemImage: "checkmark", action: save)
                            .labelStyle(.iconOnly)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("editor.save")
                    } else {
                        Button("Сохранить", action: save)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("editor.save")
                    }
                }
            }
            // Only sleep edits its end in place. A finished breast keeps the stored end while
            // the start is only tried and moved back; save decides from the timing then.
            .onChange(of: draft.start) { _, newStart in
                if draft.kind == .sleep, let end = draft.end, end < newStart {
                    draft.end = newStart
                }
            }
        }
        .alert(
            "Не удалось выполнить действие",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: {
                    if !$0 {
                        errorMessage = nil
                    }
                }
            )
        ) {
            Button("Понятно", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var sleepEnd: Binding<Date> {
        Binding(
            get: { draft.end ?? max(draft.start, Date()) },
            set: { draft.end = $0 }
        )
    }

    private var bottleTypePicker: some View {
        Picker("Содержимое", selection: $draft.bottleType) {
            ForEach(BottleType.allCases, id: \.self) { type in
                Text(type.label).tag(type)
            }
        }
    }

    /// The segmented row keeps both types one tap away until the long label
    /// would be truncated; then the same options stack with the system checkmark.
    @ViewBuilder private var bottleTypeControl: some View {
        if dynamicTypeSize >= .xxLarge {
            bottleTypePicker.pickerStyle(.inline)
        } else {
            bottleTypePicker.pickerStyle(.segmented).labelsHidden()
        }
    }

    private var leftMinutesText: Binding<String> {
        Binding(
            get: { editedLeftMinutes ?? wholeMinutesText(draft.leftSeconds) },
            set: { editedLeftMinutes = $0 }
        )
    }

    private var rightMinutesText: Binding<String> {
        Binding(
            get: { editedRightMinutes ?? wholeMinutesText(draft.rightSeconds) },
            set: { editedRightMinutes = $0 }
        )
    }

    private func wholeMinutesText(_ seconds: TimeInterval) -> String {
        String(Int(seconds / 60))
    }

    private func labeledNumberField(
        label: String,
        prompt: String,
        id: String,
        text: Binding<String>,
        focus: FocusState<Bool>.Binding? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(label)
                .font(AppDesign.Typography.detail)
                .accessibilityHidden(true)
            if let focus {
                numberField(label: label, prompt: prompt, id: id, text: text)
                    .focused(focus)
            } else {
                numberField(label: label, prompt: prompt, id: id, text: text)
            }
        }
    }

    private func numberField(label: String, prompt: String, id: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(prompt))
            .keyboardType(.numberPad)
            .accessibilityIdentifier(id)
    }

    private func save() {
        var event = draft
        let now = Date()
        if event.kind == .breast {
            guard let left = resolvedBreastSeconds(editedText: editedLeftMinutes, exact: draft.leftSeconds),
                  let right = resolvedBreastSeconds(editedText: editedRightMinutes, exact: draft.rightSeconds)
            else {
                errorMessage = "Длительность кормления каждой груди должна быть от 0 до 240 минут."
                return
            }
            event.applyBreastEditorTiming(openedStart: openedStart, left: left, right: right)
        } else if event.kind == .bottle {
            guard let volume = Int(volumeText.trimmingCharacters(in: .whitespaces)) else {
                errorMessage = EventValidationError.invalidVolume.localizedDescription
                return
            }
            event.volumeML = volume
            event.end = event.start
        } else if event.kind == .diaper {
            event.end = event.start
        } else if event.kind == .sleep, event.end == nil {
            event.end = max(event.start, now)
        }
        event.modifiedAt = now
        guard !mutationInFlight else { return }
        mutationInFlight = true
        let candidate = event
        Task {
            defer { mutationInFlight = false }
            do {
                try candidate.validate(now: now)
                try await onSave(candidate)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// An untouched breast field keeps its exact historical seconds; an edited field is whole minutes within 0...240.
    private func resolvedBreastSeconds(editedText: String?, exact: TimeInterval) -> TimeInterval? {
        guard let editedText else { return exact }
        guard let minutes = Int(editedText.trimmingCharacters(in: .whitespaces)), (0 ... 240).contains(minutes)
        else { return nil }
        return TimeInterval(minutes) * 60
    }

    private func delete() {
        guard let onDelete, !mutationInFlight else { return }
        mutationInFlight = true
        Task {
            defer { mutationInFlight = false }
            do {
                try await onDelete()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
