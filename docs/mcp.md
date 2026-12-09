# Connect ChatGPT to Content Manager

Use the private Streamable HTTP endpoint on your production domain. Its path contains the MCP key.

```text
https://YOUR-DEPLOYMENT/api/mcp/<MCP_SECRET>/mcp
```

1. Complete the Content Manager deployment and set `MCP_SECRET` as a production secret in Vercel. The credential uses `cm_mcp_` followed by 43 base64url characters.
2. In the intended ChatGPT account, open **Plugins → Add custom MCP server**. Enter the private URL in **Server URL**, choose **No authentication** and create the plugin. The key in the URL authorizes requests. Keep the full URL in the private connector settings and your password manager.
3. Connect the iPhone with the separate `APP_API_KEY`. Use it in the iPhone app’s **Application API key** field.

If a custom GPT offers the connected Content Manager app under **Capabilities → Apps**, select it there. Use the connector from a regular ChatGPT conversation to test first.

## Verify the connection

Create a profile for your X handle on iPhone or in ChatGPT. Ask ChatGPT to list profiles, save a short test draft to that profile, and report the returned draft ID. On iPhone open the same profile, refresh its posts and open the matching title. Only the owner can mark a draft shared. The receipt from the MCP tool establishes that the draft exists.

| Tool | Effect |
| --- | --- |
| `list_profiles`, `create_profile` | Find or add named destinations, with a platform and handle |
| `import_image` | Import an attached ChatGPT image and return an image URL for the draft |
| `create_draft` | Save a title, body, optional source link and optional image link under one profile |
| `list_drafts`, `get_draft` | Browse or verify saved items. Use the returned cursor for another page |

Supply a stable `request_id` for a scheduled slot, for example `ai-x/2026-12-01T09Z`. A retry with the same fields returns the original draft. A retry with new copy under an existing key returns a conflict. See [hourly scheduling](scheduling.md) for an example prompt and a scheduled-run acceptance check.

## Existing OAuth connections

The `/mcp` route remains available to existing OAuth clients. Configure its binding and access-token hook when maintaining one of those connections.

1. Apply the supplied Supabase migrations in numeric order. Set the mobile owner and invite the corresponding user as described in the project README.
2. Open Supabase Authentication → URL Configuration. Set Site URL to the Vercel origin. In Authentication → OAuth Server, enable OAuth 2.1 and set Authorization Path to `/oauth/consent`. Use asymmetric signing keys for the project. Keep dynamic client registration disabled for this single-client workspace.
3. In the ChatGPT workspace's custom MCP app settings, enter the MCP endpoint and select OAuth. Copy the exact callback URI shown in its connection management screen. In Supabase Authentication → OAuth Apps, register a confidential client dedicated to this connection with that callback URI. Configure that client ID and secret in ChatGPT. If enabling an app requires a workspace admin, use the target workspace admin account.
4. Set `PUBLIC_BASE_URL` to the Vercel origin, `SUPABASE_URL` to the project origin, `SUPABASE_ANON_KEY` to its publishable or anon key, `OWNER_EMAIL` to the provisioned workspace email and `MCP_CLIENT_ID` to the new OAuth client UUID. The resource server requires only the client ID. The client secret belongs in ChatGPT's connection configuration.
5. Set the database binding with your actual values. An administrator runs this once on the same project.

```sql
insert into public.cm_mcp_binding (client_id, resource)
values ('REPLACE-WITH-CLIENT-UUID'::uuid, 'https://YOUR-DOMAIN/mcp')
on conflict (singleton) do update
set client_id = excluded.client_id, resource = excluded.resource;
```

6. In Supabase Authentication → Auth Hooks, enable the Custom Access Token Hook and select the Postgres function `public.cm_mcp_token_hook`. The hook issues the dedicated OAuth client a token scoped to the configured MCP audience and preserves first-party mobile login claims. A token with a different client ID or audience will receive a new sign-in challenge. Reconnect ChatGPT after changing these settings or rotating the client ID.
7. Connect the app in ChatGPT, enter the invited email, then its one-time code, and approve the displayed access. ChatGPT obtains and refreshes its tokens using Supabase's authorization-code/PKCE flow. The mobile app signs in separately with the same email.

The issuer publishes OpenID discovery at `https://YOUR-PROJECT.supabase.co/auth/v1/.well-known/openid-configuration`. The MCP server publishes protected-resource metadata at `/.well-known/oauth-protected-resource/mcp`. A tokenless POST to `/mcp` returns an HTTP 401 with that metadata address in the Bearer challenge.

## References

- [Add a custom MCP server to ChatGPT](https://developers.openai.com/plugins/deploy/connect-chatgpt)
- [Create and configure a GPT](https://help.openai.com/en/articles/8554397-creating-and-editing-gpts)
