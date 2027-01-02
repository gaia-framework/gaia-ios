# GaiaSDK for Apple platforms

The Apple app and external Swift clients use the same source package. The package product and import are both `GaiaSDK`. It supports iOS 18.6 and macOS 14 or later and has no third-party dependencies. The app uses a local package reference to the repository root so a change to an API contract and its consumer can be reviewed in one pull request.

The language-model catalog requests the expanded v1 representation. Check `model.inputModalities` for `video` or `audio` before offering each input. Older servers can return ordinary JSON and omit either modality. In the app, open **+** and choose **Attach MP4**, **Attach audio file**, or **Record audio**. Both file pickers support multiple selections.

Use `model.inputLimits` to check `maxAttachments` and any per-type limits (`maxImages`, `maxAudioFiles`, `maxVideos`). Saved references count toward both totals. Only inline data URLs count toward `maxInlineBytes`, including the prefix and Base64 padding. On older catalogs without limits, the app keeps the five-attachment and 24 MiB encoded limits for messages containing audio or video.

In a chat without an assigned assistant, use **+ → Choose model** or open **Chat settings → Model**. Switching to a model with different limits keeps your prompt and attachments. If a message no longer fits, switch back or remove attachments to send.

On servers with Watchers enabled, use `gaia.watchers.list()` to load the current account’s watchers and `gaia.watchers.history(id:)` for recent checks and delivery results. The same client supports creating, editing, pausing, resuming, and deleting watchers.

In the app, open a completed watcher and choose **Watch again** to review its settings. **Create watcher** starts a separate watcher with a quiet first check. The completed watcher retains its history.

## Code

The [Code clients](../Sources/GaiaSDK/Clients/Code) group session APIs, workspace
operations, review, attachments and automation. Their [models](../Sources/GaiaSDK/Models/Code)
carry the same wire format for Assistant and GAIA Code. Use the matching
[client tests](../Tests/GaiaSDKTests/Code) for request examples. The separate
[review package](../Sources/GaiaCodeReview) groups SwiftUI views and state by feature
with [focused tests](../Tests/GaiaCodeReviewTests). The Assistant's
[Code screens](../Gaia/Views/Code) host the session list and one-time pairing sheet.

Use `let code = gaia.codeSessions` after signing in. Check
`try await code.capabilities().available` before showing navigation. A server
without this feature may return 404. Missing, disabled, denied and unknown
versions leave the rest of Assistant available.

In Assistant, open **More → Code** to browse sessions. **Needs attention**
uses `CodeSession.needsAttention` to find pending approvals, questions, blocked
or failed tasks and reviews with failed checks. Stopping a task clears it from
this filter even if the server still includes the last request.
Clear the filter to return to all tasks and workspace actions. The detail
screen shows the host, branch, model and latest status. When permitted, review
check output and the diff, request another change, or stop active work. Opening
a session only reads it. The **Open in GAIA Code** button passes just
the session ID to `gaia-code://session/<id>`. The native receiver must already
be paired or ask the user to pair. If native opening fails, `CodeHandoff`
constructs a browser fallback only from a valid HTTPS `capabilities.webOrigin`.
Both destinations authenticate independently of Assistant.

Offer task management from personal chats only when `capabilities.canManageChatTasks`
is true. This requires a recognized confirmation policy. Draft suggestions use
the separate `chatDelegation` capability and remain opt-in.

When `capabilities.canManageRepositories` is true, offer **GitHub repositories**
even if there are no targets. Use `code.githubRepositories(capabilities:search:page:)`
for the signed-in person's imports and one page of available repositories.
Search by owner or name with up to 100 characters. Pages start at 1.
If GitHub is disconnected, link to `code.githubSettingsURL` in Assistant.
Removal remains possible without reconnecting.

After confirmation, pass a row from that response to
`code.manageGitHubRepository(_:repository:in:capabilities:)`. Adding pins the
GitHub repository ID and copies the repository and its Git branch history to
the GAIA server for Managed Docker. The default branch is the initial choice
for new tasks.
Refresh and removal pin the target ID and current revision. Refresh changes
the starting source for future tasks. Removal makes sessions for that import
unavailable and leaves GitHub untouched. Reload capabilities and the list
with the same signed-in client. Require a separate choice of repository and
permissions before starting work. See the [request tests](../Tests/GaiaSDKTests/Code/Review/ManagedRepositoryTests.swift).

When `capabilities.allowsChat` is true, call `startChat` with a prompt,
capabilities and a fresh request ID. This sends `chatOnly: true` without
granting repository access. Use `turn` to continue the conversation.
When the person chooses a permitted target, `attach` sends one versioned
follow-up with a target ID and workspace settings. Verify the local base
before attaching a Local Agent checkout. A `suggestedTargetId` is a hint
only. Adopt the returned session with the same ID and retained history.
Use a new session to work in a different repository. On older deployments,
start tasks with a server-configured target from the first message.
When more than one model appears in `capabilities.selectableModels`, the
new session form preselects `capabilities.model` and accepts a different
choice. Pass its identifier in `options.model`. Omitting it uses the server default.
For a follow-up, use `catalog.selectableTurnModels`. It is empty unless
the deployment advertises `turnModels` and at least two distinct choices.
Pass the selected model and catalog to `turn`. Without an override, the
session keeps its current model. Display the model returned by the server
and use `Turn.model` when available for historical turns.

Check `catalog.reasoningLevels(for:)` using the exact model ID. Only offer
the returned levels. For a model that supports reasoning, pass
`reasoningEffort: .level(value)` on create, follow-up or queue. Use
`.automatic` to reset an explicit setting and omit the field to preserve it
when continuing with the same model.

### Migrating a Code pilot client

The unreleased pilot SDK now groups related arguments. For `create` and
`turn`, move `model`, `reasoningEffort`, `allowDebug` and `permissions` into
`CodeTurnOptions`. For `create` and `CodeSpeech.NewTask`, move `expectedBase`,
`delegation` and `agentWorkspace` into `CodeTaskWorkspace`. The server payload
and the `queue` method are unchanged. Keep the same options and request ID
when retrying an uncertain submission.

```swift
let options = CodeTurnOptions(model: selectedModel, reasoningEffort: .automatic)
let workspace = CodeTaskWorkspace(expectedBase: inspectedBase)
let task = try await code.create(
    targetId: target.id, prompt: prompt, options: options,
    workspace: workspace, capabilities: catalog, requestId: requestID
)
```

A voice task still requires an explicit coding model. Pass any confirmed
session permissions directly to `CodeSpeech.NewTask`. A single-turn debug
approval applies only to that text turn.

### Activity and context

Use the ordered `Turn.activity.entries` to display public summaries, tool
activity and progress in sequence. Load a command result or patch only
after opening it. `Activity.latestContext` reports the most recent usable
sample, excluding samples from before compaction. Its percentage is
relative to the input budget after reserving output. Keep estimates
labelled and cumulative run totals separate. The Code composer shows only
the ring. Its accessibility value and the details popover include the
percentage. With no usable sample the control stays hidden.

### Session permissions

Show session-wide controls only for paired clients when
`catalog.sessionPermissions == true`. For a direct request, offer a single
debug turn through `allowDebug` or a session grant through
`CodeSession.Permissions.debug`. Only enable Auto when
`catalog.approvalTools(for:)` returns eligible tools for the target.
Show the exact list before a decision. The `code_workspace` tool includes
edits and checks in this task's checkout.

Pass both permission flags with each direct submission that uses an active
grant. A queue entry cannot expand permissions. Use
`revokePermissions(_:capabilities:)` with the current version to withdraw
both flags immediately. A pending proposal requires its own explicit
`decide` action. After a lost reply or conflict, fetch the task again before
another decision. Publishing has a separate approval path.

### Organizing sessions

When the server advertises `projects`, the shared native session list also
supports Code projects, pinned projects and pinned sessions. These are independent
of personal Assistant projects. Submit the latest organization version with
each change. On a conflict, reload the list before deciding whether to retry.
Use `page(after:)` with an opaque cursor to read older sessions incrementally,
or `list()` to follow all pages and merge repeated IDs. The archive decision
uses both organization and session versions. Only the matching session revision
is removed from Recent, pinned and project lists.

A paired client with `linkedChecks == true` can save two reviews using
`updateProjects(.linkChecks(first:second:), version:)`. Check the ordered
`linkedChecks` in the receipt against both reviewed snapshots before
calling `rerunLinkedCheck(_:on:capabilities:)` independently for each.
Keep the server-issued request IDs intact. To resume after an interruption,
read `projects()` again and reload pending sessions. Only rerun checks whose
session ID, version and revision still match. `.unlinkChecks` removes the
saved pair with the current organization version. Without this capability,
the ordinary `.rerun` action remains available when advertised.

For groups of 2–8 tasks, a paired client also checks `checkBatches == true`.
Read the latest details, build a `CodeProjects.CheckReview` for each approved
review, then call `updateProjects(.saveCheckBatch(reviews), version:)`.
Recheck the ordered `checkBatch` receipts before each pair of submissions.
Only pass unchanged receipts to `rerunBatchCheck(_:on:capabilities:)`. An
accepted request is separate from a passing check. Read each task again
for the result. `.forgetCheckBatch` clears only the group.

Paired deployments advertising `supportsWorkflows` let you combine approved
routines. Load `workflow(catalog:)` first. Construct 2–8 distinct
`CodeWorkflow.Selection` values, with prerequisite routines first and
additional earlier IDs in `after`. The SDK includes mandatory prerequisites
even when their previous checks passed. Call `startWorkflow(_:catalog:requestId:)`
once per approved plan. Preserve the request ID for a retry and inspect the
current workflow if a response is lost. Open a listed task using
`openWorkflowTask(_:)`. Use `cancelWorkflow(_:catalog:)` to stop pending
steps while allowing running tasks to finish.

**Open shared session** accepts an opaque ID or a Code web link. The app
extracts only the ID from the link, looks up that session with the current
account, and leaves the server address unchanged. The recipient still needs
independent access. Share only with people who should know this identifier.
Target rows include the branch and host so identical repositories on a
managed host and a Local Agent remain distinct. Only targets already
authorized in the server catalog are offered. When `target.local == true`,
use `inspect(_:)` to show the exact commit and local paths excluded from the
new worktree. Supply the returned `base` in `workspace.expectedBase`.
After a conflict, inspect again before authorizing the retry.

When `catalog.verifiesWorktree(session)` is true, both Apple interfaces
check `freshness(of:)` on focus and every 30 seconds in an open review.
Offline reviews remain readable. If files changed, rerun checks and review
the new revision before committing. A change in session version triggers
a fresh read. The server still authorizes each action independently.

Use `code.diff(id:scope:)` when `reviewScopes` is available during review.
`CodePatch` groups the resulting unified diff by file and reports old and
new line numbers from each hunk. A previous turn may lack a saved comparison.
The native review defaults to the branch diff and anchors new comments only
to current lines of verified paths in that comparison. In GAIA Code, paired
interactive users can stage or unstage when permitted. A commit decision still
covers the entire reviewed change. A separate read-only discussion is available
when `sideChat` is enabled.

Open **Diff display** to switch between inline and side-by-side review,
wrap inline changes, highlight changed words, or hide import lines and
whitespace-only edits. Narrow views and accessibility text sizes use inline
review. New and deleted files always use one line-number column.
Filters affect only the display. Totals and commits include every change.
Clear both line filters before staging or unstaging a file or hunk.

For a custom review, pass `CodePatch.DisplayOptions` to
`file.displayRows(options:limit:)`. The limit counts original patch lines
before filtering or alignment. Anchor comments to the original line’s
`after` value on the new side of the branch diff, never to a visible row
index. Highlights are ranges in the original line text.

```swift
let sessions = try await code.list()
if let first = sessions.first {
    let current = try await code.detail(id: first.id)
    print(current.state, current.version)
}
```

`create`, `turn` and `stop` take a UUID per user decision. Keep the same UUID and
original payload for uncertain retries. On HTTP 409 refetch the session and
ask the user to review again. Do not automatically reapply the command.
Only compare snapshots for the same session and account. Discard all
session state and handles when changing accounts or deployments.

Use `agentTranscript(sessionID:activityID:agentID:before:)` on
`CodeSessionsClient` to read an individual worker's public messages.
Omit `before` for the latest page. If the response supplies a `before`
cursor, pass it unchanged to fetch the preceding page and prepend those
messages in the order returned. Keep each cursor and context reading
with the same session, activity and worker.

When `catalog.customBranches == true`, pass `CodeTaskWorkspace(branchName: "feature/calendar")`
to `create` or `CodeSpeech.NewTask` to request a new task branch. For a
Local Agent, include the inspected `expectedBase` in that workspace. Omit
`branchName` to keep the automatic `gaia/<session-id>` name. Check
`CodeTaskBranch.accepts(_:base:)` first. The server also checks the grant
and branch availability.

`GaiaCodeReview.CodePrompt` inspects local repositories automatically when
the target or starting branch changes. **More settings** beside **Host**
shows the starting commit, clean status and **Refresh checkout**. Local
changes, disabled checks and inspection failures remain visible when
settings are closed. A local base conflict opens settings and triggers a
fresh inspection before the person can retry.

Pass the selected target’s `CodeCapabilities` to `create` and validate
the workspace with `catalog.permits(_:on:)`. Use `target.startingBranches`
for the approved base choices, `target.permittedAccess` for permission
levels and `catalog.relatedTargets(for:)` for the eligible group.

- Omit `baseBranch` for the host default. A local grant has one approved base.
- `additionalTargetIds: nil` keeps the eligible group. An empty array
  limits the task to its primary repository. Otherwise supply up to 15
  distinct approved target IDs. Eligibility alone does not schedule work.
- `.workspace` is omitted on the wire. For `.read`, omit debugging,
  delegation and active session permissions. Use `.full` only after an
  explicit warning and confirmation on an eligible paired text client.
  Do not start a full-access task from voice.
- `githubSettingsURL` opens Assistant’s shared GitHub settings on the
  same origin. The URL never carries credentials or a return URL.

Use `parentTaskId` to group delegated sessions when the parent is in the
current list. Preserve independent rows for attention and search results.
The parent snapshot’s `relatedTasks` includes per-repository status and
optional changed file counts and check results. Read the child’s own
detail before opening its diff or taking any action. Never reuse a
parent’s revision, branch or GitHub permissions for another session.

For a foreground message sent by the user in GAIA Code’s main task composer,
pass `CodeTurnOptions(directComposer: true)` to `turn`. On a paired client the
SDK includes `githubHead` only for a reviewed GitHub session whose last
push matches the current commit, even before a pull request exists.
The server checks the
request, permissions and live GitHub state separately. Leave the default
off for handoffs, voice, queued work and programmatic submissions. Keep the
original snapshot and options on an explicit retry.

For each revision action, check `code.allowsReview(action, on: current, capabilities: catalog)`
on the same client that will submit the request. Pairing by itself does
not allow GitHub writes. Paired clients require the action in both
`catalog.actions` and `current.githubActions`. Managed Docker and Local
Agent both use `act` with the current version, reviewed revision and a
distinct request ID for each decision. Require separate user confirmation
for each operation, showing the destination and exact commit before publishing.

| Action | Confirmation body | Prerequisite |
| --- | --- | --- |
| `.commit` | Commit message | Verified changes with passing checks |
| `.push` | Omit | Current reviewed commit and destination |
| `.draft` | Single-line title, up to 200 UTF-16 code units | The reviewed commit has been pushed |
| `.ready` | Omit | Existing draft on the pushed commit |
| `.merge` | User-entered exact task branch name | Ready pull request and explicit merge access |

