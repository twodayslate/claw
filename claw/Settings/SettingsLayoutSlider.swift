import Foundation
import SwiftUI
import SwiftData

struct SettingsLayoutSlider: View {
    @Environment(Settings.self) private var settings
    @ObservedObject private var hottest = HottestFetcher.shared

    var body: some View {
        @Bindable var bindableSettings = settings
        let usesPlaceholders = hottest.items.isEmpty
        let stories = usesPlaceholders ? SettingsPreviewSamples.stories : hottest.items

        VStack(alignment: .leading, spacing: 12) {
            SettingsPreviewCard {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(stories.prefix(3)) { story in
                            SettingsStoryPreviewRow(story: story, identifier: "layout-preview-\(story.id)",
                                isPlaceholder: usesPlaceholders)
                            Divider().padding(.leading)
                        }
                    }
                }
                .frame(height: 225)
                .allowsHitTesting(false)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, Color(uiColor: .systemBackground)],
                        startPoint: .top, endPoint: .bottom)
                        .frame(height: 45)
                        .allowsHitTesting(false)
                }
            }
            HStack {
                Image(systemName: "doc.plaintext").renderingMode(.template).foregroundColor(.accentColor)
                Picker("Story Cell Layout", selection: $bindableSettings.layoutValue, content: {
                    Text("Compact").tag(LayoutSetting.compact.rawValue)
                    Text("Comfortable").tag(LayoutSetting.comfortable.rawValue)
                    Text("Default").tag(LayoutSetting.Default.rawValue)
                })
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story-layout")
                Image(systemName: "doc.richtext").renderingMode(.template).foregroundColor(.accentColor)
            }
        }
    }
}

struct SettingsLayoutSlider_Previews: PreviewProvider {
    
    static var previews: some View {
        Group {
            SettingsLayoutSlider()
            SettingsLayoutSlider().preferredColorScheme(.dark)

        }.previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        
    }
}
