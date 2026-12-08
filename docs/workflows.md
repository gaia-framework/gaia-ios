# Workflows on iOS

Under **Layout → Manage groups**, add a group or choose one to edit. Search the member list by step name or ID. The selected count includes members hidden by the search. Save the group and then the draft to share it with other clients. **Remove group** keeps its steps and connections.

A connection in progress belongs to its draft. Switching workflows, archiving the draft or removing its source step or outcome cancels it. Choose **Connect** on an available step to start again.

Open **More → Workflows** on the selected GAIA server and find a draft using the status and name filters. **Design** contains the graph, steps, resource slots and draft actions. **Expand designer** opens the graph in its own workspace. Swipe the canvas to pan, pinch to zoom, and drag the dotted handle at the top right of a step to move it. With a hardware keyboard, focus the step and use the arrow keys. Choose an outcome along the bottom of the step and then its destination to connect two steps. **Configure selected step** offers the same connections through accessible form controls. Under **Layout**, choose **Left to right** or **Top to bottom** to arrange steps after their predecessors. **Fit all** shows the complete graph.

For **Subworkflow**, **For Each**, or each **Parallel** branch, choose a published child in the same project and select the version to pin. Selecting a different child initially pins its current publication. Parallel branches have independent inputs and pins. **Finish when** and **Concurrent children** control their join and concurrency. Publishing a new child version leaves earlier pins in place. Search a picker by name or identifier. An unavailable saved selection remains visible until you replace it. Device actions and GitHub repositories depend on the selected trusted device or installation. Template imports use the same child and resource catalogs for the destination project.

Tool arguments can use literals, the execution input or earlier step results. Declared properties and output schemas supply field choices. The JSON editor remains available for expressions and provider-specific options. A resource slot binds a symbolic reference in the draft to a connected account or trusted device on this server. Saving uses the current workflow revision. The Versions section lets you export or restore an immutable version as an editable draft.

Triggers pin a published version and runtime. The Watcher picker lists Watchers in the same project, including personal Watchers for a personal workflow. For a GitHub trigger, link the installation in Settings, choose it in the workflow, then choose a repository your linked GitHub account can read. Inspect the run’s version, trigger delivery, mapped inputs, approval details and parent or child executions under Runs. If an external operation needs attention, enter evidence before recording the verified result or confirming a repeat. A repeat asks you to accept the risk of duplicating the external action. A rerun creates a separate execution using the original version and input.

A library row shows **Draft only** until its first publication, then shows the latest published number. Choose **Publish first version** in Design or Versions. Under **Versions**, expand a version and select it for new runs or triggers. An existing selection stays pinned when another version is published. Retry a failed version-history read from the Versions section while keeping draft edits.

Use **Find step** to search by name, ID, type or group and center a result. The outline includes each outcome and destination. When space is limited at larger text sizes or in a short window, open **Canvas actions** for search, layout, and step commands. **Layout → Manage groups** creates or edits presentation groups. A collapsed group keeps its external connections visible and shows its member count. Choosing a hidden member in the outline reveals it in the current view. **Focus** centers the selected step at reading size in one tap from **Fit all**. In an editable draft, the ellipsis beside **Focus** opens actions for that step, including **Inspect step**. Unpositioned graphs use a vertical layout on compact screens. The selected route shows its incoming direction on all four sides of a card.

An archived workflow shows its saved revision above the section picker. If the graph consists of one ungrouped step with no connections, tap its row to inspect the saved step or choose **Expand designer** to open the canvas. Larger graphs open inline. Expand **Read-only definition** for the full JSON or use the toolbar’s export action to save a template.

## Native verification on a Mac

Use an iOS simulator or device signed in to a disposable account on the workflow-enabled backend. Select the **gaia-ios** scheme in Xcode. Set **GAIA_UI_REVIEW**, **GAIA_UI_WORKFLOW_DESIGNER** and **GAIA_UI_WORKFLOW_ARCHIVE** to **1** in the Test action’s environment. The enabled UI tests create their own workflows.

From the iOS worktree, select an available simulator UDID and run the package and application tests.

~~~sh
swift test --filter WorkflowsClientTests
xcrun simctl list devices available
xcodebuild -project gaia-ios.xcodeproj -scheme gaia-ios -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -only-testing:GaiaUITests/GaiaPresentationReviewTests/testWorkflowCanvasInspectorAndSavedNodeLabel \
  -only-testing:GaiaUITests/GaiaPresentationReviewTests/testPublishedChildCanBeChosenAndItsVersionReopened \
  -only-testing:GaiaUITests/GaiaPresentationReviewTests/testSearchAndRevealStepInLargeWorkflow \
  -only-testing:GaiaUITests/GaiaPresentationReviewTests/testRegionalCanvasFitFocusZoomAndPanPerformance \
  -only-testing:GaiaTests/WorkflowCanvasTests \
  -only-testing:GaiaUITests/GaiaPresentationReviewTests/testWorkflowArchiveRequiresConfirmationAndPreservesReadOnlyHistory \
  -resultBundlePath "$TMPDIR/gaia-workflows-ui.xcresult" test
~~~

Check the test summary for executed tests and inspect the focused-designer screenshot attachment. Repeat on an iPhone in portrait and an iPad in landscape. Verify VoiceOver traversal through both named ports, movement with a hardware keyboard and opening a workflow notification after an app restart. For each configured runtime, start a published decision workflow, reconnect the app, approve the waiting occurrence and inspect its completed output. This checks the platform rendering, notification routing and session recovery that portable SDK tests cannot cover.

The complex-designer UI test uses the [16-step release-readiness graph](examples/workflow-release-readiness.json). With a disposable owner session, create a workflow through `POST /api/v1/workflows` with the fixture as `draft` and a unique `name`. Set **GAIA_UI_WORKFLOW_COMPLEX_NAME** to that name for the Test action. On iPhone and iPad, this case fits the diagram, collapses the four-step review group, finds Owner approval by name, reveals its connections and opens the inspector.
For the 256-step regional delivery example, set **GAIA_UI_WORKFLOW_REGIONAL_NAME** to the published workflow title. The native performance test searches for route 127, alternates Fit and Focus, zooms and pans on the full graph, and records elapsed and scrolling/deceleration metrics to the result bundle. Use a Release build on a physical iPhone and iPad with Instruments’ Animation Hitches template for device frame deadlines. Record the device, refresh rate, OS, missed deadlines and the 95th-percentile frame time. The pure Swift geometry regression covers all 255 connections, cached camera changes and moving a single output.

A Watcher-triggered execution offers **Open originating Watcher check** when GAIA retained its check ID. The detail reads that check directly, including checks older than the Watcher's recent history, and can open the Watcher. Older per-item executions can open the verified Watcher's history. On the Mac, run `GaiaPresentationReviewTests/testOpenExactCheckFromWatcherTriggeredExecution` with `GAIA_UI_WATCHER_WORKFLOW`, `GAIA_UI_WATCHER_EXECUTION`, `GAIA_UI_WATCHER_CHECK` and `GAIA_UI_WATCHER_SUMMARY` from the signed-in fixture. Also open each route from a signed-in iPhone or iPad, return to the execution with Back, and verify that a missing or inaccessible check shows the retry state.
