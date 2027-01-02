# claw
A [Lobsters](https://lobste.rs) Reader

Read trending tech, science, programming, and startup news from Lobsters (lobste.rs) with the only Lobsters Reader written in SwiftUI. Lobsters is a computing-focused community centered around link aggregation and discussion.

## Releasing

[Pushes to `master` publish to TestFlight](docs/TestFlight.md) using GitHub-hosted
macOS runners and the protected `testflight` environment.


## Development

### Adaptive story navigation

Hottest, Newest, and Tags use a story list and discussion split view when space
allows. The sidebar control hides the list for full-width reading. Narrow
windows show one column with back navigation to the list. Each tab keeps its own
selected story through tab switches and size changes.
In wide layouts, tapping a story or profile tag opens its filtered feed in the
sidebar while keeping the discussion visible. Selecting a story from that feed
updates the discussion. Narrow layouts keep tag feeds in their Back history.
Usernames open a profile sheet in wide layouts, preserving both the feed and
discussion underneath. Closing it returns to the same position. Choosing a
profile tag dismisses the sheet and changes the sidebar; choosing a submitted
story or comment dismisses it and opens that discussion in the detail column.
Profiles keep ordinary push navigation in narrow layouts.
Book mode uses the system's fold regions: the list and discussion occupy
separate regions. Flat mode restores the standard sidebar proportions.
The discussion region shows a selection prompt until a story is chosen, then
keeps the story header visible while comment placeholders load.

To verify navigation against a disposable local server, seed
`.ci/seed-split-navigation-fixture.rb` using the instance's Compose project name:

```sh
LOBSTERS_BASE_URL=http://localhost:3000 COMPOSE_PROJECT_NAME=claw-lobsters-<unique-id> \
  docker compose run --rm -T -e LOBSTERS_BASE_URL app bin/rails runner - \
  < /path/to/claw/.ci/seed-split-navigation-fixture.rb
```

Run `testStoryListSelectionAcrossTabsAndSizes` with
`TEST_RUNNER_RUN_SPLIT_NAVIGATION_UI_TESTS=1` and
`CLAW_UI_TEST_BASE_URL` passed as an `xcodebuild` setting with the loopback URL
(so the scheme resolves it for both the runner and app). Set
`TEST_RUNNER_CLAW_UI_TEST_EXPECT_SPLIT=1` on an unfolded Duo or iPad; use `0`
on the cover display or a narrow phone. The test checks all three feeds,
discussion replacement, comment-count navigation, tab selection retention,
and rotation.
`testStoryShareToolbarUsesVerticalBar` checks sharing a text story and a linked
story. Set `TEST_RUNNER_CLAW_UI_TEST_EXPECT_STORY_SHARE=1` on the Duo's inner
display with vertical controls, or `0` on iPad and narrow phones. It checks the
three URL choices for linked stories and opens the local Lobsters share sheet.
Use the same loopback URL when seeding and building.
Use a normally signed Debug simulator build so the shared keychain is available.
`testCompactStorySelectionPreservesTagHistory` checks that Back restores a
filtered feed on narrow screens. `testStoryDraftSurvivesSizeChanges` and
`testStoryProfileSurvivesSizeChanges` check both rotation directions without
discarding an unfinished comment or a pushed profile. Run these rotation checks
on a narrow phone with the same local fixture flags and
`TEST_RUNNER_CLAW_UI_TEST_EXPECT_SPLIT=0`. Verify the same states on Duo by
folding between book, flat, and cover displays; rotation alone may leave its
book-mode window unchanged. `testSplitProfileSheetPreservesDiscussionAndRoutesTag`
checks sheet dismissal, preserved selection, and sidebar tag routing from
sidebar, story, and comment usernames. `testSplitProfileSheetOpensStoriesAndComments`
checks profile activity routing into the main detail. Run both with
`TEST_RUNNER_CLAW_UI_TEST_EXPECT_SPLIT=1`.
`testSplitProfileSheetAvatarCollapsesWhileScrolling` reopens the profile sheet,
checks partial and complete avatar collapse into its title, and returns to the top.
Run it with the same split flag. `testCompactProfileNavigationKeepsBackHistory`
checks the pushed profile, tag feed, discussion, and Back history with the split
flag set to `0`.
`testStorySelectionDismissesContinuedThreads` uses the fixture's long discussion
to check both same-story reselection and switching to another sidebar story.
Run it in iPad portrait or Duo book mode to expose the continuation boundary.
`testContinuedThreadUpdatesAfterVoting` signs in to the local fixture, votes
inside a continued thread, and undoes the vote while checking both updates.
Run it on a narrow phone, iPad portrait, or Duo book mode with the same flags.
The split view keeps the same navigation hierarchy while its columns collapse
and expand.
`testTagNavigationKeepsStoriesInSplitDetail` checks tag taps from the discussion
and sidebar, then opens stories from the filtered feed with
`TEST_RUNNER_CLAW_UI_TEST_EXPECT_SPLIT=1`. Run the Duo in book mode with the
physical orientation set to portrait. `testCompactStorySelectionFromDiscussionTag`
checks opening a story through a discussion's tag feed and returning through
that feed to the original discussion with the split flag set to `0`.

For `testStorySelectionEmptyAndLoading`, also install
`.ci/lobsters-split-navigation-fixture.rb` in the disposable server's
`config/initializers/` and restart that server. Run with the same flags and
`TEST_RUNNER_CLAW_UI_TEST_EXPECT_SPLIT=1`. The fixture delays the actual story
response while the test checks the empty and loading detail states.
Run delay-based checks serially against each disposable server instance.
For a book-mode region check, pass `TEST_RUNNER_CLAW_UI_TEST_DIVISION_MIN_X`
and `TEST_RUNNER_CLAW_UI_TEST_DIVISION_MAX_X` using the active division's
system-reported global bounds for that simulator pose.

### Local Development

#### Docker

Lobsters has docker instructions: https://github.com/lobsters/lobsters/blob/master/docs/setup_with_docker.md

Follow the instructions there and then just run `make docker-serve`

Before running Claw's integration tests, copy
`.github/lobsters-rate-limit-fixture.rb` into the disposable Lobsters checkout's
`config/initializers/` directory and restart its server. This adds a local-only
endpoint using Lobsters' own throttle responder and a way to check the signed-in
user's read timestamp without opening the fixture story. CI installs it automatically.

Also copy `.ci/lobsters-profile-loading-fixture.rb` into that checkout's
`config/initializers/` directory before starting the server. The profile title
scroll tests hold the real profile response until they capture the loading
title, then release it to compare the loaded title. CI installs this fixture
automatically too.

### Profile fields and activity

Profiles show public account details, story/comment totals, hats, and homepage
and social links. The segmented picker switches between submitted stories and
comments from the user's recent threads, matching Lobsters' profile activity page.
Comments open at their position in the discussion. Pull to refresh updates the
profile and selected activity list.
The top-right share menu shares the profile's Lobsters URL and includes Sign Out
below a divider when viewing the signed-in account's profile.

To seed the profile checks, run from your disposable Docker checkout using the
same Compose project name and loopback URL as its server. For example:

```sh
LOBSTERS_BASE_URL=http://localhost:3012 COMPOSE_PROJECT_NAME=claw-lobsters-profile-review \
  docker compose run --rm -T -e LOBSTERS_BASE_URL app bin/rails runner - \
  < /path/to/claw/.ci/seed-profile-fixture.rb
```

Run `testLocalExpandedUserProfileAndComments` in `clawTests`, and
`testExpandedProfileActivity`, `testProfileSharingAndSignOut`,
`testProfileSignOutRemovesModeratorOnlyComments`, and
`testProfileDiscussionStaysOpenAfterVoting` in `clawUITests`, with
`TEST_RUNNER_RUN_PROFILE_FIELDS_TESTS=1` and
`TEST_RUNNER_CLAW_UI_TEST_BASE_URL` set to that loopback URL. Use a normally signed
Debug simulator build so the shared keychain entitlement is available.
The fixture includes `profile_moderator` (password `test`) and a deleted comment
to verify that an open profile clears moderator-only content after sign-out.

### Network request behavior

Native feeds and story details load HTML from view tasks; pagination runs when
its last row appears. Successfully loaded content (including empty feeds) is
reused for that view's lifetime. Overlapping story reads share one request,
which is cancelled when its last caller disappears. Pull to refresh remains
explicit. Pagination stops after an empty page and cannot start during a
first-page refresh.

Tag metadata uses its persisted cache until manually refreshed.
Native navigation does not preload hidden WebKit feeds or story pages; voting
and commenting load their action document on demand. Authentication and action
changes refresh previously requested content, without loading unvisited feeds.
Hottest, Newest, and configured Tags widgets request fresh stories approximately
hourly. Each feed caches up to ten stories from its last complete refresh.
The Tags widget keeps the ten most recently refreshed server and tag
combinations. Hottest and Newest have separate caches for each server.

Long-press a widget and choose **Edit Widget**. Small widgets let you choose
one or two stories and a style independently. **Background Icon** places a
translucent symbol behind the stories, **Title and Icon** adds a header, and
**Plain** shows just the stories. The default is one story with a background
icon. On larger widgets, turn off **Show Title and Icon** to show one more
story per column.

For a Tags widget, search for one or more tags to show stories matching
any of them. Leave **Custom Title**
blank to display the selected tag names. Add another Tags widget to follow a
different set of tags.

The native loader and WebKit document navigations share process-local pacing
and HTTP 429 cooldown handling. Profile images, WebKit subresources, and the widget's separate
process are not covered by a single global request budget.

### Saved stories

Sign in to Lobsters with a supporter account, tap your username in
**Settings**, then choose **Saved** beside **Stories** and **Comments**.
Only your own profile shows Saved.
Tap the bookmark in a discussion or press and hold a story and choose
**Save** or **Unsave**. Both controls work on iOS 26 and later.

Saved uses the same list as Lobsters on the web. Tap a story to open its
discussion, scroll to load more, or pull down to refresh after saving on
another device. You can save or unsave stories from a list and refresh Saved
without marking comments as read. Tag filters can hide a bookmark, so Claw may
show **Save / Unsave** until it can confirm the story’s status. Signing out
clears the list from Claw.

### Swipe gestures (iOS 27 and later)

Open **Settings → Layout → Gestures**, select **Stories** or **Comments**, and
choose short and long swipe actions in both directions. Swipe the interactive
sample to preview the current settings without performing any actions or changing
the sample. On stories and comments, a short swipe reveals buttons and a full
swipe performs the configured long action. **None** disables a
slot, and **Reset Gestures to Defaults** restores all eight preferences.
Layout, Comment Colors, and Gestures share the same preview styling. Layout shows
multiple loaded Hottest stories when available, with placeholders as a fallback.
Gesture samples reflect the selected story layout, text size, and comment colors.

Stories default to vote/unvote and share the Lobsters URL on the right, and
save/unsave and hide/unhide on the left. Comments default to vote/unvote on the
right and reply on the left, with full swipes disabled. Story sharing also offers
the submitted URL and its archive URL; comments can share or expand/collapse.
Voting, saving, hiding, and replying require a signed-in supporter account and
use the current Lobsters webpage controls. Sharing and collapsing work signed out.
List bookmarks use the website's authenticated save action without opening
the discussion. If a story moves in a ranked list, Claw looks on neighboring
pages. A missing row alone leaves unrelated bookmarks unchanged. For Newest,
Claw checks the submitter's paginated stories so the website's Last Read divider
stays put. Once Claw has an authenticated token, an explicit Save or Unsave can
still finish if an optional page lookup temporarily fails.
Lobsters shares a bookmark across submissions in a merged discussion.
Claw tracks the bookmark and the merge marker separately so a delayed feed
can report a merge without undoing a confirmed save.
Claw checks each submission separately because a moderator can replace a
submission without changing the count. When two submissions consistently
return different bookmark states, Claw keeps both answers until it sees a
change. Each batch of background checks covers at most six distinct pages,
including failed lookups. If a row still shows **Save / Unsave**, tapping it
checks the current action before sending it.
Discussion bookmarks and Hide refresh their webpage first. Votes reuse the
loaded page after a completed request. Claw checks a matching cached vote on
a fresh page before confirming it.
Profile votes with unknown account state read the current state before toggling.
The app continues to support iOS 26; gesture settings and swipe actions require iOS 27.

Profile story JSON can contain null URLs for text posts and null descriptions for
link posts. Both decode as empty strings, matching the native HTML models. The
disposable fixture supports both Lobsters voting APIs and generates links with
the instance's loopback port. UI checks scroll to shared fixtures and accept the
system share sheet's Copy action as either a cell or a button.

`testStorySaveAndHideConfirmationsSurviveHeaderVotes` checks that saved/hidden
labels remain correct across independent header votes. Model tests also cover
optimistic updates and responses begun before a completed action.

`testStorySaveConfirmationYieldsToFreshStateAfterRefreshFailure` fails native
story reads through the local fixture's `/_claw_test/story_action_snapshot`
control while a real WebKit Save succeeds. It waits for that control's GET response
to confirm a failed background refresh before checking that Unsave is preserved.
Another client then unsaves the story.
After recovery, a successful refresh must show Save even though the native saved
field is unchanged from its original value. Account-state snapshots record when
their request started, so newer successful reads supersede confirmations while
older responses, cached copies, failed reads, and optimistic changes do not.

`testStorySaveAndUnhideAfterAnotherClientChangesState` uses the fixture's
`/_claw_test/story_action_state` control to unsave and hide a story outside Claw.
After refreshing, it performs Save and Unhide, verifies the server state, and
reopens the story to check persistence. The session integration test also covers
the reverse Unsave and Hide actions through a second authenticated webpage.

`testStorySwipeVoteAfterAnotherClientChangesVote` removes a vote outside Claw,
refreshes the native story, and checks that a swipe Upvote persists after reopening.
The session integration test checks both Upvote and Unvote after external changes,
including profile actions whose account state is unknown, while preserving the
loaded webpage after completed vote requests.

`testFeedSwipeVoteMatchesDisplayedActionWhenRefreshFails` uses the fixture's
`/_claw_test/feed_swipe_vote` control to fail native feed refreshes while detail
votes and real WebKit actions continue. It checks both stale Upvote and Unvote
buttons against the actual local server vote and score, then restores the original vote.

### Nightly compatibility tests

The Build and Integration Test workflow checks `lobsters/lobsters` nightly at
07:17 UTC (02:17 EST / 03:17 EDT). Development runs the full unit, integration,
and UI suite against the resolved upstream commit in an isolated local server.
No test requests go to the production website.

Scheduled runs skip Claw/Lobsters revision pairs that have already passed.
Failures are retried on the following night. A missing or expired success cache
causes a fresh test run. Pushes, pull requests, and manual runs still run the
suite by default; manual runs can enable `only_if_upstream_changed` to use the
nightly skip behavior. Run summaries record the upstream revision, and failed
runs retain test diagnostics as artifacts.

GitHub runs schedules from the default branch and can disable them after 60
days without repository activity. Check the workflow's enabled status if the
repository has been idle; see [GitHub's scheduling documentation](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule).

### Parser resilience coverage

Story feeds return readable rows plus a skipped-row count. Claw keeps a visible
warning until a complete refresh succeeds. Unknown nonempty feeds and login or
error pages fail explicitly; they are not reported as empty feeds. Missing
metadata is omitted or displayed as unknown. If a comment tree cannot be read
reliably, the story remains readable and its comments show a retry message.

The suite retains historical HTML in `clawTests/Fixtures` and applies layout,
missing-field, malformed-row, and comment-tree mutations. Fetcher tests cover
partial pagination, failed refreshes, warning retention, and recovery. The local
compatibility test also checks exact seeded story content and comment parents
against current upstream HTML; it does not depend on JSON endpoints.

After the normal Docker setup, seed the parser fixture in your disposable
Lobsters checkout (using that checkout's unique Compose project name):

```sh
docker compose run --rm -T app bin/rails runner - < /path/to/claw/.ci/seed-parser-fixture.rb
```

Run the `claw` scheme in Debug with `CLAW_UI_TEST_BASE_URL` set to that instance's
loopback URL. The existing UI tests also need the vote/profile fixtures created
by the integration workflow.

Scheduled and manual workflow runs test both development and the recent release
baseline pinned in `.github/released-claw-ref`. The baseline is App Store version
27.3.3 build 1014, built from PR #160 (`82e920843263b96af98f47e99a25dd48454d689d`).
Update that full commit SHA and this version/build record when shipping a release;
GitHub's old release tags do not track current App Store builds. Each matrix leg
uses its own disposable server and retains separate failure diagnostics. Both
legs must pass before a scheduled revision combination is cached as successful.
Push/PR checks run development only and cannot satisfy the combined nightly cache.
The release leg runs `clawTests`, including live parser, login, session, and
authenticated webpage action coverage against the local server. UI layout,
animation, navigation, and launch-performance checks run only on development;
the released app's source and tests are not overwritten by the current harness.
The integration suite runs on GitHub's hosted `xcode-27` Macs. Each job
installs the Ruby version and gems pinned by the selected Lobsters commit,
prepares fresh SQLite databases, and starts Puma on an unused loopback port.
The simulator and the server share that job. Developers can continue to use
the Docker setup above for local testing.

CI uses one Puma process and request thread because Lobsters development mode
rewrites generated inline templates on disk; concurrent writers can truncate them.

Each integration job creates its own simulator and records its ID before booting,
so cleanup can delete it even if SimSlim setup fails. SimSlim 0.16.0 is installed
from a release archive verified against its pinned SHA-256 checksum. The
[SimSlim profile](.ci/simslim-ci.json) keeps StoreKit, web, account, and sharing
services available. Tests run serially on that simulator, so the job does not run
a watcher across other simulators on the host. Simulator images are not cached.
The unit-test bundle configures local StoreKit before the app initializes its shared
store, preventing a fresh test host from caching the Sandbox environment. Entitlement
tests wait for verified purchase and expiration publication before checking recovery.
Retries repeat only failed tests, up to three attempts. The test step has a shorter
timeout than its job so failures and cancellations can retain diagnostics and clean up.

#### Comment depth and link regression tests

Comment indentation adapts to the available pane width and Dynamic Type size.
When further indentation would leave too little reading space, **Continue thread**
opens the next part of the discussion. Thread colors retain the original discussion
depth when opening a continuation or a linked comment. Native comment links (`/c/<id>` and story
URLs with `#c_<id>`) open the target comment and its replies at the top, with
**View all comments** to return to the full discussion. This also works through
the **Open in claw** share extension.

Use a disposable local Lobsters instance and set `TEST_RUNNER_CLAW_UI_TEST_BASE_URL`
to its loopback URL when running these tests. Set the same port in
Lobsters' `config/environments/development.rb` so generated URLs stay local to
that instance. After running the
Lobsters Docker setup (which creates the `test` user and tag), copy
`scripts/seed_comment_depth.rb` into that checkout and run:

```sh
docker compose run --rm app bin/rails runner seed_comment_depth.rb
```

Use the instance's `COMPOSE_PROJECT_NAME` for this command if it is isolated.
The fixture creates a ten-level thread, a sibling reply, an independent root,
an internal comment link, and a four-level branch ending at the portrait phone
depth limit. To run its UI tests on an iPhone 16e simulator:

```sh
TEST_RUNNER_CLAW_UI_TEST_BASE_URL=http://localhost:3006 \
TEST_RUNNER_RUN_COMMENT_DEPTH_UI_TEST=1 xcodebuild test \
  -project claw.xcodeproj -scheme claw -configuration Debug \
  -destination 'platform=iOS Simulator,name=<your simulator>' \
  -only-testing:clawUITests/clawUITests/testCommentDepthContinuation \
  -only-testing:clawUITests/clawUITests/testCommentContinuationReplyPresentsComposerWithoutNavigatingBack \
  -only-testing:clawUITests/clawUITests/testCommentDepthAdaptsToWidth \
  -only-testing:clawUITests/clawUITests/testCommentContinuationSurvivesWidthChange \
  -only-testing:clawUITests/clawUITests/testCommentLinksOpenHiddenReplies \
  -only-testing:clawUITests/clawUITests/testCommentLinkRefocusesAfterViewAll
```

These tests are skipped unless explicitly enabled and must only use the local server.
The comment tests default to port 3006; set `TEST_RUNNER_CLAW_UI_TEST_BASE_URL`
if using another loopback port. The adaptation and
link tests also run on iPad; the continuation tests assert the narrower phone layout.
The refocus test repeats the linked-comment → full-discussion transition three times
and scrolls the result to catch layout hangs on iPad.

Comments are projected into one lazy list of visible rows. Collapse state is keyed
by comment ID, while local indentation and original discussion depth are separate.
Each row draws its own ancestor guides; it does not contain or measure descendant
views. This keeps subtree changes and width changes out of nested lazy layout.

#### Native story and profile links

Links to stories (`/s/<id>` with or without a title), profiles (`/~<username>`
or `/u/<username>`), and comments open inside Claw. This includes story title,
domain, and chevron taps when the submitted URL points to a supported Lobsters
page. Long-press a link card to preview its destination. Tap the preview to
expand it, or tap outside to dismiss it. Turn off **Settings → Advanced → Link Peek**
to keep the menu actions without loading previews. Story previews load anonymously.
Opening a preview reloads the story with your current session and marks it as read.
Web previews open in the selected browser. For native links,
choose **Open in Browser** to bypass Claw's native view. **Share Link** shares the link's full URL, including
resolving relative links against the current page.
Inside comments, link blocks keep their own menu. Long-pressing the comment body
opens the separate comment menu with **Share** and **Collapse** actions, plus
**Reply** when signed in with Claw Pro and the comment accepts replies.

Comment headers show a relative timestamp and an **OP** badge for the story's
submitter, using each comment's original story when discussions have merged.
Headers respect Claw's Text Size setting. Blue usernames continue to identify
submitters who also marked the story as their own work.
Comment usernames also preserve Lobsters' green new-user styling and muted,
struck-through inactive-user styling. Author blue takes precedence over the
new-user color; inactive usernames retain their strike-through in either case.

The integration workflow seeds and tests native story/profile navigation and
the browser override. To run these checks locally, seed a disposable server
with its actual loopback URL and Compose project name:

```sh
LOBSTERS_BASE_URL=http://localhost:3007 COMPOSE_PROJECT_NAME=claw-lobsters-<unique-id> \
  docker compose run --rm -T -e LOBSTERS_BASE_URL app bin/rails runner - \
  < /path/to/claw/.ci/seed-native-link-fixture.rb
```

Run `testSignedInStoryPreviewOnlyMarksReadOnCommit`, `testIncomingLinkReplacesExpandedPreview`,
`testLinkPeekAdvancedSetting`, `testLinkPeekDisabledKeepsMenuAndTap`,
`testStoryAndUserLinksOpenNatively`, `testNativeLinkCanOpenInBrowser`,
`testCommentLinkPreviewOpensProfile`, `testWebLinkPreviewOpensBrowser`, and
`testCommentAndLinkContextMenusStaySeparate` in
`clawUITests` with `CLAW_UI_TEST_BASE_URL` set to the same URL in `xcodebuild`.
