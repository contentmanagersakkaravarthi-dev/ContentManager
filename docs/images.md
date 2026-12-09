# Attach a ChatGPT image to a draft

Create or select the image in ChatGPT, then ask it to attach the file to a new draft. For example:

> Generate a simple square illustration of the AI news in our draft. Import the resulting file through Content Manager. Save the draft for my X profile with the returned image URL and the verified primary-source URL.

The connection exposes `import_image`. ChatGPT passes a real file reference into its `file` argument. The service downloads it during the call and returns a durable, private `image_url`. Pass that URL to `create_draft` alongside the text and optional source link. The image stays available after the original ChatGPT download URL expires. Reimporting identical bytes resolves to the same image. [ChatGPT file parameters](https://developers.openai.com/plugins/reference)

## Deployment

Apply the supplied Supabase migrations in filename order. They create the private `content-manager-images` bucket and limit object access to the bound owner. The backend uses the owner’s Supabase session to import an image at a digest-based path after MCP key validation. The iPhone fetches the private bytes from the same deployment using its app key. [Supabase private storage](https://supabase.com/docs/guides/storage/serving/downloads)

PNG, JPEG and WebP files up to 4 MiB are supported. The service checks the transferred byte count, file signature and declared type. If a generated PNG exceeds the limit, export it as a smaller PNG, JPEG or WebP and import that file.

The importer accepts direct HTTPS file links on port 443 across regional and provider hostnames. Each download resolves the hostname, checks every DNS answer for a public network address and opens a new TLS connection to a checked address using the original hostname. The request carries only image format headers. Redirects and compressed transfers are declined. If the URL has expired or redirects, reattach the file in ChatGPT to obtain a fresh direct link. The source transfer has a 15-second deadline.

An existing stable public HTTPS image can also be supplied directly as the draft's `image_url`. Its availability then depends on the external host.

## Verify the mobile handoff

1. Open the saved draft on the connected iPhone and view the image.
2. For X, tap **Save image & open X** and allow Content Manager to add photos when prompted. The X composer opens with the draft text and link. Tap X’s photo icon and pick the saved image from Recents. [X Web Intent](https://docs.x.com/x-for-websites/post-button/guides/web-intent)
3. **Share draft with image** passes the attachment to the iOS share sheet. Pick an installed destination that accepts images and check its preview. If the destination omits the caption, use **Copy post text** in the draft.
4. Cancel to leave the draft ready. After posting in the destination, return to Content Manager and mark the draft shared if it is still ready.
