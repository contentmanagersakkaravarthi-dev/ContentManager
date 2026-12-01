# Hourly AI drafts for X

ChatGPT researches the story and writes a draft through Content Manager. The iPhone inbox reads that same saved record. The account owner chooses when and where to post.

## Connect the intended account

1. Deploy the service and complete the owner and OAuth setup in [MCP setup](mcp.md). In the intended ChatGPT workspace, install or add Content Manager using its production HTTPS `/mcp` URL. Complete the owner sign-in.
2. Ask ChatGPT to call `list_profiles`. If your X profile is missing, ask it to call `create_profile` with your display name, the platform `x` and your actual handle. Copy the returned profile ID. This profile labels drafts. Choose the matching signed-in account when you post from X.
3. Ask ChatGPT to save a draft titled **Connection check** with a unique request ID, then retrieve it with `get_draft`. Sign in to the same deployment on iPhone. Refresh the inbox, open the matching title and archive the draft. This tests the live write path before the first scheduled run.

OpenAI documents hourly recurrence on eligible paid plans. The available apps and write approvals depend on the workspace. Its direct custom-MCP web connection documentation currently lists full write access for Business, Enterprise and Edu and read/fetch access for Pro. An existing MediaManager connection does not automatically authorize Content Manager. Check the tools that the destination account actually exposes. [Scheduled tasks](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt) · [Connecting custom MCP servers](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt)

## Schedule the draft

In ChatGPT Work, select the connected Content Manager and request a recurring task named **Hourly AI draft**. Set it to every hour, in Asia/Kolkata. Replace `<PROFILE_ID>` in the following prompt with the ID from setup.

> Each run, prepare one English draft for my X profile `<PROFILE_ID>`. Browse current AI announcements and open a primary source. Prefer a new release, research result or product change with a concrete consequence for developers. Check recent drafts for this profile using `list_drafts` to avoid repeating the same angle. If nothing new has appeared, write a distinct practical tip from current official documentation and label it as a tip. Skip the write and report the reason if you cannot verify a source.
>
> Write a clear short title for the inbox and a post in plain language. Keep the body to about 220 characters to leave room for the source link. Save the HTTPS primary-source URL in `source_url`. Give older stories their actual date. When using a generated image, call `import_image` with its real ChatGPT file and use the returned `image_url`; a stable public HTTPS image you have permission to share can also be used. A text-only draft is fine.
>
> Call `create_draft` once with the profile ID, title, body, source URL and a request ID of the form `ai-x/<PROFILE_ID>/<YYYY-MM-DDTHH>Z` using the **scheduled hour in UTC**. If a tool call times out, retry the original request with exactly the same arguments and request ID. If it reports a conflicting request, inspect recent drafts before taking any further action. Retrieve the returned ID with `get_draft` and report the saved title. Leave the draft ready for me to review on my iPhone.

If entering an advanced recurrence rule, use `RRULE:FREQ=HOURLY;INTERVAL=1` and select Asia/Kolkata in the task settings. The trigger is the clock. The ChatGPT scheduler calls Vercel when it runs; this configuration needs no Vercel cron job. Vercel Hobby's built-in cron allows one invocation per day per job. [Vercel cron limits](https://vercel.com/docs/schedules/cron-jobs/usage-and-pricing)

See [Draft images](images.md) for generated-file handoff and image size limits.

## Verify the unattended run

Check the first background run under **Scheduled**, then refresh the app on the iPhone. Confirm that exactly one new **Ready** draft has the expected profile, title, body and working source. Save the draft ID alongside the scheduled run time. If the scheduled run is waiting for approval, inspect the connected app, action and account and review the permission choices available in that workspace. An interactive success alone establishes only the interactive path. [Scheduled task permissions](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt) · [Action approvals](https://help.openai.com/en/articles/20001495-managing-app-permissions-in-chatgpt)

To check the last mile, open **Share** on the phone, choose an installed destination and inspect its composer. For X, the documented Web Intent accepts text and a URL and lets you edit before posting. Use the iOS share sheet to offer a real image attachment where the destination extension accepts it. Verify the active destination account and mark the draft shared in Content Manager after posting. [X Web Intent](https://docs.x.com/x-for-websites/post-button/guides/web-intent) · [Apple activity view controller](https://developer.apple.com/documentation/uikit/uiactivityviewcontroller/)

## If the cloud task cannot use this connection

A Codex desktop project automation can use the same hosted MCP and the same draft prompt. This option requires an available Mac with the desktop app running during scheduled hours. It also depends on the owner's Codex access, outbound web research and the configured MCP permissions. Pause any existing hourly task for this profile before switching. [Desktop scheduling](https://developers.openai.com/codex/app/automations/) · [Codex MCP configuration](https://developers.openai.com/codex/mcp/)

1. On the intended owner Mac, configure the remote HTTPS endpoint as a Streamable HTTP MCP server using the pre-registered OAuth client from [MCP setup](mcp.md). For a public client, the CLI form is `codex mcp add content-manager --url https://YOUR-DEPLOYMENT/mcp --oauth-client-id YOUR_CLIENT_ID`. For a confidential client, use the CLI's documented client-secret configuration on the owner Mac. Keep the secret in the owner's private configuration.
2. Register the exact callback URL displayed by Codex on the client in Supabase. Keep the production resource audience and the server's configured client ID aligned. Then run `codex mcp login content-manager` and complete sign-in. A dedicated client needs an appropriately configured deployment for its client ID.
3. From the same Codex project, verify a sourced test draft reaches the phone. Create the project automation with the hourly rule and draft prompt above. Keep the Mac and desktop app available. Confirm its first scheduled run using the same iPhone check.
