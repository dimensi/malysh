import SwiftUI

/// Sheet editor for the birth date the age calendar relies on; opened from the Health home screen.
struct HealthBirthDateEditor: View {
    let appStore: AppStore
    let baby: Baby

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var hasDate: Bool
    @State private var date: Date
    private let initialDate: Date
    @State private var error: String?
    @State private var showsCloseConfirmation = false

    init(appStore: AppStore, baby: Baby) {
        self.appStore = appStore
        self.baby = baby
        // The editor always opens for setting or adjusting the date; removal stays one tap away.
        _hasDate = State(initialValue: true)
        let initialDate = baby.birthDateConfirmed ? baby.displayedBirthDate() : Date()
        _date = State(initialValue: initialDate)
        self.initialDate = initialDate
    }

    private var isDirty: Bool {
        !hasDate || date != initialDate
    }

    var body: some View {
        Form {
            Section {
                if hasDate {
                    DatePicker("Дата рождения", selection: $date, in: ...Date(), displayedComponents: .date)
                    Button("Убрать дату рождения", role: .destructive) { hasDate = false }
                } else {
                    Button("Указать дату рождения") { hasDate = true }
                }
            } header: {
                Text("Дата рождения")
            } footer: {
                Text("Возрастной календарь и напоминания пересчитаются. Визиты и история не изменятся.")
            }
        }
        .navigationTitle("Дата рождения")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    if isDirty {
                        showsCloseConfirmation = true
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Отмена")
                .confirmationDialog(
                    "Закрыть без сохранения?", isPresented: $showsCloseConfirmation, titleVisibility: .visible
                ) {
                    Button("Закрыть без сохранения", role: .destructive) { dismiss() }
                    Button("Остаться", role: .cancel) {}
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: save) {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Сохранить")
                .accessibilityIdentifier("health.birthdate.save")
            }
        }
        .interactiveDismissDisabled(isDirty)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear { draftPresented.wrappedValue = false }
        .alert("Не удалось сохранить дату рождения", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func save() {
        do {
            try appStore.updateChildProfile(
                babyID: baby.id,
                name: baby.name,
                birthDate: date,
                birthDateConfirmed: hasDate,
                birthTime: hasDate ? baby.birthTime : nil,
                replacing: baby
            )
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
