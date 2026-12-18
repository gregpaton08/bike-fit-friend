//
//  ContentView.swift
//  Bike Fit Friend
//
//  Created by Gregory Paton on 7/7/26.
//

import SwiftData
import SwiftUI

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [BikeProfile]

    var body: some View {
        TabView {
            Tab("Record", systemImage: "record.circle") {
                NavigationStack {
                    RecordFlowView()
                }
            }
            Tab("Sessions", systemImage: "list.bullet.rectangle") {
                NavigationStack {
                    SessionsListView()
                }
            }
            Tab("History", systemImage: "chart.xyaxis.line") {
                NavigationStack {
                    HistoryView()
                }
            }
            Tab("Bikes", systemImage: "bicycle") {
                NavigationStack {
                    BikesView()
                }
            }
        }
        .task {
            // First launch: seed a default profile so recording works
            // immediately (crank length is editable in the Bikes tab).
            if profiles.isEmpty {
                modelContext.insert(BikeProfile(name: "My Bike"))
                try? modelContext.save()
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(SensorService())
        .modelContainer(for: [BikeProfile.self, FitSession.self, FitReport.self], inMemory: true)
}