Never prefill the merge confirmation or chain writes automatically. A
successful merge returns `mergedSha`. If the result is uncertain, refresh
the session and inspect the GitHub pull request before another decision.

The separate SwiftUI package product
`GaiaCodeReview` shares the review and decision controls across Assistant
and GAIA Code while leaving the transport in `GaiaSDK`.

When `catalog.supportsRoutines`, call `routines()` to read the approved
definitions. Show the exact target, host, branch, instructions and model
before calling `start(_:requestId:)`. Checks-only routines skip inference.
The server receives only the selected ID, revision and request ID. Review
the resulting session before authorizing any publication.

When `recentRuns` is present, display at most five past tasks and their
saved check status. Open an entry using `openRun(id:of:)`. It loads the
task with current permissions and verifies the routine identity again.
Opening an entry starts no new runs and leaves its schedule untouched.

For paired Code staging, construct `CodePatch` from the current scoped
comparison. `stageableHunks(scope:in:capabilities:)` maps header line IDs
to eligible ranges. Pass a confirmed range as the `hunk` argument of
`setStaged` with the same session, file and direction. Never substitute a
whole-file request when a range is refused. Changes to the reviewed
revision or index require a fresh comparison. Commit approval covers the
full reviewed changes.

Staging requires review and editing access to this task’s target, a
current revision, and no queued follow-up. The staging receipt must
advance the task version and match the original task and target. If a
receipt is missing or inconsistent, refresh the review before retrying.

Assistant can also create a schedule using `CodeRoutine.Bounds` with
60–10,080 minutes between runs and 1–30 runs. Canceling a schedule
leaves active work running. Paired clients can inspect schedules and
start a single run. After an uncertain response, reload before retrying.

`CodeRoutine.requiresPassing` identifies a prerequisite checks routine.
When present, `prerequisiteMet` must be true for `canStart`. Reload
`routines()` after checks finish. Never infer permission from history.

For a paired interactive managed review, check `allowsManagedReview(_:)`
and the advertised capability before enabling an operation.

- `revisions(in:)` returns the task’s distinct saved revisions. Call
  `range(in:from:to:capabilities:)` for a read-only comparison. Both
  returned endpoints must match. Regular named diff scopes are unchanged.
- `extensions(for:)` filters recipes by repository. Review the image and
  command, then submit the original item to `runExtension`. Accept only
  inert reports through `CodeBrowserReport.parse(_:)`. Never load a URL
  from output or treat the title as markup.
- `mergePreview(path:in:capabilities:)` returns base, current, incoming and
  auto-merged text. Preserve the preview and task while editing.
  `CodeMergeConflict(in: draft)` compares the first complete diff3 block.
  Apply the chosen side using `resolving(_:in:)` on the latest draft, then
  parse again for the next conflict. The choice is local and refuses a
  stale draft. Resolve incomplete or ambiguous markers manually. Check
  `canSave(_:)` and require confirmation before `saveMerge`. It sends the
  file revision and configured source tip with the task version. Refresh
  after a conflict or unknown receipt. Never downgrade to an ordinary
  save or automatically replay a write.

- If `allowsRebase(_:)` is true, call `previewRebase(in:capabilities:)`
  and review the original base, task head and configured target tip.
  Send one choice per outstanding conflict to `resolveRebase`. The
  returned `CodeRebasePlan` includes choices from earlier rounds. After
  confirmation, pass exactly that ready plan to `applyRebase`. Refresh
  after a conflict or uncertain response before deciding again.
- Require a paired client and `allowsAgentDebug(targetId:task:)` before
  requesting one-turn debugger access. Only pass `allowDebug: true` to
  `create` or `turn` after explicit consent to share isolated variables,
  output and screenshots. Omit the flag for queued requests. Display
  `debugEvidence` with the revision recorded for each capture.
- Use `CodeShell.debugAdapters` to discover the host’s DAP runtimes, file
  extensions, launch modes and optional features. A legacy lease offering
  `dap: true` without an adapter list supports Node.js and Python. An
  explicit empty catalog offers no launches. Check `action.allowed(in:)`
  before sending `debug(_:in:sessionID:)` through a paired workspace.
  A local lease requires `debugOnly: true`. It never accepts shell input
  or interrupts.
- Launch with the advertised runtime, a repository-relative path, up to
  64 distinct breakpoint lines and an optional mode of `run` or `test`.
  Supply a separate relative `breakpointPath` for an HTML entry or .NET
  project when the first stop belongs to a different source file.
  `pausedLocation` identifies the selected source frame. A snapshot with
  no frames or selected frame ID can use the reported line in a source
  entry. Project files and assemblies are never treated as source.
  No toolchain or guest browser ships with the Swift package.
- For per-file breakpoints supply one condition string per line, using
  empty strings for unconditional stops. Only single-variable comparisons
  are accepted. Watches toggle simple dotted property paths.
- Read frames, thread IDs, variable references, exceptions and watches
  from the latest shell snapshot. Discard expired IDs. A browser click
  uses 1280 × 720 guest coordinates while the program is running.
  Validate and bound the decoded JPEG before display.
- Consume each lease sequence once. Reconnect after a lost receipt and
  inspect the latest state before deciding whether to repeat an action.
  Terminal text never establishes debugger state.

Use `catalog.supportsHostedChecks(task)` before `hostedChecks(for:)`.
The SDK rejects results for a different SHA. The GitHub section in
the review shows checks for the last pushed commit, independently of
the local checkout. While the section is visible and the app is active,
pending results refresh every 30 seconds.

For large repositories the paired workspace’s `filesPage` method requests
250 paths at a time. Search is case insensitive on the whole path. A query
can contain up to 512 UTF-16 code units. The SDK holds an opaque cursor
trail and rejects moving a cursor between sessions or queries. On a stale
cursor (HTTP 409), refresh from the first page. A legacy server can still
return its entire tree. In that case the SDK filters locally and slices the
snapshot into pages. The original `files(id:)` call remains unpaged.

When `catalog.canPair == true`, **More → Code → Workspace → Pair GAIA Code** shows
the API address. Choose **Create pairing code** to issue a one-time code.
On the web, use **Code → Devices → Pair GAIA Code**. Open **More → Code →
Paired devices** in Assistant to see current connections, pending requests and
trusted installations. Compare the server, account, device name and six digits
before approving. Choose **Stay signed in until removed** only on a protected
device when the server offers it. The ordinary policy expires idle devices.
To refresh a sensitive action, use **Sign in again** for the same account,
reopen the list and choose **Verify again**. Review the action again on the
Code client. **Remove** ends this installation’s access, including child tokens.
Signing out of Assistant can also end the access authorized by that sign-in.
The Assistant hides the code when it becomes inactive. Copying the code
keeps it on this device and sets the clipboard item to expire with the code.
Never give an Assistant token to the dedicated app. The standalone app
accepts the issuing HTTPS API endpoint ending in `/api/v1` and the one-time code.
HTTP is permitted only for loopback development. The exchange uses a fresh anonymous transport.
Renewable access is checked before a write. An inactive client also checks
the lease on return. A temporary connection needs a fresh pairing code after
expiry. Copy unsaved edits before closing an expired file editor.

### Recovering a failed Code session

Deploy the updated Code host before enabling recovery in clients. Older hosts omit
`failureRecovery` and continue to support their existing review and follow-up actions.
Use `CodeSessionsClient.latestSessions(_:)` to merge loaded snapshots before searching.
Match the project assignment to each session, exclude current inactive archives
from counts and pass the assignment to `needsAttention(in:)`. A pending decision
or a new failure can still demand attention. `needsAttention` alone reports the
underlying status without an owner's acknowledgment.

With `projects` and `failureRecovery`, use `updateProjects(_:version:)` with
`.acknowledgeFailure(session:failureId:acknowledged:)`, the current failure ID
and the organization version. Send `false` to undo it. Refresh both the session
and the organization on conflict. Keep archive and pin state independent.
A failed session can offer `.rerun` only with matching verification evidence,
permission and a current revision. Check local worktree freshness, then confirm
before calling `act`. Never resend the task prompt on a retry. A follow-up is
a separate turn using new instructions and requires `canContinue`.

### Optional trusted Code devices

Use this flow only when the issuing deployment enables device trust in
`CodeWorkspaceClient.devicePolicy(endpoint:)` and the user opts in.
Existing deployments continue to support temporary pairing.

1. Call `enrollDevice(publicKey:platform:label:)` on the temporary workspace
   with a new device-only P-256 signing key. Store the exact server endpoint,
   returned ID and protected key reference together. Display the returned
   verification code while waiting for the Assistant’s separate approval.
2. Build a `CodeDevice` with the registered endpoint and ID. Its signing closure
   accepts the validated challenge bytes and returns a raw P-256 SHA-256
   signature. Use `CodeWorkspaceClient.resume(device:onEvent:)` to prove the key.
   The SDK keeps the short-lived bearer in memory. Coalesce foreground restores
   per device. Call `noteForegroundInteraction()` only on actual foreground
   input or scene activation. A trusted proof can refresh near expiry only
   after input within that renewal window. Running tasks and status polls
   cannot extend it. Recheck capabilities and task grants before revealing drafts.
3. Handle `CodeDeviceError.pending`, `.unavailable` and `.revoked` separately.
   An offline server or locked Keychain warrants a retry. A rejected bearer
   warrants one fresh proof. No mutation is automatically replayed. A
   `.verificationRequired` event calls for recent Assistant authentication.
4. For local sign-out, use `invalidateLocally()` on the client and replace the
   stored key with the output of `CodeDevice.removal()`. This proof can only
   remove the matching registration. Retry `deliver()` on the same endpoint
   until confirmed. Keep other deployments and editor-draft keys independent.

Assistant callers use `pairedDevices()`, `approveDevice(_:untilRemoved:)` and
`removeDevice(_:)`. A trusted entry omits both the comparison code and duration
when verifying again. A Code-only workspace cannot manage the list.

Blocked tasks can support two distinct recovery decisions in the paired
client. When `catalog.allows(.snapshot, for: task)`, inspect retained
changes using `task.interruptedBase`. A returned review remains blocked.
After inspecting it, separately authorize `.recover` against its reviewed
revision. Rerun checks before committing. Neither step reruns the previous
model turn or shell. Assistant users can share an opaque ID to resume on
paired GAIA Code.

```swift
let workspace = try await CodeWorkspaceClient.pair(endpoint: endpoint, code: pairingCode)
let catalog = try await workspace.sessions.capabilities()
let task = try await workspace.sessions.detail(id: chosenSession)
if catalog.allowsEditing(task) {
    let page = try await workspace.filesPage(id: task.id)
    if page.hasNext {
        let next = try await workspace.filesPage(id: task.id, moving: .next, from: page)
        // Keep the current page and pass it back with .previous to navigate back.
    }
    let matches = try await workspace.filesPage(id: task.id, query: "src/")
    // Use the same query when changing pages. Open the selected path separately.
}
// When the user explicitly disconnects this window
try await workspace.logout()
```

In the standalone app, editing requires a current review, a session version
and the original file digest. Check `catalog.allowsCommand(task)` before
showing the single-command panel. A target marked `local: true` can still
offer file edits and approved checks through `rerun`. Arbitrary commands
on the originating device and checkpoint restores remain unavailable.
An explicit interactive shell grant can expose a temporary sandbox copy.

For targets where `catalog.allowsShell(task)` is true,
`openShell(in:capabilities:)` opens or reattaches to an isolated snapshot
for the current credential. Each `readShell` result replaces the output
buffer. Use the latest sequence for line input or interrupt. A lost receipt
leaves the outcome uncertain. Reconnect and verify the latest server state
before sending more input. `closeShell` discards shell changes.

### Paired Code speech

Use `CodeWorkspaceClient.speechCatalog()` on the paired credential and
select separate `CodeSpeech.Model` entries for read-aloud and calls.
Use `choice(voice:)` to resolve an advertised voice. Empty lists or a
missing speech route leave ordinary Code sessions available.

A session can carry only the most recent turns. Use `firstTurnIndex`
and `turnCount` for absolute positions. Page toward the beginning with
`history(id:before:)` and toward the end with `history(id:start:)`. The
former boundary is exclusive and the latter is inclusive.

For saved answers, `readAnswer` takes an absolute zero-based history turn and part.
Play each returned part in order. To replay a saved assistant clip, use
`callHistoryPage` and `replayVoice` with its exact session and message IDs.
Each page contains up to 80 messages in chronological order. Pass either
returned cursor to load a neighboring page. Older hosts transfer the entire
archive on each request, so the SDK selects the requested page locally.
Use `callHistory` for exports that need all messages.
The optional `callId` groups saved lines by conversation. The optional
`kind` distinguishes a coding receipt (`status`) from speech (`speech`).
Older messages may omit both fields. Preserve arrival order for lines with
identical server timestamps and keep separate calls distinct.

After explicit disclosure and microphone permission, use
`startCall(destination:choice:)` with an existing session or
`CodeSpeech.NewTask`. A new local checkout requires the inspected
`expectedBase`. Voice calls can submit work under session permissions.
The server records transcripts and assistant audio on the task. Send
only one `exchangeVoice` at a time, starting at sequence zero. Wait for
`ready` before sending 24 kHz mono PCM16 or text. Offer text only on
models with `textInput == true`. Retain the assigned `sessionId` to
open the submitted task while the call continues. Stop capture on interruption or
dismissal and close the call using `stopCall`.

## Agent Teams

Use `try await gaia.agentTeams.catalog()` before offering team mode. Set
`DelegationSettings(enabled: true, mode: "team", teamId: presetID)` on a
conversation or assistant. Omit the preset ID to let the lead choose roles.
For standard delegation, use `DelegationSettings(enabled: true)` as before.

Use `catalog.availablePresets(projectId:)` to show global teams and only the matching project's teams. When `coordinationVersion` is absent, continue sending role-only presets. Version 1 also accepts an `AgentTeamTemplate` alongside the name and roles. For example, to save a plan with an independent reviewer:

```swift
let roles = [AgentTeamRole(key: "author", name: "Author"),
             AgentTeamRole(key: "reviewer", name: "Reviewer")]
let draft = AgentTeamTaskSpec(key: "draft", role: "author", instructions: "Summarize the sample.",
                              acceptance: "Include evidence.", dependsOn: [],
                              requiredFindings: ["summary"], requiredArtifacts: ["report"])
let check = AgentTeamTaskSpec(key: "check", role: "reviewer", instructions: "Check the report.",
                              acceptance: "Verify the totals.", dependsOn: ["draft"], independentReview: true)
let template = AgentTeamTemplate(strategy: "hybrid", strictRoles: true, tasks: [draft, check])
let team = try await gaia.agentTeams.createPreset(name: "Audit", roles: roles, template: template,
                                                  operationKey: creationKey)
```

For coordination version 2 or later, check the catalog for presets and the board for active task edits.

- The owner can opt in with `AgentTeamTemplate(projectId: projectID, shareKnowledge: true)`. Clear consent when changing projects. `board.knowledge` contains prior accepted findings and linked artifact text with source run and task identifiers. Show this separately from current deliverables. It is never proof of current task completion.
- `readResources` allows simultaneous readers. `resources` requests exclusive access. Use up to eight distinct keys per array with no overlap. The server owns lease renewal across runtimes. Refresh the board on `team_resource_busy` or `team_resource_lost` before another assignment.
- Use `try await gaia.agentTeams.availableFallbackModels()` when the owner opens the fallback picker. Store up to three unique model IDs in priority order in `AgentTeamRole.fallbackModels` on the saved preset only. Only hybrid and automatic scheduling can switch models for eligible provider failures before side effects. The optional `attempt.model` and `attempt.fallbackReason` describe what happened.

