import Charts
import SwiftUI

struct MeasurementChart: View {
    let type: MeasurementType
    let records: [ChildMeasurement]
    let selectedID: UUID?
    var select: ((UUID) -> Void)?

    var body: some View {
        Chart(records.reversed()) { record in
            LineMark(x: .value(String(localized: "Дата"), record.measuredAt), y: .value(type.unit, record.value))
            PointMark(x: .value(String(localized: "Дата"), record.measuredAt), y: .value(type.unit, record.value))
                .symbolSize(record.id == selectedID ? 144 : 32)
        }
        .foregroundStyle(AppDesign.Palette.accent)
        .chartOverlay { proxy in
            if let select {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            guard let frame = proxy.plotFrame else { return }
                            let origin = geometry[frame].origin
                            let point = CGPoint(x: tap.location.x - origin.x, y: tap.location.y - origin.y)
                            if let id = nearestRecord(to: point, in: proxy) {
                                select(id)
                            }
                        })
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel("\(type.label), \(type.unit). График ваших измерений")
        .accessibilityIdentifier("measurement.chart")
    }

    private func nearestRecord(to point: CGPoint, in proxy: ChartProxy) -> UUID? {
        var nearestID: UUID?
        var nearestDistance = AppDesign.Metrics.minimumTouch / 2
        for record in records {
            guard let position = proxy.position(for: (x: record.measuredAt, y: record.value)) else { continue }
            let distance = hypot(position.x - point.x, position.y - point.y)
            if distance < nearestDistance {
                nearestID = record.id
                nearestDistance = distance
            }
        }
        return nearestID
    }
}
