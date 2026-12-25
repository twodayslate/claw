//
//  CommentColorPicker.swift
//  claw
//
//  Created by Zachary Gorak on 9/10/23.
//

import SwiftUI
import SwiftData
import SimpleCommon

struct CommentColorPicker: View {
    @Environment(Settings.self) var settings

    @State var customColorOne: Color = Color(UIColor.tintColor).opacity(1.0)
    @State var customColorTwo: Color = Color(UIColor.tintColor).opacity(0.9)
    @State var customColorThree: Color = Color(UIColor.tintColor).opacity(0.8)
    @State var customColorFour: Color = Color(UIColor.tintColor).opacity(0.7)
    @State var customColorFive: Color = Color(UIColor.tintColor).opacity(0.6)
    @State var customColorSix: Color = Color(UIColor.tintColor).opacity(0.5)
    @State var customColorSeven: Color = Color(UIColor.tintColor).opacity(0.4)
    @StateObject var storeModel = StoreKitModel.pro

    var body: some View {
        GeometryReader { reader in
            List {
                Section {
                    colorRows1()
                    colorRows2()

                    ZStack(alignment: .leading) {
                        customRow
                            .disabled(!storeModel.owned)
                            .blur(radius: storeModel.owned ? 0.0 : 5.0)
                        if !storeModel.owned {
                            NavigationLink(destination: Pro()) {
                                HStack {
                                    Spacer()
                                    Text("Unlock Custom Colors")
                                        .font(style: .headline)
                                        .foregroundColor(.accentColor)
                                        .shadow(color: Color(UIColor.systemBackground), radius: 3.0)
                                    Spacer()
                                }
                            }
                        }
                    }
                } header: {
                    Color.clear.padding(.top, reader.size.height / 3)
                }
            }
            .listStyle(GroupedListStyle())
            .overlay(alignment: .top) {
                VStack(alignment: .leading) {
                    SettingsPreviewTitle()
                    SettingsPreviewCard {
                        SettingsCommentColorPreview()
                    }
                }
                .frame(maxHeight: reader.size.height / 3)
                .padding()
            }
        }
        .onAppear {
            switch settings.commentColorScheme {
            case let .custom(one, two, three, four, five, six, seven):
                customColorOne = Color(one)
                customColorTwo = Color(two)
                customColorThree = Color(three)
                customColorFour = Color(four)
                customColorFive = Color(five)
                customColorSix = Color(six)
                customColorSeven = Color(seven)
            default:
                break
            }
        }
        .onChange(of: customColorOne) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorTwo) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorThree) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorFour) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorFive) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorSix) {
            Task {
                onlySaveIfCustom()
            }
        }
        .onChange(of: customColorSeven) {
            Task {
                onlySaveIfCustom()
            }
        }
        .navigationTitle("Comment Colors")
    }

    var customRow: some View {
        Button {
            saveCustom()
        } label: {
            HStack {
                Image(systemName: "checkmark")
                    .foregroundColor(.accentColor)
                    .opacity(isCustomSelected ? 1.0 : 0)
                VStack(alignment: .leading) {
                    Text("Custom")
                        .font(style: .callout)
                    HStack {
                        ColorPicker("Custom Color #1", selection: $customColorOne)
                            .labelsHidden()
                        ColorPicker("Custom Color #2", selection: $customColorTwo)
                            .labelsHidden()
                        ColorPicker("Custom Color #3", selection: $customColorThree)
                            .labelsHidden()
                        ColorPicker("Custom Color #4", selection: $customColorFour)
                            .labelsHidden()
                        ColorPicker("Custom Color #5", selection: $customColorFive)
                            .labelsHidden()
                        ColorPicker("Custom Color #6", selection: $customColorSix)
                            .labelsHidden()
                        ColorPicker("Custom Color #7", selection: $customColorSeven)
                            .labelsHidden()
                    }
                }
            }
        }
    }

    @ViewBuilder
    func colorRows1() -> some View {
        colorSchemeRow(.default)
        colorSchemeRow(.label)
        colorSchemeRow(.red)
        colorSchemeRow(.blue)
        colorSchemeRow(.green)
        colorSchemeRow(.gray)
    }

    @ViewBuilder
    func colorRows2() -> some View {
        colorSchemeRow(.yellow)
        colorSchemeRow(.teal)
        colorSchemeRow(.orange)
        colorSchemeRow(.purple)
        colorSchemeRow(.indigo)
        colorSchemeRow(.mint)
    }

    func onlySaveIfCustom() {
        if isCustomSelected {
            saveCustom()
        }
    }

    func saveCustom() {
        settings.commentColorScheme = .custom(UIColor(customColorOne), UIColor(customColorTwo), UIColor(customColorThree), UIColor(customColorFour), UIColor(customColorFive), UIColor(customColorSix), UIColor(customColorSeven))
    }

    var isCustomSelected: Bool {
        switch settings.commentColorScheme {
        case .custom(_, _, _, _, _, _, _):
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    func colorSchemeRow(_ scheme: CommentColorScheme) -> some View {
        Button {
            settings.commentColorScheme = scheme
        } label: {
            HStack {
                Image(systemName: "checkmark")
                    .foregroundColor(.accentColor)
                    .opacity(settings.commentColorScheme == scheme ? 1.0 : 0)
                VStack(alignment: .leading) {
                    Text(scheme.name)
                        .font(style: .callout)
                    HStack {
                        colorRow(colors: scheme.colors)
                    }
                }
            }
        }
        .accessibilityIdentifier("comment-color-\(scheme.numbered)")
    }

    @ViewBuilder
    func colorRow(colors: [Color]) -> some View {
        ForEach(Array(zip(colors.indices, colors)), id: \.0) { index, color in
            ColorPicker("Color #\(index)", selection: .constant(color))
                .overlay {
                    Circle().strokeBorder(color, lineWidth: 3)
                }
                .labelsHidden()
                .disabled(true)
        }
    }
}

#if DEBUG
struct CommentColorPickerPreview: PreviewProvider {
    static var previews: some View {
        CommentColorPicker()
            .modelContainer(PersistenceControllerV2.preview.container)
            .environment(SettingsV2())
            .environmentObject(ObservableURL())
    }
}
#endif
