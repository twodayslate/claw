import SwiftUI


struct NewestView: View {
    @ObservedObject var newest = NewestFetcher.shared
    @EnvironmentObject private var observableSheet: ObservableActiveSheet
    @Environment(Settings.self) var settings
    @Environment(\.didReselect) var didReselect
    @State var isVisible = false
    @State var error: Error?

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Divider().padding(0).padding([.leading])
                    StoryFeedStatusView(
                        skippedStoryCount: newest.skippedStoryCount,
                        loadFailed: newest.loadFailed && !newest.items.isEmpty
                    )
                    if newest.items.isEmpty && (!newest.hasAttemptedLoad || newest.isLoading) {
                        ForEach(1..<10) { _ in
                            StoryListCellView(story: NewestStory.placeholder).redacted(reason: .placeholder).allowsTightening(false).disabled(true)
                            Divider().padding(0).padding([.leading])
                        }
                    } else if newest.items.isEmpty {
                        StoryFeedEmptyView(loadFailed: newest.loadFailed)
                    } else {
                        ForEach(newest.items) { story in
                            StoryListCellView(story: story).id(story.id).task {
                                do {
                                    try await newest.more(story)
                                } catch is CancellationError {
                                    return
                                } catch {
                                    print("error", error)
                                }
                            }
                            Divider().padding(0).padding([.leading])
                        }
                    }

                    if newest.isLoadingMore {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    }
                }
                .animation(.default, value: newest.items)
                .onDisappear {
                    self.isVisible = false
                }
                .onAppear {
                    self.isVisible = true
                }
                .navigationBarTitle("Newest")
                .onReceive(didReselect) { _ in
                    DispatchQueue.main.async {
                        if self.isVisible {
                            withAnimation {
                                scrollProxy.scrollTo(newest.items.first?.id)
                            }
                        }
                    }
                }
            }
            .clawSwipeActionsContainer()
            .task {
                guard observableSheet.sheet == nil else {
                    return
                }
                do {
                    try await newest.loadIfEmpty()
                } catch is CancellationError {
                    return
                } catch {
                    if observableSheet.sheet == nil {
                        self.error = error
                    }
                }
            }
            .refreshable {
                await Task {
                    do {
                        try await self.newest.reload()
                    } catch is CancellationError {
                        return
                    } catch {
                        self.error = error
                    }
                }.value
            }
            .errorAlert(error: $error)
        }
    }
}
