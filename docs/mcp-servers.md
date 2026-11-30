# MCP servers on Apple devices

Open **More → Integrations → MCP servers** in a signed-in GAIA app. **Available accounts** lists services offered by the selected GAIA deployment. **Your remote servers** lists endpoints saved to the current account. Saving, disconnecting, or removing a connection takes effect across that account’s devices.

For an approved-origin deployment, select an origin and enter the endpoint path. For a public-HTTPS deployment, enter the whole HTTPS URL. Supply the exact tool names the endpoint exposes. Editing keeps the URL fixed. A new token replaces the saved token. When you edit a server and leave the token blank, GAIA asks you to confirm before removing any saved token. Expand the tool count in the server list to read all enabled names. GAIA stores the credential on the backend. The Apple editor keeps unsubmitted values in memory.

When a chat requests `user_mcp_call_tool`, review the connection ID and tool name above the arguments in the approval card. Approving authorizes the backend to call that endpoint. Rejecting skips the call.

## Configure native provider consent

Both Debug and Release use the app’s registered scheme. Each operator configures the provider’s `authorization.nativeRedirectUris.gaia-ios` with the public URL of their own GAIA API followed by `/integrations/mcp/native/ios/callback`. For example, an API mounted at `https://gaia.example/api/v1` uses `https://gaia.example/api/v1/integrations/mcp/native/ios/callback`. Register the exact same HTTPS URL with the provider or use dynamic client registration. Omit callback query strings from proxy logs.

After Allow or Deny, the provider returns to the deployment. GAIA returns an opaque, short-lived receipt to the app at `com.gaiaframework.gaia:/mcp/callback`. Only the signed-in session that initiated the connection can redeem it for that provider. A successful connection persists across refreshes. Denying permission leaves the provider disconnected.