Persist `creationKey` for retries. An update replaces the template, so pass the full desired template and the current revision. Workflow agent nodes pin both `teamId` and `teamRevision`. Use `gaia.workflows.availableTeams(projectId:)` to find eligible presets. Keep a stale pin until the owner explicitly updates or removes it.

```swift
let board = try await gaia.agentTeams.board(rootRunId: parent.id)
for task in board.tasks where task.state == "review" {
    let detail = try await gaia.agentTeams.task(rootRunId: parent.id, key: task.key)
    // Present detail.acceptance, detail.attempts and detail.findings together.
}
```

Keep the board sequence separate from the run sequence. Page events with
`events(rootRunId:after:limit:)` using the returned cursor. For each change,
retain its exact payload, root and operation key through an uncertain response.
A revision conflict requires a new read and a fresh decision. Approval of a tool
call is independent of acceptance of a task. When an event includes a task,
attempt and child run, match all three before navigating to a worker. Older
events can omit these fields.

When present, `catalog.limits` sets deployment limits for new plans. Enforce
the board’s own `limits` on active work. `maxDependencies` counts edges across
the entire plan. Editing a task replaces its edges. Use a fresh role key for
a new worker and keep saved Assistant role keys stable on edits.

Set `maxRequests` to limit model calls for a task. Use either `expectedResult` or `resultSchema` for objective checks. `AgentTeamResultSchema` describes a flat JSON object with 1–12 named fields of type `string`, `number`, `integer` or `boolean`. Include an explicit `required` array, even when empty. Matching a format cannot establish that the result is correct.

A decision can share up to four findings with four media references each.
Choose up to eight findings from accepted prerequisites when assigning work.
The input revision must match the accepted source task. Peer messages are
worker actions. In **Activity**, retrieval means the recipient fetched the note from its inbox. Acknowledgment is distinct from completing a task. Use `AgentTeamNote.category` for the eight known types and preserve `kind` for future types. A broadcast has one note per recipient, each with its own delivery and acknowledgment. Match `senderRunId` and `recipientRunId` to the exact attempts when displaying historical labels.

When accepting an assignment, use `artifactKeys` from the latest attempt only. The server pins each key in `artifactVersions`. Resolve an accepted finding against its exact key and version in `board.artifacts`, even if the workspace has newer versions. Use the authenticated Media Library for referenced files. For truncated results, open the original child run, never the latest run of a reused worker.

## Pinning chats and reading earlier messages

In **Chats**, touch and hold a row or swipe from the leading edge and choose **Pin chat**. Pinned chats appear once, newest pin first. Tap the **Pinned** heading to collapse or expand it. Search and **Select Chats** include collapsed pins. Choose **Unpin chat** to return the chat to its place by activity. Pinning is private. It leaves Home’s **Continue** order, unread status, Fresh, model input and recall settings unchanged.

**Edit → Select Chats → Delete** removes only the selected chats that match the current search. Confirming permanently deletes them across devices and closes their delegated work. When using `deleteConversation(chatId:isCurrent:)` in a batch, capture the account at confirmation and use the closure to recheck it. Process one chat at a time. On an uncertain response, stop and refresh the list before offering another confirmation. Earlier successful deletions remain in effect.

When two chats have the same title, Chats, conversation headings and source previews show a local number. Search for `Launch` to find all matching chats or `Launch (2)` to find the numbered one. Numbers follow creation order, with the ID as a tie breaker. Removing a match can change the remaining numbers. Always use the conversation ID for navigation.

Choose **Show earlier messages** or **Show newer messages** to move through history. **Jump to latest** returns to the live end. You can draft a reply while browsing history. Return to the latest messages before sending it. When an answer cites another chat, tap **From …** to preview the saved turn. **Open chat** centers on that turn. Return to the preview and choose **Back to answer** to resume the draft. Neither previewing a source nor reading a historical window acknowledges the latest unread messages. A missing or inaccessible source shows **Source unavailable**. If GAIA picked the wrong conversation, clarify the title, date or decision in the next message.

### SDK contract

Use the optional capabilities on the current chat. A missing `pinRevision` on a full list or an event with a `messagePagingSupported` flag hides the action. Preserve the previous state for partial events that omit both. With an advertised revision, `pinnedAt == nil` indicates an unpinned chat.

After a pin request, verify the session and apply `currentChat.mergingPinReceipt(saved)` to the latest local summary. This updates just the pin and only for the same owner and chat while pinning is still enabled. It preserves concurrent changes such as switching to Fresh. On conflict or uncertain delivery, fetch the current version before asking the user to retry.

```swift
if let revision = chat.pinRevision, !chat.isPinned {
    let saved = try await gaia.conversations.setPin(chatId: chat.id, pinned: true, pinRevision: revision)
    print(saved.isPinned)
}
if chat.messagePagingSupported == true {
    var window = MessagePageWindow()
    let page = try await gaia.conversations.fetchMessagePage(chatId: chat.id, includeIntermediate: true)
    try window.apply(page, for: .latest)
    if let cursor = window.olderCursor {
        let anchor = MessagePageAnchor.before(cursor)
        let older = try await gaia.conversations.fetchMessagePage(
            chatId: chat.id, anchor: anchor, includeIntermediate: true)
        try window.apply(older, for: anchor)
    }
}
```

The SDK default is 50 messages per request with a maximum of 100. The app keeps three pages per open view. It loads text before images and reconciles active Runs separately. Keep the same visibility options on adjacent requests. Use `.after(cursor)` to move forward and `.around(messageID)` for a stable saved message. On HTTP 409, replace the window around a retained message ID. Use `fetchMessages` for older servers. A failure on the paged endpoint alone does not establish that the deployment is old. The app checks chat detail for absent support after a 404 or 405. Authorization failures and service errors never switch to an unbounded read.

For an answer’s `conversationSources`, request the referenced chat with `.source(messageId:sourceConversationId:answerMessageId:)`. Supply the referenced message ID, the conversation containing the answer and the answer’s saved message ID. The server rechecks access on each open. Keep these internal references separate from `webSources`, copied text and shared links. Do not send a read receipt for a source preview. Use `ConversationSource.displayDate(for:)` when presenting a citation or preview timestamp. It returns `nil` for an absent or invalid timestamp and for the Unix epoch placeholder from older servers. Omit the date in those cases.

### Simulator checks for conversation history

Run `swift test --filter ConversationPagingTests` to verify transport errors, ordered paging and eviction through 100,000 synthetic messages. This measures SDK work only.

For the native UI test, run `python3 scripts/continuity-fixture.py` and put its printed loopback port in `GAIA_CONTINUITY_UI_PORT` in the UI test environment. From a shell with `PORT` and `SIMULATOR_ID` set, run the following command.

```sh
TEST_RUNNER_GAIA_CONTINUITY_UI_PORT="$PORT" xcodebuild test \
  -project gaia-ios.xcodeproj -scheme gaia-ios -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO \
  -only-testing:GaiaUITests/GaiaUITests/testContinuityAcrossChats
```

The fixture stores everything in memory, uses a placeholder token and needs no account. Inspect the screenshot attachments, check that the server logged no unexpected receipts, then stop the fixture. The separate `testContinuitySharedSandbox` requires a disposable local relay and seeded chats **iOS testing** and **Atlas release journal**. It changes pins on **iOS testing**. Supply `GAIA_CONTINUITY_SANDBOX_PORT`, `GAIA_CONTINUITY_CHAT` and `GAIA_CONTINUITY_MESSAGE` for the relay port, journal UUID and target message UUID. Keep real credentials on the relay.

For `testPinnedDeletionRequiresConfirmation`, start a separate instance of `scripts/continuity-fixture.py` and supply its loopback port as `GAIA_CONTINUITY_DELETE_FIXTURE_PORT`. The test cancels once, then confirms deletion of the in-memory Android release chat. Never point this test at a real account.

For handoff checks against a disposable account, set `GAIA_HANDOFF_PORT` to the loopback relay port and select one test at a time. Keep writes disabled except for the named pin change.

| UI test | Additional environment variables | What it checks |
| --- | --- | --- |
| `testHandoffRevokedSourceAfterBackground` | `GAIA_HANDOFF_REVOKE=1` | Run the loopback fixture with `--revoke-after-open`. Returning to the app after revocation must close the original chat and remove its preview. |
| `testHandoffAnchor` | `GAIA_HANDOFF_CHAT`, `GAIA_HANDOFF_MESSAGE` | Opens the supplied message in the middle of the transcript on two launches. |
| `testHandoffSourceAndReturn` | `GAIA_HANDOFF_ANSWER_CHAT`, `GAIA_HANDOFF_SOURCE`, optional zero-based `GAIA_HANDOFF_INDEX` | Follows an answer in the latest window to the expected source message ID, checks visibility, then returns. |
| `testHandoffUnpin` or `testHandoffPin` | `GAIA_HANDOFF_UNPIN` or `GAIA_HANDOFF_PIN` | Changes only the chosen test conversation and confirms a single row with the inverse action after relaunch. |

For an iOS-originated handoff, run the following simulator tests individually with a disposable relay. The creation check makes **one new conversation and one billable model request**. Do not run it on a personal account. The remaining checks are read-only.

- Set `GAIA_HANDOFF_CREATE_PORT` and `GAIA_HANDOFF_MODEL` for `GaiaTests/ConversationHandoffTests/testCreatePinnedDecision`. The Swift SDK creates a regular Launch chat, pins it, sends a synthetic decision and verifies the completed run, messages and pin revision.
- Set `GAIA_HANDOFF_READ_PORT` and `GAIA_HANDOFF_TRANSCRIPTS` to the port and comma-separated conversation IDs for `GaiaTests/ConversationHandoffTests/testBoundedTranscriptReads`. Use stable, contiguous transcripts. One warm-up and eleven measured latest-page reads per conversation include transport and decoding.
- Set `GAIA_HANDOFF_PORT`, `GAIA_HANDOFF_CHAT` and `GAIA_HANDOFF_EXPECT_PIN` (`1` for pinned, `0` for recent) for `testHandoffRestoredPinAndDecision`. It checks the pin action and reopens the synthetic iOS decision after relaunch. Keep read receipts disabled on the relay if other clients depend on their unread state.
- Optionally set `GAIA_HANDOFF_DRAFT=1` when running `testHandoffSourceAndReturn`. It enters an unsent draft before opening the source and checks for the same text after returning.

## Interactive answers

The standard GAIA backend offers interactive answers by default. Administrators can disable them by setting `tools.capabilities.interactiveAnswers.enabled` to `false` in the YAML configuration for the API and all Runs workers.

In the Apple app, **Settings → Tools → Interactive answers** defaults to **Off**. The app checks the authenticated tool catalog for provider `gaia-framework`, tool `interactiveAnswers` and function `present_ui`. It offers this function in personal text chat only when the selected model supports tools and the user opts in. A one-reply selection clears on the run receipt. An unsuccessful send before the receipt leaves the draft and selection available.

The app implements GAIA's A2UI component catalog directly in SwiftUI. It renders bounded version 1 and 2 documents from completed assistant tool results in the live stream and history. It uses local controls, Swift Charts and a small arithmetic parser. The app rejects redactions, collapsed data, unsupported fields, invalid parents, unknown components and incomplete calls. It never executes model-authored code, URLs or arbitrary protocol actions. Version 2 supports up to 48 nodes, six levels, 16 items per node, 130 items total and 24 KiB per document. Adjacent independent calls can share a card when their titles match and their identifiers are disjoint. Each message stops at four completed calls, 64 nodes or sections, 160 items or 32 KiB, whichever comes first. The next reply receives a fresh budget.

For a signed-in owner, `gaia.conversations.getInteractiveState(conversation:message:invocation:)` loads the saved revision and values. Editors use `putInteractiveState(conversation:message:invocation:state:)` with that revision and the complete validated selection map. Only send canonical slider numbers, checkbox booleans, checklist bit strings and zero-based option indexes, all encoded as strings. An empty map resets the selections. A conflict returns HTTP 409. **Load latest** discards stale selections and reads the current revision. Compatible controls can carry forward when a replacement names the previous answer. Text and dates never enter the state map.

Account panels require a tap before reading owned tasks, pending approvals, devices, workflows or media. Search stays local. Library playback and approval decisions use the existing GAIA screens. The optional reminder review creates a single fixed message only after the user reviews the details, chooses a future time and presses **Save reminder**.

### Simulator checks

Run `GaiaTests/InteractiveAnswerTests` for offline schema, arithmetic, history, budgets, tool selection and conflict tests. The optional live tests use a disposable relay bound to loopback. Keep credentials on the relay. The simulator receives a placeholder bearer value. When running xcodebuild from the shell, prefix the following test environment names with `TEST_RUNNER_`.

- `GAIA_ANSWER_SEND_PORT` and `GAIA_ANSWER_MODEL` enable the opt-in planner test. This creates a synthetic conversation and a real model run through the Swift SDK.
- `GAIA_ANSWER_UI_PORT` and each corresponding chat UUID enable the UI cases. `GAIA_ANSWER_PLANNER` uses an editable lodging choice with four-night totals of 440 and 720 followed by a revision. `GAIA_ANSWER_TABS` uses a Star Catalog & Flashcards tab with Sirius and a quiz. `GAIA_ANSWER_DASHBOARD` includes task, pending approval, workflow, media and device panels. The UI fixture uses the production transcript rows, with an isolated draft and no send button.

## Editing image layers

Open a PNG, JPEG or WebP in **Media Library → Edit layers**. The app uses the image model catalog. If the original model supports layers, such as Nano Banana 3, it stays selected. Otherwise the app prefers design extraction. With Ideogram 4.6, leave the instructions blank for automatic extraction or name objects to separate. **Editable text** starts on. Ideogram 3 separates text only. Preparing layers can incur a charge. The original stays intact.

In chat, enable the `layerize_image` tool and ask a tool-capable model to separate a saved image into layers. **Open layers** retrieves the prepared document without starting another generation. Local edits are scoped to the server, account, image and prepared document on that device.

In the full-screen editor, tap a layer or pick it from the list. Drag to move it, enter precise offsets, or use the arrow keys while the canvas is focused. Hold Shift to move ten units at a time. Choose **Link layers** and select another object to move both together. Text and color controls appear only where the document supports them. Switch between **Layers** and **Original** to compare without leaving the editor.

**Save** keeps edits on this device. **Export** shares an edited SVG or a flattened PNG. The selection outline only appears while editing.

In GaiaSDK, inspect `capabilities.layerization` on image generation models. Pass `.design(model:prompt:editableText:)` for `design` or `.text(model:)` for `text` to `createLayerDocument(sourceMediaId:request:)`. Use `.prepared(layerDocumentId:)` with a completed chat result from `ImageResultProjection.layerDocumentId(_:)`. The original `createLayerDocument(sourceMediaId:)` method remains available for a matching source model with `supportsLayerEditor`. Treat returned SVG as untrusted content.

## Creating music

Open **Media Library → Create music** (under **Add media** when space is limited). The option appears when the signed-in server lists a music model through `GET /api/v1/music/models`. An empty catalog or an older server without that route leaves music creation hidden. The existing `GET /api/v1/models` catalog stays unchanged. Choose an output format, describe the style and instrumentation, and add lyrics, time marks or a target length in the prompt. Tap **Generate** and follow progress in the library. **Stop waiting** stops local progress tracking. Generation may still complete.

