//
//  loreApp.swift
//  lore
//
//  Created by Aark Koduru on 7/18/25.
//

import SwiftUI
import SwiftData

@main
struct loreApp: App {
    @StateObject private var cloudArchiveStatus = CloudArchiveStatusMonitor()
    private let modelContainer: ModelContainer

    init() {
        do {
            #if DEBUG && targetEnvironment(simulator)
            if let demo = DemoLife.current {
                modelContainer = demo.container
                _cloudArchiveStatus = StateObject(wrappedValue: CloudArchiveStatusMonitor(
                    accountStatusProvider: DemoLife.OfflineAccount(), startsImmediately: false
                ))
                return
            }
            #endif
            modelContainer = try LoreModelContainer.make()
        } catch {
            fatalError("Failed to create model container: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            root
                .modelContainer(modelContainer)
                .environmentObject(cloudArchiveStatus)
                .preferredColorScheme(.dark)
                .fontDesign(.serif)
                .tint(LoreTheme.ink)
        }
    }

    @ViewBuilder
    private var root: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let demo = DemoLife.current {
            demo.home
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }
}
