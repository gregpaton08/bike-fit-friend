//
//  Bike_Fit_FriendApp.swift
//  Bike Fit Friend
//
//  Created by Gregory Paton on 7/7/26.
//

import SwiftData
import SwiftUI

@main
struct Bike_Fit_FriendApp: App {
    @State private var sensors = SensorService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(sensors)
        }
        .modelContainer(for: [BikeProfile.self, FitSession.self, FitReport.self])
    }
}
