# Connected devices and live cameras

The Apple app manages devices enrolled with the selected GAIA backend. The device runtime runs on the device being enrolled. GAIA authenticates fleet requests with the signed-in session and obtains camera subscription grants from the backend.

## Native workflows

- **Enrollment.** Use the server’s runtime catalog to generate the setup command. The pairing sheet shows the code, its expiry, and the command for the chosen runtime and transport. Closing the sheet leaves the code subject to its server-side expiry. Choose Cancel enrollment to invalidate the pending enrollment.
- **Device access.** Revoke invalidates the device credential and disables its associated rules after confirmation. Forget removes a revoked device from the fleet.
- **Rules.** Rules store effects in an ordered `effects[]` array. Use the action catalog for parameter names, types, and bounds. When editing an existing rule, preserve effect IDs, unrecognized fields, and unsupported conditions. The backend authorizes execution.
- **Cameras.** A live session can produce snapshots, recordings, or an analysis conversation. Camera History opens the saved results. Playback fetches a fresh media URL and downloads the recording to a local file for AVKit.

## Viewer lifecycle

The LiveKit viewer subscribes to video. Closing or backgrounding it disconnects the viewer while the publisher and any recording can continue. Reopening a viewer checks the existing session and requests a fresh grant. **Stop** ends the stream. **Finish Recording** finishes the recording.

A reachable HTTPS signaling endpoint alone does not establish a media path. If the viewer connects but never receives frames, check ICE connectivity between the device and the media server, including Local Network permission for LAN deployments. Keep subscription grants in memory. When a Start request has an uncertain outcome, reconcile the existing session before submitting another start.

The [connected-device view model](../Gaia/ViewModels/Settings/ConnectedDevicesViewModel.swift) coordinates fleet state and pending operations. Remote Computers use a [separate desktop and control workflow](workspace.md#computers).
