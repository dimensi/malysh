import MapKit
import SwiftUI

struct HealthFacilityRouteButton: View {
    let facility: MedicalFacility

    var body: some View {
        if let coordinate = facility.mapCoordinate {
            Button {
                let address = facility.address.flatMap { MKAddress(fullAddress: $0, shortAddress: nil) }
                let destination = MKMapItem(
                    location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                    address: address
                )
                destination.name = facility.name
                destination.openInMaps(launchOptions: [
                    MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving,
                ])
            } label: {
                Label("Маршрут", systemImage: "arrow.triangle.turn.up.right.diamond")
            }
        } else if let addressURL {
            Link(destination: addressURL) {
                Label("Маршрут", systemImage: "arrow.triangle.turn.up.right.diamond")
            }
        }
    }

    private var addressURL: URL? {
        guard let address = facility.address, !address.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "maps.apple.com"
        components.queryItems = [URLQueryItem(name: "daddr", value: address)]

        return components.url
    }
}

extension MedicalFacility {
    var mapCoordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)

        return CLLocationCoordinate2DIsValid(coordinate) ? coordinate : nil
    }
}