For Lyria 4, choose one instrumental MP3 or WAV from the library or tap **Upload instrumental** to save one. The app checks the catalog's file size and known duration limits. Tell the model whether to borrow the style or rearrange the clip. Vocals, humming and speech are unsuitable as references. To revise a generated song, open its details and tap **Edit music** when available. Edits can include vocals and save a new track. A song's saved audio can outlast its editing session.

In chat, enable `generate_music` and ask a tool-capable model to create a track. Completed tool results play inline. Tap **View in Media Library** to open the song, edit it when supported or download the audio. To use a track as a style reference, attach one full instrumental MP3 or WAV without a listening range. **Attach audio file** appears only for models with audio input. A separate music generator does not give a chat model the ability to listen to attachments.

```swift
let models = try await gaia.media.musicModels()
if let model = models.first, let format = model.capabilities.formats.first {
    let request = MusicGenerationRequest(
        model: model.id,
        prompt: "A 60-second instrumental jazz waltz with piano and brushed drums.",
        format: format
    )
    let result = try await gaia.media.generateLibraryMusic(request)
    if let song = result.media.first, model.canEdit(song) {
        let edit = MusicGenerationRequest(
            model: model.id,
            prompt: "Replace the piano with guitar from 0:10 through 0:25.",
            format: format,
            source: .edit(mediaId: song.id)
        )
        // Submit the edit only after the user confirms the new generation.
    }
}
```

For a reference, check `model.acceptsReference(item)` and pass `source: .reference(mediaId: item.id)`. The SDK sends a single GAIA media ID. Provider session details stay on the server. Library delivery can finish after a disconnect. Check the library and notifications before repeating any request with an uncertain outcome. Use `gaia.media.getMedia(id:)` for fresh playback access.

## Sending audio and video

In either composer, use **+ → Attach audio file**, **Attach MP4**, or **Record audio**. Recording starts when microphone access is available. Tap **Stop recording** to listen before choosing **Attach recording**. Cancel discards the recording. Attachments upload when you send. An interrupted upload can be resumed by sending the draft again.

When the catalog provides `uploadPartBytes`, use the corresponding `maxAudioUploadBytes` or `maxVideoUploadBytes` as the per-file limit. Create a `PreparedMediaUpload(file:mimeType:maximumBytes:)` off the main actor while the picker grants access. The SDK stages a private copy, hashes each part with SHA-256 and uploads only missing parts. Pass the advertised part size unchanged. The SDK accepts up to 128 parts of at most 8 MiB each.

For local playback, call `try staged.makePlaybackCopy()` off the main actor. Each call returns a separate temporary file URL with an extension based on the MIME type. Remove the file with `FileManager.default.removeItem(at:)` when the player releases it, including after cancellation or failure. Releasing the last reference to `staged` removes the upload snapshot.

```swift
let receipt = try await gaia.media.uploadMedia(staged, partBytes: partBytes) { progress in
    // Update the UI during preparation, transfer and finalization.
}
let item = RunContentItem(type: receipt.type.rawValue, mediaId: receipt.id)
```

Keep each successful media ID when retrying a batch. Signed playback URLs can expire. To interrupt a transfer, cancel the surrounding Swift task. Retry with the same account, deployment, filename, MIME type, bytes and part size. The server can reuse confirmed parts while the upload remains available, even after relaunch and reselection.

For signed-in clients, pass a `captureSession` closure to `GaiaClient`. Have it record the current account and deployment and return a check that throws if either changes. Each resumable upload runs the same check after every credential lookup and response, stopping the transfer if a different account signs in.

For older catalogs with only `maxVideoUploadBytes`, use `PreparedVideoUpload` and `gaia.media.uploadVideo(_:)` for MP4. Smaller attachments can use inline data URLs.

The recorder respects `maxAudioRecordingSeconds`. The app checks known durations against `maxAudioDurationSeconds` per file and, on models with `audioSegmentSeconds`, across all new audio. The server verifies decoded audio size.

For one new recording on models with `audioSegmentSeconds`, use **Audio review → Time range** to set `CreateRunRequest.audioUnderstanding`. Enter a start of zero or later and a later end within the recording, up to 28,800 seconds. The complete file still uploads. GAIA automatically splits longer audio into segments. Reviewing more segments can cost more.

**Chat settings → Model → Fast mode** appears when `supportsFastMode` is true. Faster responses cost more. The app only includes `fastMode: true` when the user opts in for the selected model. Fast mode resets on sign-out.

## Reviewing video

Open **Video review** or **Media review** above the message. With one new MP4, **Full video** requests samples across the timeline. It can use more tokens and miss brief events. **Time range** accepts decimal seconds within the clip from 0 through 86,400, with the end after the start. These options apply only to that message. A range guides analysis and leaves the uploaded file intact.

**GAIA** (`.client`) extracts frames and audio for the model. Choosing the provider (`.server`) sends it a temporary copy of each included video, including earlier clips. The sheet shows the advertised expiry when available. A choice persists for that model during your signed-in session. The app shows a processing picker only when the catalog offers both options.

The **Video processing** section in chat settings controls the same preference. When a provider advertises `maxHostedVideoBytes`, the app checks that limit separately for each new video. GAIA replaces oversized videos in history with a note so the conversation can continue. If one is too large, choose GAIA processing when available or pick a smaller file. The app does not silently switch modes.

Use `model.videoUnderstanding` to discover supported execution and review modes. Set `CreateRunRequest.videoUnderstanding` in the initializer to pin the processing mode shown to the user, even when it matches the default. This applies to both new videos and included video history. On follow-ups, preserve an explicit processing choice even when the loaded messages contain no video. The server may include earlier messages. Omit these options for models without video processing and for new conversations without videos. Keep these options on the run and the GAIA media identifier on the message.

## Use it

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/gaia-framework/gaia-ios.git`, and add the **GaiaSDK** product to your target. Choose **Exact Version** and enter `0.23.0` for the features in GAIA Apple 1.17.0. For local development, choose **Add Local** and select the checkout instead.

In a Swift package manifest, add the dependency below and include `.product(name: "GaiaSDK", package: "gaia-ios")` in the dependencies of the target that imports it.

```swift
.package(url: "https://github.com/gaia-framework/gaia-ios.git", exact: "0.23.0")
```

```swift
import Foundation
import GaiaSDK

func loadProjects(apiEndpoint: URL, accessToken: String) async throws -> [GaiaProject] {
    let gaia = GaiaClient(endpoint: apiEndpoint) { _ in accessToken }
    return try await gaia.projects.list()
}
```

Call `try await GaiaServer.discover("gaia.example")` and pass its `api` URL, including its path (for example, `https://gaia.example/api/v1`). The credential closure is called for each authenticated request. Applications own server selection, sign-in, token storage, refresh and sign-out. Create a client for each selected deployment. The GAIA app also supplies its account-generation check to reject in-flight responses after a sign-out or server switch. If injecting a custom URLSession, supply equivalent cookie, cache and redirect policies. By default the SDK uses an isolated session and declines redirects.

The typed clients cover Account Access, speech synthesis and transcription, chat, models, notifications, the media library, voice sessions, workspace integrations, personal MCP accounts and remote endpoints, runs, conversations, subagents, assistants, users, tasks, projects, computers, connected devices, realtime media, memories, prompts and tools. Use `runs.readEvents(runId:after:receive:)` to consume the same event stream as the app, resume from a sequence, or stop on approval. For other API routes use `requestJSON`, `requestVoid`, `request` or `openStream`. SwiftUI views, local Keychain storage, interactive browser returns, notification registration, desktop rendering and microphone access belong to the app. Developing the package requires no signing configuration. Run `swift test` on macOS, and run the app’s Xcode suite for changes used by the app.

## Backend contract coverage

Use the typed clients for common tasks. For example, `computers.list(cursor:limit:)` returns one page, `computers.inventory()` follows all pages, and `computers.createComputer(name:profile:)` returns the server-created Computer. `embeddings` supports vector search and creation, document uploads and downloads, project moves, retries, and knowledge imports.

For additional HTTP operations, `GaiaOperation` exposes the backend operation ID, HTTP method, and named path parameters. Pass the operation to the same client used for discovery and authentication. Supply any required body, headers, and query items described by your backend version. Use `perform` for buffered responses and `stream` for event streams and large downloads.

```swift
let links = try GaiaOperation.listDeviceConnections(deviceId: deviceID)
let (data, response) = try await gaia.perform(links)
```

For an API-key-only SDK client, use `GaiaClient(endpoint: apiURL, apiKey: key)`. Each generated operation declares which credentials it accepts. A client with a bearer-token provider keeps its signed-in user identity and requires a new sign-in when that token is missing on an authenticated request. Public OAuth token exchange and revocation expect form-encoded bodies. Redirect-only integration entry points open in a browser.

The generated catalog covers GAIA bearer-session operations in the user-facing API families and selected public client operations. Backend administration, code-review administration, device-worker credentials, and provider/browser callbacks have their own consumers. Interactive login and Account Access still use the hosted browser flow. Operation descriptors cover HTTP methods and paths. Typed response models and higher-level conveniences are provided separately by each Swift client.

To update or verify the catalog, run the backend’s `openapi:generate` script in `packages/backend-core`, then run the following from this repository with Python 3.9 or later. Review the generated diff before publishing a new SDK version.

```sh
python3 scripts/generate-sdk-operations.py /path/to/gaia-framework/packages/backend-core/build/openapi/openapi.json
python3 scripts/generate-sdk-operations.py --check /path/to/gaia-framework/packages/backend-core/build/openapi/openapi.json
swift test
bash scripts/test-swift-sdk-consumer.sh
```

## Desk

**Activity → Desk** and **Integrations → Desk** open the same account-bound reviews. Chat options and call details also have a Desk shortcut.

- **Mail → Ask GAIA** starts an editable request in a new regular chat. Pick a starter for drafting, summarizing, organizing, tracking a reply or managing briefings. Opening the chat sends no message. It can use memory even when the user normally starts Fresh. The original chat and its draft are left intact. Tool switches affect the device’s other chats too. They do not grant provider permissions.
- **Mail** separates pending reviews, unresolved operations, saved drafts and recent activity. Open a prepared email to check the account, To, Cc, Bcc, subject, body, thread and attachment. **Edit**, **Save as draft instead** and **Prepare to send** prepare a new review. **Discard** cancels a pending proposal. Approving a draft never sends it.
- **People** keeps private contacts, nicknames and connected address books. Pick a specific recipient to start a contextual draft. The system contact picker returns the chosen address without syncing contacts.
- **Files** keeps document creation, comparison, editing, cloud actions and downloads. A completed private report can start a separate draft with a verified attachment.

The server must expose `/integrations/desk`. Enable the desired Google or Microsoft permissions separately. Choose **Review access** if the account needs additional consent. Contact, draft, organization, file creation, editing and sending are independent capabilities. The client sends capability version 2 when these options are available. Older servers retain the original permissions payload.

Use a signed-in user session. Recreate account-specific clients after a server or account change.

```swift
let desk = gaia.desk
var request = DeskInput(kind: .document, provider: .local, title: "Release notes")
request.format = .docx
request.body = "Summarize the changes here."
let prepared = try await desk.prepare(request)
let current = try await desk.item(prepared.id)
// Present the entire current.input and current.details to the signed-in owner.
// Only in the handler of an explicit on-screen confirmation, invoke
// try await desk.decide(.approve, reviewed: current)
```

Reopen the item by ID to see the current outcome. The SDK checks the latest revision and payload before submission. A stale review requires another decision. If the provider outcome is unknown, check with the provider before retrying. Never replay a decision after a disconnect. Creating an email from a saved draft prepares a new action, leaving the provider draft intact.

Desk treats source text, recipient names and provider results as inert content. Do not put them into executable tool arguments or untrusted links. File export uses the system Files picker. Creating a new Word report differs from editing an arbitrary Word file. Review any Google Docs replacement carefully, including its effect on formatting. Unsupported file changes should be made in the provider’s own editor.

Use **Mail → Waiting for replies** to choose a message from Sent and confirm one recipient and deadline. The mailbox needs a read grant and must be an authorized source in Personal Insights with Follow-ups enabled. Checking for replies does not send email. The server rechecks grants and message versions. If the server cannot confirm the outcome, refresh the list before trying again.

**Mail → Scheduled briefings** uses the same Personal Insights and mailbox permissions. Each schedule requires a separate confirmation. Pick one account, a local time and time zone, weekdays or every day, and the last 12 or 24 hours. GAIA reports an unread Inbox count in private Insights. A partial count is a lower bound. Unknown counts stay unavailable. Removing a schedule stops those checks without changing any messages. At most five mailboxes can have schedules, one per mailbox.

For a controlled test, set `GAIA_DESK_BRIEFING_FIXTURE=1` alongside `GAIA_DESK_UI=1` and the loopback port. Supply a synthetic “Mailbox fixture” Google account with read permission, active Personal Insights, a mailbox source and the Follow-ups category. The test confirms the proposed schedule and removes it. Run `DeskLocalBackendTests/testBriefingRefusesAnUnauthorizedMailbox` with `GAIA_DESK_LOCAL=1`, `GAIA_DESK_NO_MAIL_ACCESS=1` and a disposable account with no authorized mailbox to verify that denial preserves existing schedules.

Selected contact addresses carry the contact ID, originating account and version in `recipientSources`. To, Cc and Bcc share a limit of 25 linked contacts. Each address can appear only once across those fields. Changing a contact invalidates the previous review. The account that supplied each connected contact must still allow reading contacts. Device picker addresses stay separate and do not grant access to the device address book.

After each address edit, use `history = input.retainSelectedSources(restoring: history)` to keep contact verification when moving an address between fields. Start with an empty `[DeskRecipientSource]` and discard it when switching accounts or threads, or closing the editor. Domain capitalization preserves verification. Changing the part before `@` clears it. Use `setReplyRecipient` when changing the reply thread. It keeps only the selected sender and any matching contact verification.

When revising a pending email in the same mailbox, use `input.retainSelectedSources(restoring: current.input.recipientSources ?? [])` after changing threads or re-entering an address. The server retains these links for recipients still on the message. A newly selected contact takes precedence.

