# FongMi HTTP action: explicit external Web links

The upstream FongMi Result contract allows a `Vod` to contain `action`. On a type-4
HTTP site, this is an action JSON endpoint. Its response can contain `msg` and
`web: {url, mode?, cookie?}`. Web and iOS both call the existing
`POST /api/v1/subscriptions/action` only after the user selects the item.

For TV-compatible providers that use a bare HTTP(S) string in `web` instead
of the object, both clients treat it as an explicit external-browser link.

Both clients show bounded text and a link that must be selected *again* to
open the target. Links must be absolute HTTP(S), non-credentialed URLs, with
no control characters, spaces or backslashes; URL userinfo, unknown modes,
invalid responses and other action commands never trigger navigation.
Web links use `target=_blank` with `rel=noopener noreferrer`; iOS uses
the system external-browser link. No cookie data or home-server token is
forwarded to the destination by TV-Next, and the response is not persisted.

On Web and iPhone/iPad, an eligible HTTPS action link can also be shown as a local QR
code after tapping the QR button. It displays the destination host and port,
uses only the validated URL, and does not fetch a remote QR image or change
session state. It is not the upstream Spider dialog API or a login handshake.

The upstream embedded `mode=view` and `web.cookie` close-when-authenticated
behavior is not replicated. Such results show a warning and allow only
explicit external-browser opening; they do **not** imply successful login.
Other action payloads (including type-3 Spider `action()`, native UI dialogs,
media refresh instructions and proprietary workflows) remain unsupported.
The action HTTP endpoint still relies on the server's bounded,
SSRF-resistant provider transport; do not expose an unaudited server publicly.

After using a supported Web link, the Web client offers a manual retry of the
same subscription, provider and action, including from cross-site search.
A new operation, cancellation or session change discards the current action
result. If an explicit retry fails before a new action response can be used, both
clients keep the previous link and original action available alongside the error;
nothing is automatically resent. Cancellation or switching contexts prevents a
late failure from restoring that link. A fresh successful response replaces it,
even if it no longer contains a link. Retrying does not automatically open a page
or read browser credentials.

The [pinned Android browser-close rule](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/ui/activity/WebActivity.java#L200-L207)
is separate from the provider's authorization decision. The localhost iOS
simulator fixture keeps the action pending until its own test-only
authorization step, without passing browser state to the client.

Regression fixture: `fixtures/fongmi-action-web-golden.json`, exercised by
Web Vitest and native Swift smoke in the iOS CI job. This does not establish
third-party login, real-source behavior or physical-device acceptance.
Tracks #42 under P2 #3. See [UPSTREAM_COMPATIBILITY.md](UPSTREAM_COMPATIBILITY.md).
