# Publish Content Manager drafts to X

The desktop Chrome extension can publish one Ready draft from a selected X profile on each scheduled run. Review the queue before you turn on publishing. The extension starts paused and uses the official X API under the account you connect. [X automation rules](https://help.x.com/en/rules-and-policies/x-automation)

## Set up Chrome and X

1. In desktop Chrome, open `chrome://extensions`, turn on **Developer mode**, and click **Load unpacked**. Select `browser/x-publisher` from this repository and open the **Content Manager for X** popup. [Chrome installation guide](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world#load-unpacked)
2. Copy the OAuth redirect URL shown in the popup. In the X Developer Console, open your app’s user authentication settings. Enable OAuth 2.0, choose **Native App** (public client) and **Read and write**, then paste the exact redirect URL as the callback. Keep the path and any trailing slash unchanged. If Chrome shows a different redirect URL after reinstalling, update the callback in X before reconnecting. [X Developer Console](https://console.x.com/) · [X OAuth setup](https://docs.x.com/fundamentals/authentication/oauth-2-0/authorization-code)
3. Enter the existing Content Manager **app key**. For X, enter only the public **OAuth 2.0 Client ID** from the app’s **Keys and Tokens** page. Click **Save connection**, then **Connect X**. Sign in as the account you intend to publish from and review the consent screen. The extension requests `tweet.read`, `tweet.write`, `users.read`, `media`, and `offline.access`. A connection check may call X’s account lookup endpoint once after you connect. [X OAuth scopes](https://docs.x.com/fundamentals/authentication/oauth-2-0/authorization-code#scopes)
4. Confirm the connected X account. In **Ready queue**, select one Content Manager X profile and set the interval. The default is **60 minutes**. When you’re ready for the queue to publish automatically, select the consent checkbox and click **Enable publishing**.

## Run and pause publishing

- Keep Chrome running in the configured profile and the computer awake. Use one active installation for the queue. While the schedule is enabled, **Post next now** runs the next draft without waiting for the timer. Use **Pause publishing** before manually posting from that same queue. [Chrome alarm behavior](https://developer.chrome.com/docs/extensions/reference/api/alarms#device-sleep)
- Each run takes the oldest Ready draft. The extension appends the draft’s source URL only if the caption doesn’t already contain it. For a draft with a generated image, the extension fetches the private Content Manager image and uploads it to X before creating the post. The extension accepts PNG, JPG, or WebP images up to 5 MB, subject to X’s media limits. [X media limits](https://docs.x.com/x-api/media/introduction#images-gifs-and-subtitles)
- After X confirms a post, the extension saves its post ID and syncs the draft’s status to **Shared** in Content Manager. The extension uses this Chrome profile’s local extension storage for the app key, X authorization tokens, and publisher state.
- If X confirms the post but Content Manager’s status update fails, choose **Sync Shared status** in the popup. This retries the status update for the confirmed post.
- If the extension cannot tell whether X created a post, it pauses for your review. Check the connected account on X. If you find the post, mark the draft **Shared** in Content Manager and click **Check status** in the popup. **Check status** also recognizes drafts you’ve archived. Use **Clear unposted attempt** only after you verify that the post was never created. After resolving the attempt, use **Enable publishing** to resume.
- Review generated media before queuing it and add any applicable disclosure to the draft text. X’s rules cover deceptive synthetic and manipulated media. [X authenticity policy](https://help.x.com/en/rules-and-policies/authenticity#inauthentic-content)

## X API charges

As of December 9, 2026, X lists post creation at **US$0.015 without a URL** and **US$0.20 with a URL** per request, before any other API charges. Drafts that include a source link use the URL rate. Check the current rates and set any spending limits in the X Developer Console. Loading the extension leaves publishing paused. Posting starts only after you configure and enable it. [X API pricing and spending limits](https://docs.x.com/x-api/getting-started/pricing)
