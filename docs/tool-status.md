# Chat Runs and tool approvals

A chat submission creates a durable Run. [RunsService](../Gaia/Services/Chat/RunsService.swift) streams its events and reads recovery snapshots when the connection drops. The [chat view model](../Gaia/ViewModels/Chat/ChatViewModel.swift) reconciles those updates with conversation history. Account-wide conversation and notification changes arrive through the user-event stream managed by [AppSessionStore](../Gaia/ViewModels/App/AppSessionStore.swift).

## Run status and duration

**Settings → Chat → Show run status and duration** controls the supplementary timeline row for text Runs. Use the Run’s recorded timestamps for the duration. A missing timestamp leaves the duration unknown. Turning the row off keeps Stop, approval, and recovery controls available.

## Tool invocation status

The event `message.tool_invocation.updated` carries the tool’s stable invocation and content-item IDs. Merge updates into the original row. When replaying events or loading history, preserve terminal outcomes and match invocation IDs before using a content-item ID as a fallback.

| Wire status | Display |
| --- | --- |
| `started` | Started |
| `requires_approval` | Needs approval |
| `approved` | Approved |
| `executing`, `running` | Running |
| `completed`, `failed`, `cancelled` | Completed, Failed, Cancelled |
| `rejected`, `denied` | Rejected, Denied |
| `pending`, `queued` | Pending, Queued |
| Missing or unrecognized | Unknown |

An approval acknowledgment confirms the user’s decision. Execution and completion each require their own server update. After a lost response, fetch the current Run and pending approval before offering another decision. A recovery read must never resubmit a tool approval. When a Run ends with an open approval, the app shows **Approval no longer active**. Otherwise it preserves the last reported tool outcome, including after cancellation.

For MCP calls, review the endpoint, tool name, and requested arguments as described in [MCP servers](mcp-servers.md). A sign-out or server switch invalidates pending work for the previous session.