To revise a pending proposal, obtain `current.revisionInput(at: Date(), mailKind: .send)` or `.draft`. Choose a permitted sending account when converting a private draft. Submit the edited input to `desk.prepare`, then show the returned revision and digest for a separate approval. Never reuse the earlier approval. Consult [voice review behavior](live-voice.md#reviewing-desk-proposals) for chat and call receipts.

For a message referenced by a reply, summary, organization review or follow-up, use `try await desk.messageLink(provider:account:messageID:)` with the original read-enabled account. The server resolves the message on request. The SDK checks the HTTPS host and message path, and the app checks the active session again before opening Gmail or Outlook. A missing link leaves the review available.

Use **Files → More file actions → Compare two files** with two saved personal documents or two single-tab Google Docs for a text comparison. Word export creates a new file. The Swift SDK bounds downloads to the reviewed size and verifies the SHA-256 digest before offering the file to the system picker. If the bytes differ, open the latest review and check the original document.

### Desk handoffs

On a server with the extended Desk contract, contacts can carry a primary address and up to nine additional addresses. Outlook permits three in total. `DeskEntry.selectingAddress(_:)` keeps the chosen address bound to the contact ID, source account and revision. Use **Link a private nickname** to reference one connected address. Nicknames, relationships and important dates stay in GAIA. Dates are calendar days in `YYYY-MM-DD` form. Edit a contact with several existing Google addresses in Google to preserve those fields.

In **People**, choose the specific address when several are available. In a reply, choose the original thread. Results with `canReply == false` or `mailState == .draft` cannot start a reply. Outlook replies permit a reviewed attachment and only the original recipient. The server checks these rules again on approval.

For a completed mailbox draft, `try await desk.checkDraft(saved)` compares the provider revision with the receipt. Both mail read and draft grants are required. The result (`unchanged`, `changed` or `unavailable`) describes the moment of that check. **Edit as a new draft** and **Prepare a separate email** use the previously reviewed text. Neither imports later edits nor overwrites the mailbox draft.

After approving a private report, use **Revise or save to a drive**. A private revision has a new ID and preserves the original. A cloud copy must match the original title, text, format and file evidence. In OneDrive, browse the root or enter a path such as `/Reports/Plan.docx`. The SDK verifies the source again before approving a connected copy.

```swift
// savedReport is a completed private document returned by Desk.
if let draft = savedReport.attachedDraft {
    let pendingDraft = try await desk.prepare(draft)
    // Show the entire draft, the attachment evidence and a separate approval.
    print(pendingDraft.status)
}
```

`attachedDraft` copies the suggested subject and body if supplied by a document preparation request, with no recipients or sending authority. Saving this draft never sends it. Voice and chat can prepare content, while confirmation stays on screen.

To check a cross-device voice handoff, prepare a synthetic private document with suggested email text in a disposable account. Save only the document. Supply its exact title, subject and message to the simulator test runner as `GAIA_DESK_HANDOFF_TITLE`, `GAIA_DESK_HANDOFF_SUBJECT` and `GAIA_DESK_HANDOFF_BODY`. The opt-in `DeskUITests/testVoiceDocumentToPrivateEmailReview` opens it from **Files**, checks the separate draft and cancels the pending review. Use synthetic values because test reports can record them.

To also test revising a saved draft, save a single private draft with that subject, attachment and a synthetic recipient from a second client. Set `GAIA_DESK_PRIVATE_REVISION=1`. The simulator verifies its recipient and attachment, adds a line in a new private copy and uses **Keep in GAIA**. A repeated test needs a new unique subject.

Set `GAIA_DESK_CONTROLLED_CONTACTS=1` for the local backend test with synthetic address books named `sample-google` and `sample-microsoft`. Each should return an address with a version for the query “Reviewer”. The test checks that each selected address and its evidence stay together through preparation of a private draft, then cancels it. For the simulator test with this flag, configure the synthetic Google mailbox as `owner@controlled.example` with a single contact at `reviewer@controlled.example`. The test opens a private draft from **People** without submitting it. The intent-change test also needs the synthetic mailbox to grant drafting and sending. It prepares a send, switches to a draft, then discards it without delivery.

With the controlled contacts flag enabled, the briefing and follow-up tests also use that synthetic Google mailbox and recipient. The nickname test selects the connected address, verifies the visible source details and cancels the private review.

For the opt-in simulator checks, set `GAIA_DESK_UI=1` and `GAIA_ACTIVITY_UI_PORT` to the port of an isolated local test relay, then run `GaiaUITests/DeskUITests`. These checks create private test contacts, drafts and documents. Use only a disposable account. Keep the session credential in the relay. The fixture uses the existing simulator-only Activity entry point. Set `GAIA_DESK_LOCAL=1` and the same port for `swift test --filter DeskLocalBackendTests` to verify comparisons, stale contact and document versions, and private attachments against a disposable backend. The separate `GAIA_DESK_FOLLOW_UP_FIXTURE=1` test expects a synthetic read-enabled Google mailbox named “Mailbox fixture” with a single message to `recipient@example.test`. It creates and then removes the synthetic follow-up.

## Run inspection and client measurements

On a server offering conversation inspection, choose **Conversation options → Inspect conversation** in a saved chat. **This page** summarizes the visible page of up to 100 turns, newest first. Select a turn to inspect that run. **Older** requests the next page using its opaque cursor. **Newer** returns to the preceding page. The app updates the page and its totals together after a successful load.

Page costs and token counts already include owned child runs once. **Included child usage** shows the child portion. Tool requests may have been declined. Model switches count consecutive turns with known, different root models. A partial page can omit records.

**First measured context** shows the first retained input token measurement for the turn’s root run. It excludes later tool totals and child runs. If older measurements have expired, this value may come from a later attempt. **History messages** counts messages retained at admission, so the two fields can describe different points in the run.

Open **Versions** in a run to compare the recorded revisions of instructions, tools, settings, agent and release when available. These labels do not contain the original instructions.

The app checks the signed-in server’s `GET /runs/experience/config` once per session. When `inspectionEnabled` is true, **Inspect run** opens a snapshot on demand. On iPhone, scroll from the summary through the timeline and expand the sections you need. Wider windows put the summary and child runs beside the timeline. Use **Refresh** for newer data. For failed and cancelled runs without replies, open the chart beside the triggering message with run statuses enabled. Older deployments without discovery continue to support ordinary chat.

```swift
let settings = try await gaia.runs.getExperienceConfiguration()
if settings.conversationInspectionEnabled && settings.inspectionEnabled {
    let page = try await gaia.runs.getConversationInspection(conversationID)
    if let cursor = page.nextBefore {
        let older = try await gaia.runs.getConversationInspection(conversationID, before: cursor)
        print(older.turns.count)
    }
}

if settings.inspectionEnabled {
    let run = try await gaia.runs.getRunInspection(runID)
    if let tokens = run.usage.outputTokens {
        print(tokens)
    }
}
```

The snapshot distinguishes missing counts from zero, direct usage from whole-task totals and estimated from reported costs. Approval wait counts overlapping recorded intervals once. It is omitted if timestamps are incomplete or the timeline is limited. Parallel operation times can overlap. Subagents open their own snapshots. Use **Context and identifiers** to copy the run ID and available trace information for troubleshooting. Treat copied identifiers and log queries as private.

For servers that include team inspection, each turn can have a **Team turns** entry with its status, accepted tasks and attempt count. Select the entry to open the lead run. Older servers omit the optional `team` fields on both responses. Reading the plan, worker history and peer message bodies is unnecessary for inspection.

- In **Worker timeline**, bars show the elapsed interval from admission to completion. Peak concurrency includes queue time and human waits. Missing timestamps leave the interval undrawn.
- Expand a task to see prerequisites, attempts and **Review history**. The optional `reviews` array preserves task decisions before assignment and multiple decisions for the same attempt. The app shows them in chronological order with the actor and timestamp. If the history is absent, inspect the decision on each attempt. Each attempt links to the exact retained child run. Approval time covers completed waits. A pending approval is shown separately.
- **Usage by worker** groups direct usage by the plan’s worker number. Attempts without worker numbers are grouped by task key. The current role may have changed since assignment. Requested revisions are a subset. Use `run.tree?.usage` for the lead and all descendants once. Never add the lead, worker or revision rows to that total. Reported and estimated costs are in micro-units. A dash means unknown. Partial history, missing token reports and unpriced reservations limit comparisons.
- **Budget and allowances** shows consumption against configured reservation limits. **Peer messages** shows queue and retrieval times and the delay between them. Team inspection excludes peer message bodies. Evaluation exports retain aggregate team evidence only.

To replay the synthetic Framework team inspector integration case on an iOS simulator, place its four JSON responses in a private directory as `live-conversation.json`, `live-run.json`, `live-child.json` and `live-sample.json`. Use the two-task fixture with the capacity worker and revised costs task. Keep real account data out of the fixture. Run `python3 scripts/continuity-fixture.py --team-inspection /path/to/fixtures` and set `GAIA_TEAM_INSPECTION_PORT` to the printed port in the test environment. Run `GaiaUITests/GaiaUITests/testInspectTeamAttempt` and inspect its screenshot attachments. The test uses loopback HTTP, a placeholder token and the normal inspector navigation.

For the dependency case, use the same fixture layout with two accepted tasks A and B, role `rev` on B, B depending on A, unpriced reservations and B’s inspection as `live-child.json`. Set `GAIA_TEAM_DEPENDENCY_PORT` and run `GaiaUITests/GaiaUITests/testInspectTeamDependency`. Both cases expect a Gemini Flash child. Stop the fixture when finished.

When a terminal run has `feedbackEnabled`, call `submitRunFeedback(_:feedback:)` only after the user chooses a rating. Negative feedback supports predefined reasons. The app only updates the displayed rating after acknowledgment. **Export evaluation sample** calls `getEvaluationSample(_:)` and encodes the typed result as JSON. The server replaces custom tool names with aliases and excludes prompts, message content, tool arguments, tool results and identifiers. Review files before sharing them.

Client timing is independent of inspection. A missing configuration, a failed discovery or a zero `sampleRate` leaves reporting off. For sampled foreground runs, the app uses local uptime for intervals from run submission to first visible assistant activity, first text and the visible final response. It also measures approval arrival to display and reconnect start to recovered state.

An approval decision is timed until the first confirmed progress, completion or a different approval request. Repeated delivery of the same request keeps the timer running. Time spent deciding on the next request is excluded.

Native PCM voice playback measures first buffer admission to the completion callback for the first non-silent buffer. RTC lacks a matching enqueue timestamp and is omitted.

The app sends up to 24 stage and duration pairs with the platform `ios` to `POST /runs/experience`. It does not attach message content, identifiers or audio. Measurements are best effort. Batches stay in memory, drop on failure, and clear on session changes. SDK clients can call `reportExperience(_:)` under the same sampling policy.

When `coverageEnabled` and sampling are both active, the Apple app also groups counts by stage and outcome. A sampled measurement starts once. A hidden chat, replacement, interrupted playback or invalid interval can discard it. A valid timing that does not fit the 24-sample buffer is dropped. The server counts received timings. The buffer holds at most 21 stage and outcome combinations. A session change or transport failure can lose an unsent batch, so these counts describe observed coverage rather than every device event.

Use `reportExperience(_:coverage:)` only with this capability. Pass an empty array when a previous batch already reported the start of a measurement. A coverage-only batch may have zero samples. For older servers use `reportExperience(_:)` to omit the coverage field entirely.

Run `swift test --filter RunInspectionTests` for SDK coverage and `GaiaTests/RunInspectorTests` for timing, run anchoring, incomplete histories and sampling checks.

## Activity and delegated work

Open **More → Activity** on a server with delegation enabled. **Now** groups decisions and work in progress. **Monitoring** shows standing checks and **History** shows previous outcomes. Pull to refresh after reconnecting. A partial response identifies unavailable sources. Empty results from an unavailable source cannot establish completion.

Use the same signed-in client that owns the destination. API keys alone cannot read Activity. This example prepares a proposal for the owner to review.

```swift
let activity = gaia.activity
let access = try await activity.capabilities()
if access.permissions.contains(.track) {
    let preview = try await activity.propose(.init(
        objective: "Check the release notes",
        permission: .track,
        steps: ["Read the release notes", "Confirm the version"]
    ))
    // Present the objective, destination, permissions, expiry and steps before starting.
    print(preview.item.status)
}
```

Only send `activity.decide(.start, on: preview, requestID: UUID())` after an explicit start decision. Start and approval are separate. Check `assignment.commands` before each decision and `access.permitsApproval(step.kind)` before an approval. Refresh capabilities and assignment details after a conflict. After an interrupted save, check the latest record before continuing. Keep the request ID for that exact decision only. A verified reminder means the scheduler accepted the task. Check **Tasks** for delivery status.

When execution is enabled, **Freeze changes** stops new approvals account-wide. Prior dispatches can finish. Monitoring, evidence checks and stop controls remain available. The SDK sends the reviewed policy revision with `activity.setFrozen(true, policy: access)`. Show a separate confirmation before unfreezing.

On servers that permit **Allow one reminder**, a new Personal plan may end with exactly one private reminder. This mode uses `.selected` and requires `.authorize` instead of `.start`. Show the exact reminder, conditions and expiry before requesting authorization. After verification, the scheduler can accept this one reminder automatically. Pausing the plan or freezing changes revokes that grant. A resumed plan will need explicit review again.

**Activity controls** shows changes used in the current UTC day. Use `activity.setLimits(ownerDailyLimit:contextAllowed:policy:)` with a fresh capability snapshot. An explicit nil restores the server limit. Zero suspends new changes. Turning off selected context also turns off one-time handoffs for your account.

In Personal, `activity.appointments()` loads the next seven days from selected calendars on demand. Present the title and local time privately. Add only the returned label to the plan. The picker reports incomplete results if a calendar is unavailable. A moved appointment requires review.

For independent verification steps, prefix a line with `after none: ` or specify prerequisites with `after 1,2: `. Only read checks and private preparations support these prefixes. List each earlier prerequisite just once. A check that uses a merge result must include that merge in its explicit dependencies. For example, `after 1,6: published org/repo v1.2.3 @1` waits for both the merge in step 1 and the publication in step 6.

Under **Prepare privately**, use **Add a repository step** to request an exact version in a signed-in repository. When `access.resolverAvailable == true`, use `patch org/repo SHA packages/app @scope/sdk@1.2.3 lib@2.1.0` for workspace updates or omit the workspace for the root. Replace `SHA` with the full lowercase commit ID. The resolver supports up to six distinct packages in a supported npm, Yarn or pnpm project. Without that capability, request one root npm dependency. Preparation pins direct ranges to exact versions. Dependency lookups can disclose names and versions to the public npm registry. A prepared diff is private and never authorizes writing a branch.

### Briefings and planning across assignments

**More → Activity → Now** shows up to three updates for Personal or the selected project and assistant. The Activity picker uses `activity.destinations()` to load projects and assistants directly, even on servers without Insights. Choosing a destination grants no access to Insights. Opening the briefing leaves the shared checkpoint alone. **Mark reviewed** advances it through the time shown by the server. A decision can stay visible until you handle it. If any source was unavailable, refresh before marking the briefing reviewed.

**Assignment alerts & learning** is also available in Insights under **Proactive Intelligence**. Each destination has its own settings. Choose the inbox alone, add decisions and problems, or include completed assignments. Push delivery depends on Insights notification settings and quiet hours. For a project, select its source in Insights and enable it under **Project alerts**. Named assistants use their own inbox only. To hear updates in eligible personal calls, enable **Offer updates during voice calls** and **Spoken briefings** under **Goals, situations & learning**. GAIA asks before reading details. Outcome learning uses future work after you opt in. Forget individual outcomes in **Routines & outcomes**. Turning learning off clears the learned outcomes and suggestions while keeping saved routines.

Assignment pushes carry generic lock-screen text. An Activity tap is checked against a non-archived notification in the current signed-in inbox before the app marks it read or opens an assignment. GAIA ignores malformed Activity envelopes, conflicting notice or assignment identifiers, links to another server and expired handoffs. Switching deployment or account invalidates any pending tap. If the notification has dropped out of the most recent 100, open Activity directly. Opening an alert neither approves work nor marks the briefing reviewed.

**Plan next steps** accepts an objective and optional steps. Review any dependencies, edit the draft and select **Create proposal for review**. The proposal opens in the same assignment detail screen as a manually entered plan. **Replan** on eligible past or paused work shows historical evidence and removed steps. Check unresolved effects before continuing. A draft from a saved routine also needs fresh review and permission.

A refresh that changes the revision cancels an outstanding confirmation. If the server has already accepted a change from another device, the app reloads the latest state and asks you to review it. A stale confirmation never advances the next milestone. Before loading a replacement draft, copy any edits you want to keep. The app asks before discarding local edits.

Use **Ongoing objectives** to track up to 50 milestones. An objective may span several assignments with separate expiry times. Confirm each milestone after reviewing the outcome. Pausing or deleting the objective does not stop its assignments.

~~~swift
let activity = gaia.activity
let state = try await activity.continuity(in: .personal)
let briefing = state.briefing
// After the user chooses to plan, keep this destination and revision together.
let preview = try await activity.updateContinuity(
    .plan(.objective("Check release readiness", milestones: ["Check the build", "Review the notes"])),
    on: state
)
if let draft = preview.briefing.plan {
    // Present the draft, permission, explanation, preserved evidence and removed steps.
    print(draft.permission)
}
~~~

Ask before replacing an existing draft. After edits, send `activity.updateContinuity(.propose(planId: draft.id, title: title, steps: lines), on: preview)` and fetch `activity.detail(id)` using the returned `briefing.proposalId`. Start and approval remain separate. Re-read after a conflict or uncertain response. Do not retry the write automatically. Older servers can return 404 for this feature.

### Planning controls and versioned routines

When `state.briefing.planning` is available, **Planning controls** in **Activity → Now** lets the owner choose whether to suggest plans, reconsider blocked assignments and suggest routines in this destination. Read the current settings, edit the copy, then submit `.planning(options)` against the same snapshot. `maxReplans` is bounded by `0...options.limit`. Zero stops automatic reconsideration. A recommendation in **Plans to review** opens the assignment so the owner can inspect current evidence and use **Replan**. GAIA does not start work from a recommendation.

When creating a longer-term objective, offer the active `briefing.linkableGoals` returned for that destination. Pass the selected `insightGoalId` to `.objective(title:milestones:targetAt:insightGoalId:)`. The Activity objective keeps its own ID and milestones. Refresh if the linked goal changes before review. If planning is unavailable, keep the ordinary objective, plan, alert and routine flows.

Open **Routines & outcomes** to use a routine once or choose **Edit routine** to save defaults, rename it or disable future use. Each field comes from a specific step. Use the supplied parameter key rather than matching a display label. Inputs are single-line values up to 160 UTF-16 code units. Never store credentials. Clearing one required value leaves a manual checklist for review. A preview with inputs does not change defaults. For date fields, choose a local date and time or paste a timestamp including seconds and a UTC offset, such as `2028-02-29T15:00:00Z`. Use `ActivityBriefing.Routine.Parameter.date(from:)` to preview the exact instant. It rejects invalid calendar days and missing offsets. The preview shows the local time and zone. Check that the date falls before the assignment expires.

~~~swift
let reviewed = try await activity.continuity(in: .personal)
if reviewed.briefing.planning != nil,
   let routine = reviewed.briefing.routines.first(where: { $0.enabled == true }),
   let input = routine.parameters?.first(where: { $0.kind == "tag" }) {
    // After the owner selects this routine and supplies a release tag.
    let source = ActivityPlanSource.routine(id: routine.id, inputs: [input.key: "v1.2.3"])
    let preview = try await activity.updateContinuity(.plan(source), on: reviewed)
    // Display unresolved targets and check the steps before offering to propose.
    print(preview.briefing.plan?.explanation ?? [])
}
~~~

For `.editRoutine(id:version:title:defaults:enabled:)`, supply the reviewed routine version and the complete set of defaults. An empty dictionary clears them. **Previous versions** uses `.restoreRoutine(id:version:restoreVersion:)` with the current and selected historical versions. Both commands create a new version and invalidate a draft based on that routine. Existing assignments keep their own permissions and state. Refresh a stale snapshot and have the owner review it again. Older routine records without a version retain the original preview flow.

Expand a previous version to check its availability and saved defaults. A missing historical definition leaves the version title and restore command available, subject to server validation. **Recent assignments** shows up to five authorized uses from `routine.executions`, newest first. Open the assignment to inspect current progress, remaining changes and step evidence. A proposal counts as a use and still needs review. The total use count may exceed the visible history. Only completed, verified release operations and checks collapse their evidence. Pending or uncertain targets remain visible for review.

**Outcome history** requires outcome learning. The server separates verified results, owner confirmations, uncertainty, failures, corrections and reversals. These are counts of retained outcomes in the selected destination. When eligible, a conversation can look up existing work through the backend’s read-only `find_work` tool. The app filters explicit Activity tools in Fresh conversations and while the conversation policy is unknown. Default catalogs remain subject to server policy. In regular conversations, `use_routine` previews a routine and `propose_routine` requires separate approval to save a proposal with reviewed defaults. Saving a proposal never starts an assignment or grants permission to publish. Keep the generic spoken offer and acceptance checks in place.

### Activity verification

Run `swift test --filter ActivityContinuityTests` for scope, checkpoint and proposal checks. With a fresh disposable loopback owner, supply `GAIA_INSIGHTS_FIXTURE_API`, `GAIA_INSIGHTS_FIXTURE_TOKEN` and `GAIA_CONTINUITY_SAVE=1` for the mutating lifecycle test. It starts two manual assignments, confirms steps and exercises opt-in learning and settings recovery. For the simulator, use `GAIA_CONTINUITY_UI=1`, `GAIA_ACTIVITY_UI_PORT` and `GAIA_ACTIVITY_FIXTURE_TOKEN` with `ActivityContinuityUITests`. The tests save preferences, an objective and a routine and include screenshots. Use an isolated owner without outstanding drafts. With a disposable loopback relay accepting the simulator placeholder credential, omit the token and add `GAIA_CONTINUITY_CONFLICT_UI=1` to exercise a competing milestone update from a second session. The conflict test creates its own objective and checks that a stale confirmation leaves the next milestone pending. For the combined picker check, set `GAIA_CONTINUITY_SCOPES_UI=1` with a project named Atlas launch and a named assistant called Coordinator. This check can run with Insights unavailable.

With planning enabled on a disposable server, add `GAIA_CONTINUITY_PLANNING_UI=1` to exercise planning preferences and routine version restore. For `GAIA_CONTINUITY_GOAL_UI=1`, create a Personal Insights goal named *Spring launch*. For `GAIA_CONTINUITY_INPUTS_UI=1`, save a routine in *Atlas launch* from one completed `wait` assignment without a default timestamp. The test checks the manual fallback, a one-time date, the local date picker and the untouched default after discarding the preview. To exercise revision details and navigation, set `GAIA_CONTINUITY_HISTORY_UI=1` with *Changelog review* as the first *Atlas launch* routine. Its second version should have the saved default `2030-04-10T15:00:00Z` and a proposal from a one-time date within the assignment window. Clear the default in version three.

For read-only inspection, set `GAIA_CONTINUITY_REVIEW_TITLE` to an existing assignment in the current briefing. A relay allowing only reads can use the simulator placeholder token. Supply `GAIA_CONTINUITY_REVIEW_STEP` to check a visible step label or status, and `GAIA_CONTINUITY_REVIEW_REFERENCE` to expand the first verified release step and verify its GitHub receipt.

For a cross-client check, set `GAIA_CONTINUITY_SHARED_TITLE` to the title of a disposable objective and restored routine. The test expects the next milestone *Plan the next review* and version 3 of the routine. To complete a single waiting manual step from another client, use a loopback relay that accepts only that assignment’s confirmation and rejects all other writes. Supply `GAIA_CONTINUITY_FINISH_TITLE`, `GAIA_CONTINUITY_FINISH_STEP` and `GAIA_CONTINUITY_FINISH_UI=1` without a bearer override. Use `GAIA_CONTINUITY_FINISH_UI=review` to verify an already completed step without confirming it again.

The simulator test `LiveVoiceTests/testActivityBriefingVoiceInRegularAndFreshChats` is opt-in. Supply `GAIA_CONTINUITY_VOICE_PORT` for an isolated loopback relay. Its `/fixture` endpoint should follow the existing identity voice fixture format and add `expectedActivity`, a unique phrase found only in the private assignment title. Use a synthetic 24 kHz mono PCM16 question with no title in the question. Ask for the latest pending assignment through `get_briefing`, or use a distinctive keyword and `find_work` to retrieve a specific assignment. The keyword must not contain the expected marker. Supply distinct fresh and regular conversations and forward `/live` using only the disposable owner session. The test requires an audible reply and checks for the phrase only in the regular conversation. This test uses provider capacity and does not verify a physical microphone or speaker.

### Review a release

For a coordinated release, reference the result of an earlier step by its one-based position. Each reference must point to the same repository. For example, after a pinned merge in step 1, add these steps in order.

~~~text
tag org/repo v1.2.3 @1
draft-release org/repo v1.2.3 @1
dispatch org/repo 123 v1.2.3 @1
publish org/repo @3 v1.2.3 @1
published org/repo v1.2.3 @1
provenance org/repo @scope/sdk@1.2.3 latest @1
~~~

The tag, draft and workflow use the verified merge commit. Publication also requires the matching draft from step 3. To coordinate multiple repositories, add each repository’s own pinned merge and reference its step number. The **Use an earlier result** picker helps keep those references aligned. A publication workflow can deploy or publish packages. Review the selected workflow before authorizing it.

The provenance check sends the package coordinates to public npm and compares its distribution tag and provenance with the repository and commit. An explicit full lowercase commit SHA can replace a merge reference in a provenance, published release, build or branch check.

Set `DelegationDraft.changeLimit` to an integer from 0 through 16 to limit changes on a single assignment. Omit it to default to the planned action count. Zero allows checks only. A smaller cap pauses the plan before a change would exceed it. Review `assignment.changesUsed` alongside `assignment.changeLimit`. Owner daily limits still apply. The optional `capabilities.metrics` snapshot includes notification backlog, oldest wait, retries, duplicate changes prevented and assignment outcomes. Counts describe the signed-in account.

With **Ask before changes**, present the next repository action and its exact parameters. Call `access.permitsApproval(step.kind)` and require `assignment.commands.contains(.approve)` before the user approves that action. `releaseActions` lists supported repository writes. Draft pull requests use the separate `drafts` capability.

With **Authorize this release plan**, use `DelegationPermission.release` for a new explicit plan. Require `access.permitsRelease(proposal)` and `proposal.commands.contains(.authorize)`. Present every check and action in order, including repository, full IDs, versions, expiry, effects and complete proposed changes. After a distinct confirmation send `activity.decide(.authorize, on: proposal, requestID: UUID())`. This permits those exact changes once, as checks pass. A pause or freeze can require separate approval of remaining actions. A changed revision requires a new review.

The app supports release branches, applying a prior prepared diff on a new branch, draft PRs, pinned merges, publishing GitHub drafts, dispatch at a tag, and bounded workflow reruns when enabled. Tap **Plan a new branch** on a completed private patch to prefill a new plan in the same destination. Edit the proposed `gaia/` branch and review the pinned assignment ID, one-based step number and diff. This shortcut always asks before making changes. If draft PRs are available, opt in and enter the existing target branch. The second step requires its own approval after verification of the new branch. A missing or oversized proposed diff blocks authorization. Keep `step.verifiedPatch` for verified preparation and `step.proposedPatch` for the exact write under review. Copy or export only on request. The clipboard stays on this device and expires after two minutes.

While a repository change is running, the iOS detail screen briefly refreshes the server state using read-only requests. It shows any returned GitHub reference separately from the verification status. A returned reference alone does not prove that a change succeeded. If confirmation is lost, refresh the assignment before taking another action. Do not automatically send another approval.

Show daily read-only follow-up checks and feedback only when advertised by `assignment.commands`. The daily check expires with the assignment. Stopping follow-up checks leaves previous effects in place. Feedback records the owner’s assessment without triggering further actions. Offer **Acknowledge reminder** only when the server has verified delivery and included the acknowledgment command.

When context is enabled, open a plan to discuss its status in a new regular chat or create a one-use handoff code. Enter the code in Activity on another device signed in to the same account. Keep the first screen open until the handoff completes. Fresh chats and calls exclude persistent delegation.

In an eligible regular chat or voice call, `control_tracking` supports explicit requests to start, pause, resume or stop a read-only tracking assignment. The server checks the assignment ID, revision, scope and permission. It cannot approve changes. On the History tab, request older work with `activity.list(.history, after: page.nextCursor)` only when a cursor is present. Retain the opaque cursor for retries and prefer the latest revision when pages overlap.

On iOS, choose **GAIA** in the Share Sheet for a GitHub pull request or release link. Review the sanitized path in **GAIA Activity** and tap **Copy for one minute**. This replaces the device clipboard and disables cross-device clipboard transfer for the item. Open **Activity → +**, choose the destination, and use **Add a GitHub link → Paste → Preview check**. Only this preview sends the reference to the server. The extension has no account credentials. If the link expires, share it again.

For device builds, sign the `GaiaActivityShare` extension with your team and the app bundle ID plus `.activityshare`. The extension needs no shared Keychain access or App Group.

Run `swift test --filter ActivityTests` for contract checks. The live paths require an isolated test account and a disposable local service. The tests create and stop plans. Reminder cases create synthetic scheduled tasks and cancel them after verification. The optional discussion case sends a synthetic chat to the configured model. Supply inputs through a local test environment and keep credentials out of project files and logs.

| Test input | Purpose |
| --- | --- |
| `GAIA_ACTIVITY_FIXTURE_API`, `GAIA_ACTIVITY_FIXTURE_TOKEN` | An HTTP loopback API at `127.0.0.1` with an explicit port and `/api/v1` path, and the test owner's short-lived bearer token. |
| `GAIA_ACTIVITY_CONTEXT=1` | Include one-use selection, revocation and plan replacement. |
| `GAIA_ACTIVITY_REMINDER=1`, `GAIA_ACTIVITY_SELECTED=1` | Exercise individual reminder approval and conditional authorization respectively. |
| `GAIA_ACTIVITY_DISCUSSION_MODEL` | Run the single-reference discussion test with a supported model ID. |
| `GAIA_ACTIVITY_UI_PORT` | Debug simulator test target for the owner lifecycle. Supply the fixture token above. |
| `GAIA_ACTIVITY_SHARE_TEST=1` | Include the system Share Sheet test on a disposable simulator. This overwrites the simulator clipboard. |

## Proactive Intelligence

Open **More → Insights** for your private inbox, briefing and history. New updates appear here without starting a chat. Tap the current inbox to switch between Personal and permitted projects and assistants. Project and assistant detail pages can also open their own inboxes.

Open **Sources and delivery** in the inbox or **Settings → Proactive Intelligence**. Enable Insights and choose each source, project and assistant under **Sources and access**. Fresh chats and calls are excluded. **Save** applies changes across your devices. To stop checks and alerts while keeping your goals and choices, turn on **Pause checks and alerts** and save. Turning off Insights requires confirmation and deletes saved insights and goals.

Open **Goals, situations & learning** in an enabled inbox to track up to 12 goals. Each goal has 1–10 distinct milestones. Check off ordinary milestones yourself. Automatic checks require **Background investigations** and the **Dependency** topic. You can track up to 12 automatic milestones per inbox.

For automatic checks, enter one exact line per milestone, such as `pr owner/repo#123`, `release owner/repo v1.2.3`, `npm @scope/pkg@1.2.3` or `consumer owner/app @scope/pkg@1.2.3`. GitHub checks require selected sources. An npm check sends the package name and exact version to the public npm registry. Review that disclosure before saving.

Open a situation to see how a goal is progressing after you have read earlier updates. Review the current plan, investigation, linked evidence and change history where available. A verified link comes from corroborated evidence. Suggested links await your judgment. Tap a title to open the current update and check its evidence. **Link update** or **Review link** lets you specify what the update means, including whether it blocks the goal, supports it, or verifies a result. A changed link requires another evidence review before you confirm it again. Servers without item revisions offer the original **Confirm link** action. **Exclude** keeps an update out of this situation and retains the original insight. In **Manage links**, link another eligible update or restore one you excluded.

### Forecasts and feedback

See [Contextual planning and call recovery](contextual-planning.md#swift-sdk) for read-only Swift examples of time-limited recommendations, hypothetical schedules and saved-draft advice.

Open **Sources and delivery → Schedule conflicts** and turn on **Flag competing deadlines and conflicts**. In **Goals, situations & learning**, add or edit a goal and choose **Set a target date**. Drag milestones into work order. Choose an effort preset or enter 1–4,800 working minutes per milestone. Leave a duration empty to use the default. You can omit a target when a linked commitment has a confirmed deadline.

The situation shows the latest forecast, known facts, risks and linked evidence. GAIA works backward across up to six weeks using your working hours in your Insights time zone. Review calendar gaps, blocked dependencies and proposed date changes before relying on an estimate. The plan updates as commitments, meetings and progress change. Editing a goal does not reschedule a linked commitment. The private list refreshes when visible and supports pull-to-refresh.

Open **Insights → Goals, situations & learning → Working hours** to select one or more workdays, set individual times, copy one day’s hours to the other selected days or restore Monday through Friday, 9 AM to 5 PM. If the finish is earlier than the start, the shift continues overnight. Changes affect planning across inboxes. Editing only workdays keeps the saved time zone.

On servers that include `InsightContinuity.timeZone`, **Working hours → Time zone** lets you search by city or enter a supported IANA identifier. **Use device time zone** copies the current zone once. Check the clock preview and save to update the week and zone together. The zone applies across devices to planning, quiet hours and briefings. Travel does not change it automatically. **Finish by** uses the labeled Insights time zone and displays the corresponding device time when the zones differ.

The same picker is available in **More → Settings → Personalization → Proactive Intelligence → Schedule and quiet hours**. Use this path on older servers that only support changing `InsightPreferences.timeZone`. If iOS can’t use the saved zone, it asks you to choose another one before editing a target. It never substitutes the phone’s time zone for the saved one.

When `InsightContinuity.workSchedule` is present, pass `.settings(workSchedule:timeZone:)` and the current continuity snapshot to `updateContinuity(_:on:)`. Send `timeZone` only when changed and supported. Use `InsightTimeZone.resolve(_:)` to check for UTC, GMT or a supported named IANA zone. Raw offsets and abbreviations such as EST are rejected. Refresh the account preferences after a zone change so subsequent edits use their latest revision. A day uses ISO weekday numbering (Monday 1 to Sunday 7) and local 24-hour `HH:mm` strings. Supply one interval per enabled day. `InsightWorkday.problem(in:)` detects duplicates, invalid times, equal start and end, and overlaps including Sunday into Monday. Refresh before editing after a revision conflict. Older servers omit the schedule and iOS hides the editor.

Use `InsightGoalDraft(goal:)` to retain existing estimates when checking off a milestone. On a server with `page.supportsGoalPlanning`, set `targetAt` to a date and `steps[index].minutes` to the estimated effort. Setting either to `nil` clears that field when you save. Older servers receive the original payload with neither field. Present `situation.outlook` when available and use its `evidenceIds` only with verified or owner-confirmed links from the same snapshot.

Enable **Learn from feedback** and **Learn from alert outcomes** to see this inbox’s feedback review. It compares the latest 15 days with the previous 15. A small sample stays inconclusive. **Ratings and outcomes** separates useful, inaccurate, poorly timed and reported missed updates. Dismissals appear separately when behavior learning is enabled. An unrated item adds no usefulness rating. This review cannot identify every missed event or prove overall accuracy.

The switches in **Goals, situations & learning** apply across the account and save independently. Each inbox has its own goals and feedback.

- **Group related updates** brings current and held updates together. Open a linked insight to review the latest evidence.
- **Remember feedback** requires **Learn from feedback**. Review each signal and its expiry, forget one or reset this inbox.
- **Background investigations** requires **Allow investigations**. Findings appear beside the evidence. GAIA only reads the allowed sources. When available, set **Daily investigation limit** to 0–12 across the account. **None** sets it to zero. Changing this limit does not grant access or modify your daily alert budget.
- **Spoken briefings** requires **Offer updates during voice calls**. Choose **Brief** for up to three updates or **Detailed** for up to five. Each briefing requires your permission during the call.
- **Review behavior** shows periodic feedback summaries. Enable **Learn from feedback**, **Reflect on feedback**, **Adaptive Identity** and **Learned memory** first.

When `status.continuityEnabled == true` and the inbox is available, call `continuity(scope:)`. Pass the returned snapshot to `updateContinuity(_:on:)` for one explicit change. Use the returned revision for the next edit. After HTTP 409, reload the destination and have the owner review the latest version. On loss of access, clear private content. Older deployments omit this screen.

`InsightContinuity.situations` defaults to an empty list on older servers. A situation ID matches a goal in the same inbox. When `link.canRelate` and `link.itemRevision` are available, submit `.relate(id: situation.id, itemId: link.itemId, relation: .supports, itemRevision: revision)` using the reviewed item revision. Show `link.needsReview` separately from the `relationship` status. For exclusion, restoration and legacy confirmation, check `link.allows(_:)` before submitting `.situationLink(id: situation.id, itemId: link.itemId, decision: decision)`. Only expose `.settings(investigationLimit:)` when the snapshot includes a limit. A feedback suggestion with `question == true` is a clarification. Show its optional evidence and let the owner accept or dismiss it using the existing review command. Suggestions about delivery channels continue to open settings for the owner's explicit approval.

Personal alerts are optional. Eligible alerts appear under the bell. Push requires device permission. A daily briefing alert requires in-app alerts or push. Project alerts require a separate opt-in per granted project and use generic previews. Assistant updates stay in their own inbox. The scope picker uses `destinations(for:)` to request only granted destinations. Switching the view never grants permission.

### Priorities, alerts and planning

When `status.reliabilityEnabled == true` and preferences include `reliability`, open **Settings → Proactive Intelligence**. Edit the current preferences and use `save(_:comparedTo:)` to retain revision checks. Older deployments omit these options.

- **My priorities** accepts up to ten ordered phrases of 140 characters each. These influence ranking. **What counts as critical** separately selects the topics or sources that can qualify current, supported updates.
- **When GAIA can interrupt** can reserve part of the daily limit for urgent or critical items, skip their cooldown, allow important alerts while busy or allow critical alerts during quiet hours. Focus and the daily limit still apply. **Critical follow-ups** permits up to three retries separated by 5–120 minutes.
- **Schedule conflicts** sets estimated effort and travel time for planning. **Personal commitments** can authorize automatic tasks for newly learned, confirmed Personal deadlines. This requires **Learned memory**, **Tasks and Watchers**, **Commitments**, an eligible source chat and server action support. Review the prompt and save to authorize it. Turning it off leaves existing tasks intact.
- **Find repository dependencies** requires a selected GitHub source, the Dependency topic and both investigation switches. GAIA verifies an explicit public npm milestone first. Then it checks the default-branch root package manifest and up to eight declared workspaces per selected repository. A declaration alone cannot verify installation or compatibility.
- **Learn from alert outcomes** needs Learn from feedback. It retains topic and source feedback for up to 30 days, including requests for fewer alerts. The separate seven-day Remember feedback option remains available.
- **Learn from how I handle alerts** separately opts into remembering snoozes, dismissals, early resolutions and investigations for up to 30 days. Review, forget or reset these records under **Goals, situations & learning**. Explicit ratings take precedence.
- **Alert me when it’s time to start** requires deadline planning. GAIA estimates the last uninterrupted opening using permitted bookings, travel buffers and the estimated effort. It can hold routine alerts to preserve capacity. The deadline, owner protection, quiet hours and delivery limits stay unchanged. A missing `predictiveAlerts` or `learnBehavior` key hides that setting on older deployments.

An insight can include a priority, planning hint and delivery history. **Source checked** refers to the evidence. Provider acceptance does not prove device receipt. The app checks the signed-in owner, notification action, target and latest notification ID before calling `reportReceipt(notificationId:on:)`. It never infers receipt from loading the inbox.

**Acknowledge** stops follow-ups across devices without resolving the item. Before the first alert, **Stop alerts for this update** asks for confirmation before acknowledging. **Protect this deadline** gives an eligible deadline critical priority under the existing delivery rules. Use **Request a reminder** for a separately scheduled task.

Use `respond(_:on:)` for owner actions. Use `updateContinuity(.reviewSuggestion(id:accept:), on:)` with the current scope and revision for suggestions. Check `canAccept` first. Ranking and briefing rules can be accepted or undone for the current inbox. Channel advice opens delivery settings for a separate choice, or can be dismissed. Reload on conflict and let the owner review the new state before retrying.

### Delivery and permissions

Select accounts and devices individually under **Connected sources**. Connecting an account elsewhere grants no Insights access. **Preview only** keeps checking selected sources silently and hides the inbox, actions and alerts. The server can require this mode. **Pause alerts** keeps the inbox open and can last one hour, four hours or until midnight in your saved time zone. Select **Off** to resume. **Wait until I’m available** allows GAIA to defer interruptions during meetings, calls, busy periods on linked devices and just after you open an update. The daily alert limit ranges from zero to the server maximum.

**Reflect on feedback** requires both **Learn from feedback** and the **Adaptive Identity** source. When Adaptive Identity learning is also enabled, GAIA can prepare reflections for you to review. Save a copy of the current preferences using `save(_:comparedTo:)` so only changed fields are sent. If `supportsFocus` is true, set `focusUntil` to a UTC ISO instant or clear it with nil. Servers without these options omit the controls.

Use **Request a reminder** to review a time before starting an approval chat. On servers with `timedReminders`, choose an hour from now or a custom time. A confirmed deadline also offers the deadline itself, 15 minutes or an hour earlier, or 9 AM that day in your saved time zone. Only future times within one year and no later than the deadline are valid. Pass `reminderTiming` to the SDK preview and include `remindAt` only for a custom time. The preview creates no chat. **Create approval chat** starts a new regular conversation for approval.

Watcher requests and workflow drafts also use **Create approval chat**. A delegated checklist uses **Start Fresh chat**. Review the explanation and the parameters before confirming. To return to a pending approval or a running checklist later, choose **Open chat** under **Activity** on the insight.

**Ask about missing dates** lets GAIA ask which day you mean when you give a time for a commitment without a day. The question stays in the same chat or call, with no new chat or notification. Select **Learned memory** under **Sources and access** and **Commitments** under **Topics** first. Fresh chats and calls are excluded. This opt-in is independent of voice offers. The SDK omits `clarifyDates` when it is absent or null, and older servers show no control.

When the server provides a maximum, **Daily Insights model limit** sets a separate cap on model requests. Zero blocks Insights model work, including semantic searches. This cap does not affect regular chat. Older deployments omit `modelRequestCeiling` and hide this control. The SDK leaves `dailyModelLimit` out of a patch unless the owner changes it.

Choose **Discuss with GAIA** on an active insight to edit a message containing just the quoted summary and a question. Review the destination and model, select **Use a new regular chat**, then **Send**. The new chat uses the same project and assistant as the insight. It can use memory even if you normally start Fresh. Cancel leaves existing drafts alone and creates no chat.

The Swift SDK rechecks the account, destination and revision through `prepareDiscussion(on:scope:preferredModel:)`. Call `sendDiscussion(_:message:regularChatConfirmed:providerStreamingEnabled:)` only after explicit review. A failed request can leave a newly created chat without a message. Check Chats before trying again.

Use a signed-in owner's client. The generated Insights operations, including `GaiaOperation.listInsights` and `GaiaOperation.getInsight(id:)`, require a bearer session. An API key alone cannot access the inbox. The typed SDK sends a revision with item and preference changes, never retries a confirmation, and keeps the project and assistant IDs separate. Re-read current state after a conflict. The server rechecks access even for a previously visible item.

```swift
let insights = client.insights
let status = try await insights.status()
if status.available && !status.shadow {
    let page = try await insights.list(.inbox, scope: .personal)
    if let item = page.items.first {
        let detail = try await insights.detail(item.id)
        // Render the title, reason, confidence and cited evidence privately.
        // Offer a separate review step before calling confirm(_:on:).
        _ = detail
    }
}
```

Call `save(_:comparedTo:)` with an edited copy and its original settings to avoid overwriting unrelated preferences. A nil briefing time explicitly clears the schedule. The app uses server time for expiration and reloads after foregrounding. It never queues approvals offline.

Open **Personal · GAIA** to change the project and assistant. Servers advertising `reviewEnabled == true` also offer two views in that destination.

- **Since my last visit** groups up to 30 new or changed items by urgency, items to review and suggestions. Opening it leaves the checkpoint alone. After reading the evidence, choose **Mark updates reviewed** to acknowledge only the displayed batch. This leaves existing inbox entries and unread marks unchanged. A conflicting checkpoint causes a fresh read and requires a new decision.
- **Why was GAIA quiet?** explains which updates could interrupt you now and why others were held. A reason with count zero applies to the whole destination. Try a different limit, quiet hours, initiative or channels and choose **Preview changes**. This comparison leaves saved permissions and settings unchanged and sends no alerts. It remains available when checks are off or paused.

```swift
if status.reviewEnabled == true {
    let scope = InsightScope.personal
    let current = try await insights.quiet(scope: scope)
    let comparison = try await insights.quiet(scope: scope, preview: .init(dailyLimit: 0))
    // Compare current.eligible and comparison.preview?.eligible privately.
    if status.available && !status.shadow {
        let batch = try await insights.catchUp(scope: scope)
        // Show batch.items and batch.remaining. Only on explicit review call
        // try await insights.acknowledge(batch) with this exact page.
        _ = batch
    }
    _ = (current, comparison)
}
```

The detail screen exposes **Change history** when revision metadata is present. It shows the revision, reason and time without restoring old evidence. On the existing session socket the app requests an independent `insight` cursor. An `insight.changed` event invalidates the affected view. Replay refreshes from the server without showing another alert. The client also refreshes after reconnecting and periodically while visible. APNs links must match an active notification in the signed-in account's latest 100 entries before opening.

- **Review past commitments** in the inbox menu previews eligible items from the last 30 days for this destination. Use `previewHistory(revision:scope:)` with the settings revision. Start with nothing selected and pass only the owner's choices to `importHistory(_:selected:)` before the preview expires. Imported items stay in the inbox and do not trigger alerts.
- **Review before acting** shows the available actions for the current card. Display the exact preview, request explicit confirmation and render the returned summary. A reminder, Watcher or workflow request may return a conversation ID. **Open chat** leads to the run and any further approval it needs. A request receipt alone does not establish completion.
- **Semantic search for investigations** is a separate opt-in. A reviewed investigation requires conversation recall access. With semantic search enabled, the configured embedding provider may receive part of the search text. Enabling model-assisted ranking does not grant that permission.
- Use `diagnostics()` for the last sweep, pending work, model usage, interruptions and source checks. Map source IDs through the owner's source list. A failed check or pending retry cannot prove that a source had no updates. Servers without the diagnostics endpoint can still serve the inbox.

In eligible managed calls, an opted-in owner may hear a generic offer on wired headphones or the built-in receiver after a quiet interval. **Review Insights** opens the private inbox. Speakerphone, provider-direct calls and sessions without a verified binding use the inbox. Push registration is optional. See [APNs configuration](self-hosted-server.md#remote-notifications).

A spoken briefing begins with a fixed prompt. Wait until it finishes, then tap **Read aloud** or say “Read my briefing” or “Yes, go ahead.” A spoken answer requires a new caller turn in the same call, a following assistant turn and two quiet seconds. If the caller’s words are ambiguous, use the inbox. **Not now**, a route change, an interrupted prompt or an expired offer keeps details private. Fresh and named Assistant calls are excluded. The app never places a call to deliver an update.

Use `callOffer(conversationId:sessionId:spokenBriefings:)` to advertise playback support. A legacy 400 response can fall back to the original generic request. A contextual offer has a validated prompt and a single-use identifier bound to the call. Pass that offer to `answerBriefing(_:answer:)` within 60 seconds. Speak details only after explicit acceptance and renewed route, session and policy checks. Never retry an uncertain response.

The server can pause voice offers independently of alerts and push. An existing choice stays visible and can be turned off while paused. The SDK exposes `allowsVoice` and `allowsNotifications` for these deployment checks. Older servers can omit the individual switches. Owner consent, session eligibility and device permission still apply.

For SDK integration tests, start a fresh Framework `packages/backend-core/test/acceptance/insights/Insights.local.mts` fixture with `GAIA_INSIGHTS_FIXTURE_FILE` pointing at a private temporary file. Pass its `GAIA_INSIGHTS_FIXTURE_API` and `GAIA_INSIGHTS_FIXTURE_TOKEN` fields as environment variables to `swift test --filter Insights`. Use loopback and a disposable owner only. The test confirms a private draft, changes feedback, revokes and grants memory access, then imports one commitment. Restart the fixture before repeating. Remove the fixture file to stop the temporary backend.

To preserve the seed for other clients, use `swift test --filter InsightsLocalBackendTests/testReadOnlyInboxAgainstLocalBackend`. This checks the detail, evidence and history and verifies that an unrelated voice session receives no announcement.

For a disposable owner with a default workweek, `GAIA_INSIGHTS_HOURS_SAVE=1` enables `InsightsLocalBackendTests/testWorkingHoursOnDisposableOwner`. It saves an overnight shift and, where supported, a new account time zone. It checks the preferences and continuity endpoints agree, verifies stale revisions fail and restores the original settings. On a signed-in simulator, use `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_HORIZON_UI=1` for `GaiaPresentationReviewTests/testWorkingHoursEditor`. This checks cancellation. Also set `GAIA_INSIGHTS_HOURS_SAVE=1` to verify saving and restoring a changed workday. On a disposable UTC account with time zone editing enabled, add `GAIA_INSIGHTS_ZONE_SAVE=1` to check copying the device zone, canceling a draft, searching for Tokyo and restoring UTC after the save.

Set `GAIA_INSIGHTS_HORIZON_SAVE=1` for `InsightsLocalBackendTests/testGoalReplanningAndBriefingConsentOnDisposableOwner` with a disposable owner, a scheduled goal, linked evidence, outcome learning and voice offers enabled. The test changes the target and effort, restores the schedule, checks spoken consent and rejects an unrelated call. On a signed-in test simulator, `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_HORIZON_UI=1` enable `GaiaPresentationReviewTests/testInsightOutlookAndFeedback`. With an English voice installed, set `GAIA_INSIGHTS_PCM=1` for `InsightBriefingTests` to verify speech samples from a controlled offer. This simulator test does not verify a physical audio route.

Additional integration tests require a separate disposable account. `GAIA_INSIGHTS_CONTINUITY_SAVE=1` enables `testContinuityOnDisposableOwner`, which checks goal changes, stale revisions and grouped updates. `GAIA_INSIGHTS_BUDGET_SAVE=1` allows `testDailyModelLimitOnDisposableOwner` to set the daily model limit to zero. `GAIA_INSIGHTS_DISCUSSION_MODEL` opts `testExplicitRegularDiscussionOnDisposableOwner` into one synthetic message in a new regular chat using that model. This can use provider credits.

With an isolated owner that has an uncovered exact deadline, actions, scheduled tasks, personalized ranking and no active alert channels, set `GAIA_INSIGHTS_RELIABILITY_SAVE=1` and run `InsightsLocalBackendTests/testReliabilityOnDisposableOwner`. The test checks opt-ins, stale edits, protection, feedback and acknowledgment, restores the preferences and leaves the test insight acknowledged.

Use a fresh fixture with two Personal commitments and no prior feedback for `InsightsLocalBackendTests/testSuggestionsOnDisposableOwner`. Set `GAIA_INSIGHTS_SUGGESTIONS_SAVE=1` to exercise two independent ratings, accepting a suggestion, restoring ranking, dismissing the suggestion and clearing learning. To review the settings without saving on a simulator, set `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_RELIABILITY=1`, then run `GaiaPresentationReviewTests/testInsightReliabilityPreferencesRequireSave`.

On a disposable simulator with Goals, situations & learning enabled, set `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_CONTINUITY_UI=1`. Run `GaiaPresentationReviewTests/testGoalDraftRequiresExplicitRegistryConsent` to check milestone validation and cancel at the public registry warning without saving.

For a disposable Personal inbox with a goal and an available or suggested update, set `GAIA_INSIGHTS_SITUATIONS_SAVE=1` and run `InsightsLocalBackendTests/testSituationsOnDisposableOwner`. The test confirms, excludes and restores the link, checks revision conflicts and changes and restores the investigation limit. To inspect the same situation in the simulator, enable `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_SITUATIONS_UI=1`, then run `GaiaPresentationReviewTests/testSituationEvidenceReview`.

To test clarification, use a fresh disposable Personal inbox with four active commitments, personalization off and no active delivery channels. Set `GAIA_INSIGHTS_CLARIFY_SAVE=1` and run `InsightsLocalBackendTests/testClarificationOnDisposableOwner`. It records two useful and two incorrect outcomes, checks the evidence on the resulting question, accepts and reverses the change, checks that dismissal survives refresh without another suggestion, resets the signals and restores personalization.

To check reminder previews, set `GAIA_INSIGHTS_ALERTS_SAVE=1` for `InsightsLocalBackendTests/testAlertControlsOnDisposableOwner`. Seed a commitment learned from a regular conversation with an exact deadline tomorrow. The item needs a source message and the `create_reminder` action. Enable investigation, model access and scheduled tasks on the disposable server and account. A manually saved memory alone is ineligible for this action.

To check first-time setup, sign into a disposable account with Insights off and no source grants. Set `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_SETUP_UI=1` and run `GaiaPresentationReviewTests/testFirstInsightsSetupAsksForAccessBeforeSaving`. It captures the welcome screen and checks the Saved memory switch without saving the draft.

For a simulator check, sign into a disposable account with an enabled inbox and one current Personal card. Set `GAIA_UI_REVIEW=1` and `GAIA_INSIGHTS_UI=1` in the test environment. Run `GaiaPresentationReviewTests/testPrivateInsightsInSignedInApp` on iPhone and iPad. It captures inbox, evidence and settings screenshots. When a draft is available it requests a preview and cancels without confirming. Repeat with `GAIA_UI_LARGE_TEXT=1` and `GAIA_UI_LANDSCAPE=1`. Verify push and audio separately on a signed physical device.

Run `testInsightDeliveryAndPauseControls` to verify the settings shortcut, pause switch, canceling a disable request, source list and delivery controls on a disposable owner. For review support run `testInsightQuietPreview` and `testInsightCatchUp` from the same suite. The first compares limits without saving. The second opens the source evidence without acknowledging by default. Set `GAIA_INSIGHTS_HISTORY=1` with the fixture's three revisions to expand the history. To check real-time convergence, start `testInsightCatchUp` on a second simulator with `GAIA_INSIGHTS_WATCH_ACK=1`, then run it on the first with `GAIA_INSIGHTS_ACK=1`. The second simulator must reach the empty state before the periodic refresh.

## Adaptive Identity

Open **Settings → GAIA Identity** for the signed-in user's built-in identity. Open an Assistant's detail page and choose **View identity** for its separate journal. Overview shows current tendencies. Changes shows when tendencies were added or withdrawn. Journal supports search and filters for destination, kind, author and the dates an experience occurred. Open an entry to see its source evidence, review revisions, or pin, correct, retire or forget it. Sharing a named Assistant's lesson with built-in GAIA requires confirmation and preserves its destination.

Use `client.adaptiveIdentity` with `.builtIn` or `.assistant(id)` from a signed-in session. Read settings before changing a mode and submit the returned revision. A concurrent edit returns a conflict. Fetch the current state before deciding whether to repeat your change. The server supplies the effective capability and learning flags, enforces Fresh and project scope, and admits eligible voice evidence.

The Overview also shows the last recorded reflection in Personal or the selected project. Open **Voice and Fresh chats** for the server's route-specific support for profile context, journal tools and learning from final speech. Fresh excludes all three. The iPhone app uses the managed Live Voice route and the realtime gateway. Select **View or edit instructions** in a named Assistant's Overview to change its authored personality independently of learned tendencies.

Read `removalImpact(for:entryId:)` before forgetting one entry. Omit the entry ID to preview the entire journal. The preview counts entries, dependent records and shared lessons. A reset covers all destinations for that identity, regardless of the selected filter.

Overview reports the reflection worker’s last check-in and the age of its oldest pending experience when the server supplies them. A stale check-in means processing may be delayed. The journal remains available.

Removal previews show which current tendencies would be affected. A scrollable review lists the named tendencies and warns when the server capped the list. Cancelling leaves the journal unchanged. Related evidence opens its own entry. The source conversation opens at the exact caller message when available, including messages before the initially visible history window.

The owner can always select Off to withdraw consent, including when a deployment disables identity after consent was granted. Check `settings.allows(_:)` before offering Recall only or Recall and form new memories.

### Simulator acceptance

Run `swift test` for the Swift SDK contract and `python3 scripts/test-sdk-operation-scope.py` for the generated API boundary. The optional live tests require a **disposable** GAIA deployment. They edit a journal and make billable provider calls.

The native `SelfHostedSignInTests/testLocalBrowserRoundTrip` also exercises production OAuth server discovery and restoration on a disposable preview. The optional identity correction requires `GAIA_QA_IDENTITY_SEARCH`, `GAIA_QA_IDENTITY_ENTRY_ID`, and `GAIA_QA_IDENTITY_CORRECTION`. Use a disposable record. Set `GAIA_QA_APPROVED_ORIGIN` to the exact expected HTTPS website before supplying preview credentials. The read-only `testSignedInIdentityPreviews` checks the configured server on an already signed-in installation, opens the identity screens and cancels both deletion previews. Set its search term to match the current wording. The runner retains screenshots as XCTest attachments.

To exercise consent withdrawal after a deployment is disabled, set `GAIA_IDENTITY_DISABLED_UI_PORT` to a disposable loopback fixture with previously active consent and run `GaiaUITests/testWithdrawAdaptiveIdentityConsentWhileUnavailable`. The test turns identity off, relaunches the app and verifies that the change persisted.

For a repeatable native transport check, run `node scripts/identity-acceptance-relay.mjs` on the backend host. It accepts only the configured loopback backend, enumerated identity and project operations, and the two configured voice chats. Run `node --test scripts/test-identity-relay-routes.mjs` to check this boundary. Set the following environment variables first.

| Variable | Fixture value |
| --- | --- |
| `GAIA_FRAMEWORK_CHECKOUT` | Framework checkout with its Node dependencies installed |
| `GAIA_IDENTITY_FIXTURE_API` | Local API root, for example `http://127.0.0.1:3001/api/v1` |
| `GAIA_IDENTITY_FIXTURE_TOKEN_FILE` | Private file containing the disposable account’s access token, or fixture JSON with a `token` field |
| `GAIA_IDENTITY_FIXTURE_ASSISTANT` | Disposable named Assistant ID, in **Recall and form new memories** mode |
| `GAIA_IDENTITY_REGULAR_CHAT`, `GAIA_IDENTITY_FRESH_CHAT` | Two distinct chats of that Assistant, one regular and one Fresh |
| `GAIA_IDENTITY_VOICE_PCM` | A synthetic 24 kHz mono PCM16LE speech clip under 30 seconds, discussing a shared experience |
| `GAIA_IDENTITY_RELAY_PORT` | Optional fixed loopback port. The relay otherwise prints its allocated port. |
| `GAIA_IDENTITY_TIGHTEN_PROJECT` | Optional disposable Default project. The SDK test converts it to project-only and verifies the new revision. |

Enable conversation learning, identity reflection and both voice runtimes on the backend. Seed the named journal with a disposable entry mentioning “pauses” for the journal editing test. Keep the relay on loopback. Forward that port over SSH when the Simulator and backend are on different machines.

Set `GAIA_IDENTITY_VOICE_PORT` to the relay’s port in the Xcode test environment for `LiveVoiceTests/testAdaptiveIdentityVoiceInRegularAndFreshChats` and `RealtimeSocketLifecycleTests/testAdaptiveIdentityWithRealtimeGateway`. Set `GAIA_IDENTITY_UI_PORT` and optionally `GAIA_IDENTITY_UI_ASSISTANT` for `GaiaUITests/testAdaptiveIdentityJournalOnSimulator`. The voice tests send synthetic audio through GAIA’s managed WebSocket and realtime gateway respectively. They require a caller transcript and a reply. After reflection, verify that the regular journal has grounded entries for its conversation ID and the Fresh chat has none. A Simulator run does not exercise a physical microphone or speaker.

To verify explicit sharing, supply `GAIA_IDENTITY_UI_LESSON` with distinctive wording from an active named Assistant lesson and run `GaiaUITests/testShareNamedIdentityLessonWithGAIA`. It confirms the share in the Assistant’s journal and checks the copy in GAIA’s journal. The voice tests poll the journal for new regular-chat reflections and verify that Fresh produced no entries.

## Versions and publishing

| What ships | Authoritative version | How it is distributed |
| --- | --- | --- |
| Overall GAIA Apple release | GitVersion on the release or hotfix merge | GitHub Release tagged `apple-vX.Y.Z`, with the app/build and SDK versions in its notes |
| Apple app and widget | `Gaia/Configs/AppVersion.xcconfig` (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`) | Xcode archive and normal Apple distribution |
| GaiaSDK | `SDK_VERSION` | Plain Git SemVer tag, such as `0.8.0` or `0.8.0-rc.7`, resolved by Swift Package Manager |

Use a same-repository `release/X.Y.Z` or `hotfix/X.Y.Z` branch for an overall release. Use a **merge commit** into main so the workflow can verify the reviewed branch. Release branch pushes create an SDK release candidate when the package changes. The merge creates the overall GitHub Release and claims the stable SDK tag if due. A UI-only release can reuse the current SDK version. Edit the one-line `SDK_VERSION` file at the repository root. The manifest’s `swift-tools-version` selects the Swift toolchain, while the Git tag selects the version consumers install. Bump `SDK_VERSION` when package sources or the manifest change after a stable SDK tag. Feature PRs do not create releases. No workflow uploads the app to Apple.

SwiftPM reads the manifest from the tagged Git revision. Publish the SDK tag in the repository consumers use as their package URL. Reserve plain and v-prefixed SemVer tags for the SDK. Use the `apple-v` prefix for overall releases.

See [Apple’s package publishing guide](https://developer.apple.com/documentation/xcode/publishing-a-swift-package-with-xcode) and [Swift Package Index submissions](https://swiftpackageindex.com/add-a-package).
