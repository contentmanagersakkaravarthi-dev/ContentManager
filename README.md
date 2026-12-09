# Content Manager

A private iPhone app for social content. Create a profile such as X AI, open it to see its saved drafts, and choose a post to share in X, LinkedIn or another installed app. Save content from ChatGPT with an optional source and image.

## Release plan

| Milestone | Acceptance check |
| --- | --- |
| Private access | Connect the iPhone once with its app key, create a social profile, and open it to see its saved drafts. |
| ChatGPT authoring | Create a profile, import an optional image and save a draft over the hosted MCP connection. A retry for the same slot returns the original draft. |
| iPhone sharing | Open the destination profile on iPhone and find the same draft. Open the X composer or the system share sheet. Cancelling leaves its status unchanged. After posting, explicitly mark it Shared. |
| Hourly generation | The intended ChatGPT workspace completes one scheduled, sourced draft unattended. Verify the ID on iPhone. |
| TestFlight and App Store | Upload a signed build to the intended Apple team, install it on a physical iPhone via TestFlight, check external apps, then submit the tested build for App Review. |

Content Manager uses the same Next.js, Vercel, Supabase, remote MCP and SwiftUI stack as MediaManager. Each project has its own repository, deployment, database, connection and iOS app record. The scheduler runs in ChatGPT, so it can create drafts while the iPhone is offline. Apple and each receiving app control the available share extensions, the items they accept and the active social account. A profile handle labels drafts inside Content Manager.

The iPhone saves its app key in Keychain after the first connection. ChatGPT uses a separate private MCP URL. Each project has its own keys. Content Manager stores imported ChatGPT files privately and follows MediaManager’s internal TestFlight workflow.

The optional [Chrome publisher](docs/x-publisher.md) connects a saved X profile to the official X API and can publish one Ready draft at a time after you enable the queue.

## Run the app

Open `ios/ContentManager.xcodeproj`, choose the **ContentManager** scheme and an iPhone running iOS 17 or later. Tap **Explore example profiles** to try the included drafts and artwork before you connect an account. A signed build can ship with the production URL already filled in. Demo profiles exist only on the device during that session.

Use Node 22 and the checked-in package lock to run the Next.js service.

```sh
nvm use
npm ci
npm test
cp .env.example .env
npm run dev
```

Open `http://127.0.0.1:3000/health` locally. For the production build, run `npm run build` followed by `npm start`. The health endpoint reports that the process responds. Authenticated endpoints need the configured Supabase project. Remote ChatGPT connections use a stable HTTPS URL.

## Deploy from the management account

Publish feature branches to `karthicksakkaravarti/ContentManager` (local remote `origin`). Vercel uses `main` from the Content Manager fork, `contentmanagersakkaravarthi-dev/ContentManager` (local remote `production`).

1. In the local VS Code workspace, fetch `production` and start each new branch from `production/main`.
2. Commit the changes and push the feature branch to `origin`.
3. Open a pull request from the personal feature branch into `main` on the Content Manager fork. Review the changes and test results. Vercel may ask the owner to authorize a cross-fork preview. Merge the pull request while signed in as the Content Manager owner, which triggers the production deployment. [GitHub fork comparisons](https://docs.github.com/en/pull-requests/how-tos/commit-changes/comparing-commits#comparing-across-forks) · [Vercel Git deployments](https://vercel.com/docs/git)

### First-time environment setup

1. Link the Content Manager fork's `main` branch to its Vercel project. Keep credentials in the corresponding provider settings.
2. Use a dedicated Supabase project. Enable the email provider for password authentication and disable public sign-ups. Provision a confirmed owner with a strong server-only password. For an existing owner, use the [Supabase Auth Admin API](https://supabase.com/docs/reference/javascript/auth-admin-updateuserbyid) to set the password and preserve the user ID.
3. Run the files in `supabase/migrations/` once in filename order on that new project. In the SQL editor, bind the app to the UUID of the owner from Authentication → Users.

   ```sql
   insert into private.content_owner (user_id)
   values ('REPLACE-WITH-THE-OWNER-AUTH-UUID'::uuid);
   ```

4. Set the root directory to the repository root, framework preset to **Next.js**, and Node.js version to **22**. Use the stable production domain as `PUBLIC_BASE_URL`. Configure the environment values below and deploy. The stable origin must be reachable by both ChatGPT and the iPhone.
5. Generate independent app and MCP keys. Store them, and the server-only owner password, as production secrets in Vercel. Redeploy after changing production variables and connect ChatGPT using [the MCP setup guide](docs/mcp.md).
6. Run `node scripts/check-deployment.mjs https://YOUR-PRODUCTION-ORIGIN` for public route checks. Set `APP_API_KEY` and `MCP_SECRET` in the command environment to also check the private connection paths. Then save a draft in ChatGPT and retrieve it on the phone.
7. Activate the [hourly draft schedule](docs/scheduling.md) for the real X profile and check its first background run. Follow the [iOS signing and distribution guide](docs/ios-release.md) to ship the build through TestFlight. Keep public App Store submission as a separate release decision after device testing.

| Vercel environment variable | Purpose |
| --- | --- |
| `PUBLIC_BASE_URL` | Canonical HTTPS production origin, without a path |
| `SUPABASE_URL` | HTTPS origin of this dedicated Supabase project |
| `SUPABASE_ANON_KEY` | Publishable or legacy anon key for this project |
| `OWNER_EMAIL` | Email of the single bound Supabase Auth user |
| `CONTENT_OWNER_PASSWORD` | Server-only password for that user |
| `APP_API_KEY` | Private iPhone app key, `cm_app_` followed by 43 base64url characters |
| `MCP_SECRET` | Private MCP URL key, `cm_mcp_` followed by 43 base64url characters |
| `SUPPORT_EMAIL` | Optional public support and privacy email |
| `MCP_CLIENT_ID` | Optional OAuth client UUID for a legacy OAuth connection |

No social network credentials are needed by this service. The server checks the client’s key before opening a short-lived Supabase session as the bound owner. The database row policies and private storage still check the owner. The iPhone stores its app key in Keychain. Imported artwork stays in a private bucket. [Image handoff and limits](docs/images.md)

## Verify the build

- `npm test` runs request, MCP, data, image and sharing integration checks. The composed tests simulate Supabase's remote HTTP API and pass the resulting draft JSON into the actual Swift share model where a Swift compiler is available.
- `psql "$DISPOSABLE_DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/content-policies.sql` runs the migrations and access-policy checks on a **new, empty disposable PostgreSQL database**. It creates local equivalents of Supabase roles and storage tables.
- GitHub Actions runs server checks, database policies and an iPhone simulator test on push or pull request. It produces a test result bundle with screenshots when the simulator test runs.
- Physical iPhone acceptance needs the app key, private ChatGPT connection, signed TestFlight build and the destination apps. Confirm one image post in the share sheet and one X composer handoff. The app tracks your explicit sharing decision.

## Source map

| Location | Responsibility |
| --- | --- |
| `app/`, `server/` | Next.js route handler, mobile API, OAuth consent, MCP tools and private media |
| `supabase/migrations/` | Owner, profiles, drafts, OAuth binding and private image policies |
| `ios/` | SwiftUI app, images, privacy manifest, Xcode project and UI checks |
| `tests/`, `.github/workflows/` | Domain, integration, database and simulator verification |
| `scripts/`, `docs/` | Local server, deployment checks, production setup and iOS distribution |
