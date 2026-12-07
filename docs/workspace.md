# Projects, scheduled tasks, and Computers

These features use the signed-in account on the selected GAIA server. The backend owns project membership, task execution, Computer availability, and desktop control.

## Projects

Open **More → Projects** to browse a project's chats, Knowledge, and Memories. A project can have instructions and a default assistant. Moving a chat changes its project context for future requests and preserves its transcript. Files and memories have their own membership. Keep these operations separate when extending the [project client](../Sources/GaiaSDK/Clients/ProjectsClient.swift). The [project view](../Gaia/Views/Content/ProjectsView.swift) uses the system document picker for file transfers.

## Scheduled tasks

**More → Tasks** manages schedules and execution history on the server. Tasks can use a new or an existing conversation. When saving an edit, the [scheduled tasks service](../Sources/GaiaSDK/Clients/ScheduledTasksService.swift) fetches the latest task and checks for conflicting edits. Preserve advanced fields the editor does not expose. Creating a task or triggering an execution can have side effects, so reconcile uncertain results before retrying.

## Watchers

Open **More → Watchers** to manage a standing instruction. The server observes the chosen tool or device event even while the app is closed. Select a watcher to read its recent checks, delivery receipts and any observation gaps. Match settings control the first check, notification cooldown and optional follow-up Run.

## Computers

Open **More → Computers** for inventory, or select a Computer from chat. Use the [Computer model](../Sources/GaiaSDK/Models/ComputersModels.swift) to interpret lifecycle and execution availability together. A ready VM can still have an offline agent. When a later inventory or detail response omits a previous availability reason, clear the warning.

The [desktop viewer](../Gaia/Views/Settings/WorkspaceDesktopView.swift) supports Fit, zoom presets, and pinch to zoom. Zoom and pan are local viewing operations. Remote input requires verified control. **Take control here** acquires manual control in the current viewer. **Return control to Run** explicitly hands it back. Closing the viewer or signing out stops local input and must not be treated as confirmation that the Run regained control.
