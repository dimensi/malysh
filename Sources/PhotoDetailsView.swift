import SwiftUI

struct PhotoDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar

    let photo: BabyPhoto
    let baby: Baby?

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Дата и время") {
                    Text(photo.capturedAt, format: .dateTime.day().month(.wide).year().hour().minute())
                }
                if let age {
                    LabeledContent("Возраст", value: age)
                        .accessibilityIdentifier("photo.viewer.age")
                }
                LabeledContent("Разрешение") {
                    Text("\(photo.pixelWidth) × \(photo.pixelHeight) пикс.")
                }
                if let addedByName {
                    LabeledContent("Добавил(а)", value: addedByName)
                }
            }
            .navigationTitle("Сведения о фото")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .accessibilityIdentifier("photo.info.close")
                }
            }
        }
        .tint(AppDesign.Palette.accent)
        .presentationDetents([.medium, .large])
    }

    private var matchingBaby: Baby? {
        baby?.id == photo.babyID ? baby : nil
    }

    private var age: String? {
        guard let baby = matchingBaby, baby.birthDateConfirmed else { return nil }

        var birthCalendar = Calendar(identifier: .gregorian)
        birthCalendar.timeZone = baby.birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
        let birthDay = baby.birthDay ?? CivilDay(date: baby.birthDate, timeZone: birthCalendar.timeZone)
        let birth = baby.birthTime?.date(on: birthDay, calendar: birthCalendar)
            ?? birthDay.date(calendar: birthCalendar)
        guard let birth, photo.capturedAt >= birth else { return nil }

        return baby.ageLabel(now: photo.capturedAt, calendar: calendar)
    }

    private var addedByName: String? {
        guard !photo.addedBy.isEmpty,
              let profile = matchingBaby?.parentProfiles[photo.addedBy]
        else { return nil }

        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
