# Contextual planning and call recovery

## Choose when work comes up

In new chat settings, **Memory** can follow your account default, start Fresh, or use memory. In a memory-enabled conversation, **Work updates → Only when I ask** keeps proactive work updates and spoken offers quiet. You can still ask about your work. **Follow my settings** restores your existing preferences. Neither option changes account-wide learning or delivery settings.

Fresh takes precedence. GAIA can reason about work details you share in the chat. Personal Activity, previous work and spoken briefings stay out of that conversation. Work updates are disabled even when Fresh comes from the account default. The picker appears on supporting servers. A change to the active chat’s policy ends the call. Start a new call to use the new setting.

## Find a next step or compare forecasts

In Insights, open **Goals, situations & learning** and choose **What can I get done?** Select a goal or leave **Any available work** selected. Give the available duration or a finish time within the next 24 hours. With Insights enabled, you can plan Personal goals you entered yourself even if you have no selected sources. Projects and assistants still require explicit access. The result shows the available uninterrupted time, effort, reason and limitations. Expand **How this was estimated** for the source. If no step fits, try another window.

Open an active goal with unfinished steps and choose **Explore a change** to try a different target, start time, busy interval, effort, dependency availability or priority. Choose dates within the next six weeks. Open either forecast to inspect the timing and assumptions. Compare the effect on other goals, then try another change or close the sheet. A preview never edits goals or your calendar. Refresh the saved plan if another device changes it.

The app uses the planning time zone when available. The service calculates both forecasts against one revision. It does not join separate free intervals into a single uninterrupted window.

## Review past outcomes

When Activity learning and advice are available, choose **Check past outcomes** on a routine or draft. For saved drafts, the app sends the draft’s `planId` alongside the current `steps`, including unsaved edits, and the briefing revision. This lets the server consult the right routine history. **Review evidence** opens the supporting assignments without discarding your draft. A recommendation may include a build check for the exact repository and commit in your draft. Expand the build name to review the full command and commit. **Add check to draft** only adds one valid, unique line to the editable draft. Review the order and use the existing proposal and approval steps to proceed. **Dismiss advice** records a separate revision-checked decision. Viewing, comparing and adding a draft line do not start work.

## Swift SDK

Use a signed-in owner client. Time windows and scenarios are read-only. For a draft, keep the state returned by `client.activity.continuity(in: scope)` when you opened it. Send the draft ID with the edited steps. A conflict means the owner must review the refreshed draft before applying edits. Never bind old edits to a newly fetched plan.

```swift
func reviewSchedule(client: GaiaClient, scope: InsightScope) async throws {
    let page = try await client.insights.continuity(scope: scope)
    if page.contextualPlanning == true {
        let next = try await client.insights.nextAction(on: page, availability: .minutes(20))
        if let step = next.recommendation {
            print(step.title, step.reason, step.estimatedMinutes)
        } else {
            print(next.status.rawValue, next.limitations)
        }
        if let goal = page.goals.first(where: { $0.isPlannable }) {
            let delay = InsightScenario.delayStart(Date().addingTimeInterval(3600))
            let change = try await client.insights.compare(delay, goalId: goal.id, on: page)
            print(change.assumption, change.proposed?.summary ?? "No forecast")
        }
    }
}

func reviewDraft(client: GaiaClient, state: ActivityContinuity, editedSteps: [String]? = nil) async throws {
    if state.briefing.learning, state.briefing.contextualAdvice == true, let plan = state.briefing.plan {
        let source = ActivityAdviceSource.draft(steps: editedSteps ?? plan.steps, planId: plan.id)
        if let advice = try await client.activity.advice(for: source, on: state) {
            print(advice.title, advice.examples.count)
        }
    }
}
```

## Interrupted calls

Speak normally to interrupt. You can ask GAIA to continue, clarify which part you meant, or change topics. If a command was in flight, check its saved outcome before asking again. Recovery does not resend speech, actions or approvals. Playback timing cannot establish exactly what you heard.

For managed Live calls, iOS retains the existing session, epoch and sequence checks, clears interrupted audio and verifies the chat policy before reconnecting. For direct realtime calls, a playback receipt waits for all queued audio to finish. A successful silent tool response can continue immediately. Interruption or a 30-second wait ends that continuation locally. Only a server advertising playback cancellation receives a cancellation receipt. A stale callback cannot complete another response.

## Validation

- Run `swift test` for the Swift SDK, including the simulated server contracts. The optional `ContextualPlanningTests/testDisposablePlanningFixture` requires a seeded, disposable Framework owner on a loopback HTTP endpoint. Supply `GAIA_CONTEXT_FIXTURE=1`, `GAIA_INSIGHTS_FIXTURE_API` and `GAIA_INSIGHTS_FIXTURE_TOKEN` in a temporary shell. The fixture assumes a 12-minute Android release step and no outcome history. It creates and deletes one test chat. Set `GAIA_CONTEXT_FIXTURE=read-only` to check the plans and the current Activity permissions without creating a chat. Revoke the disposable session afterwards.
- Use the Gaia scheme on an iOS simulator. Run GaiaTests and `GaiaUITests/ContextualPlanningUITests` for transport and SwiftUI checks. The UI tests use a disposable loopback server and attach screenshots. No provider login is needed.
- On a physical device, check microphone barge-in and playback with each enabled provider and audio route. Interrupt during a read, during an approval and after a confirmed action. Verify a single saved outcome, no replay and the expected spoken follow-up. Repeat after a network interruption and a policy change from another device.
