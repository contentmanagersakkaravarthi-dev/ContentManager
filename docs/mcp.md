# Connect ChatGPT to Content Manager

The MCP endpoint runs at `https://YOUR-DOMAIN/mcp`. Use the stable Vercel production domain for every connection. A preview deployment has a different audience.

## Configure the workspace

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

## Verify the connection

Ask ChatGPT to list profiles, create a profile for your X handle, then save a short test draft to it. Ask for the returned draft ID. Sign in on the phone, refresh the inbox and open that title. Only the owner can mark a draft shared. The receipt from the MCP tool establishes that the draft exists.

| Tool | Effect |
| --- | --- |
| `list_profiles`, `create_profile` | Find or add named destinations, with a platform and handle |
| `import_image` | Import an attached ChatGPT image and return an image URL for the draft |
| `create_draft` | Save a title, body, optional source link and optional image link under one profile |
| `list_drafts`, `get_draft` | Browse or verify saved items. Use the returned cursor for another page |

Supply a stable `request_id` for a scheduled slot, for example `ai-x/2026-12-01T09Z`. A retry with the same fields returns the original draft. A retry with new copy under an existing key returns a conflict. See [hourly scheduling](scheduling.md) for an example prompt and a scheduled-run acceptance check.

## References

- [OpenAI MCP authentication and callback registration](https://developers.openai.com/plugins/build/auth)
- [Supabase OAuth setup and consent](https://supabase.com/docs/guides/auth/oauth-server/getting-started)
- [Supabase OAuth token audiences and row-level security](https://supabase.com/docs/guides/auth/oauth-server/token-security)
- [MCP Streamable HTTP transport](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)
