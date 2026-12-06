# P2 cross-provider search (bounded Web + native iOS implementation)

This increment implements the subscription **跨站搜索** action on Web and native iPhone/iPad without introducing remote plugin execution. Search uses non-hidden, searchable providers from the loaded subscription. Type 0/1/2/4 HTTP providers are supported. For type 3, clients require a session and the server's explicit Android bridge approval; the browser does not load or execute Spider plugins.

- At most **16 unique sites**, **4 concurrent requests** (Web uses at most **2** if the batch includes an approved type-3 provider), **2 pages per site**, **40 items per page**, and **600 displayed results**. Each request uses the existing 20-second client timeout and server-side network restrictions.
- Web aborts pending requests on cancel, subscription reload, session-token change, or unmount. Native iOS cancels the structured search task on cancel, server/session changes and view disappearance; stale results are discarded via a request-generation check.
- Results appear in the subscription's site order, then page order, regardless of network completion order. Duplicate video IDs are suppressed **within** a site but preserved across different sites (IDs are provider-scoped).
- A failed provider does not discard successful results; its display name is reported without upstream exception contents or tokens. Explicit warnings report site/page/result truncation.
- Clicking a result requests detail from its original site. When the result belongs to a different site, native browsing resets the prior site's category, draft/applied filters and filter definitions before further navigation; same-site details preserve those choices. No arbitrary Spider/JavaScript execution occurs in either client.

Automated tests cover concurrent scheduling, duplicate handling, pagination, cancellation, partial failures, result caps and excluded sites on Web, plus native Swift concurrency/boundary smoke tests in the macOS iPhone/iPad CI matrix. Native results retain their original site key for detail and episode playback. The native helper receives only supported/searchable/visible sites; it does not execute Spider. **Not exhaustive:** deeper pages and sites past the cap are omitted with warnings. This is code-level native parity, not native UI automation or licensed-provider validation. Real permitted provider samples, server quotas and physical playback acceptance remain outstanding under Issue #3 and docs/ACCEPTANCE.md.

### Native oversized-page disclosure (#156)

The iOS coordinator now distinguishes **a provider returning more than 40 entries within one response** from **a second page indicating more pages**. Each condition produces its own bounded warning; a 41-entry terminal response (`hasMore=false`) still displays only the first 40 and must disclose that omission. A 40-entry terminal response has no warning. Failed page-2 requests preserve the first-page clipping warning without exposing exception content. No limits, endpoints, provider permissions or remote-execution behavior change. Synthetic Swift, Python loopback and iPhone/iPad XCUI tests are required on the final PR HEAD. This is not real-provider or physical-device acceptance.

## Web failed-provider retry

[FongMi dispatches independent site requests for the submitted keyword](https://github.com/FongMi/TV/blob/8ab53f37d25cdd6307f28b5fc86a3f459d6e763e/app/src/main/java/com/fongmi/android/tv/model/SiteViewModel.java#L96-L102).
The TV-Next Web client now matches the iOS failed-site retry behavior: it uses the
previously submitted keyword and exact failed provider IDs, while retaining other
providers’ results and restoring recovered batches in the original provider order.
A fresh search, different catalog/subscription, or account session change clears
the previous search. The existing per-site, page and result limits are unchanged.
