# SlotCycle | Product requirements and user experience

Phase 1 • V1 planning baseline • 22 December 2026

**Release goal** — A visitor can find a compatible movie booking, understand the match, request it and see both sides reach a simulated handoff in under two minutes. The software must also handle a competing request, a withdrawal and an expired hold without allocating anything twice.

**Scope** — Public portfolio demo, synthetic cinema inventory, Hyderabad fixture set, INR totals and Asia/Kolkata showtimes. No booking, monetary settlement, ticket upload, actual admission, public contact exchange or live issuer connection. The time limits, pilot geography and equal-value swap rule below are proposed defaults. This document specifies behaviour. No tests or implementation are claimed.

## 1. Product decisions

The first Phase 0 review counted 61 offer-only comments, 12 request-only comments and one mixed comment in 100 visible comments, including replies and unrelated posts. This small [Hyderabad sample](https://www.reddit.com/r/hyderabad/comments/1utlrww/ticketspasses_sellbuytrade/) motivates making demand easy to register. It cannot predict conversion. A request should still be useful when inventory is empty.

| User goal | First action | Successful outcome |
| --- | --- | --- |
| Find tickets | Search by movie, date and seats | Request an entire compatible booking or save the search |
| Offer tickets | List a booking from the sample wallet | See relevant demand, receive requests and approve one |
| Change showtime | Choose a booking and preferred alternatives | Find another holder whose preferences work both ways |
| Evaluate the project | Try demo | Finish a journey and inspect its timeline without signing up |
| Moderate misuse | Review a report | Remove or retain the listing with an auditable reason |

Use one account for all moviegoer actions. No permanent buyer or seller roles. Define a **booking** as one indivisible seat bundle, a **listing** as the owner's offer, a **watch** as a saved requirement, a **match** as a suggestion and a **request** as a user's explicit proposal. Only a **hold** gives temporary exclusivity inside SlotCycle.

## 2. Navigation and layout

Desktop header — SlotCycle, Discover, My activity, Matches, Alerts, profile. Put **List tickets** beside search. Mobile bottom navigation — Discover, Activity, Matches, Alerts. Keep the profile in the header and a labelled List tickets action in Discover and Activity. Swap starts from List tickets or an existing listing. Admin tools are role restricted.

Use one persistent “Demo · Sample bookings only” label. The first confirmation explains that no money moves and no valid ticket is issued. Signed-in demo users see the same restriction. Never use “Verified ticket”, “Payment successful” or “Entry guaranteed”.

### Screen inventory

| Screen | Information and principal actions | Recovery or empty state |
| --- | --- | --- |
| Discover / home | City, movie, date, seats, optional filters, results and Try demo | Keep filter values and offer Save this search |
| Result detail | Film, format, language, venue, local date/time, seat block, total, expiry, offer mode, reasons | Unavailable items lose their action and offer similar results |
| Access | Try demo or Continue with Google for persistent sample activity | Back restores the previous screen and unfinished search |
| Sample wallet | Future sample bookings with seat groups, face values and availability | Show the related listing for an already listed booking |
| Create / edit listing | Choose booking, Offer or Swap, permitted amount or preferences, review | Show field errors inline and preserve valid inputs |
| Watch editor | Required constraints, ranked preferences, notification toggle and preview | Explain incompatible filters and allow editing |
| Matches | Tabs for Wanted tickets and Swaps, reasons, total and remaining time | Explain what prevented a match and suggest one optional change |
| My activity | Needs your action first, then listings, watches, requests and history | Start a search or list a sample booking |
| Request / hold | Both parties' actions, countdown, timeline, decline or withdraw | Explain which item became unavailable and return to matches |
| Alerts | New matches, requests, approval, closure, removal, expiry | All caught up, link to active watches |
| Profile | Alias, alert preference, demo reset, sign out | Confirm destructive reset |
| Report / moderation | Reason, review queue, listing snapshot, decision and audit history | Block access by default and preserve reports after removal |

All private pages require a demo session or authenticated identity. Anonymous browsing exposes only curated public sample details. Each Try demo opens isolated records. Two logged-in users in the shared simulation can interact with each other but cannot access a visitor's private demo. Use predefined aliases and sample catalog data only.

## 3. Key screen sketches

### Discover on mobile

    SlotCycle                         Try demo
    Hyderabad · Sample bookings only

    Which movie?
    [ Choose film                         ]
    [ Saturday            ] [ 2 seats     ]
    [ Find tickets                        ]

    Filters (2)                    Sort by time
    ------------------------------------------------
    River Lights                Telugu · 2D
    Sat 26 Dec · 7:15 PM · Lake Cinema
    2 together · Row G          ₹600 total
    [ View booking                        ]
    ------------------------------------------------
    [ Save this search                    ]

    Discover      Activity      Matches      Alerts

### Match detail

    River Lights · Saturday 26 Dec · 7:15 PM
    Lake Cinema · Telugu · 2D
    2 adjacent seats · ₹600 total

    Why this matches
    ✓ Within your 6–9 PM window
    ✓ ₹100 below your maximum
    ✓ Both seats together
    • Your second-choice cinema

    Requesting does not reserve these seats.
    [ Request both seats                  ]

Illustrative fixture only. Generate future dates relative to the session. Prefer plain text and clear labels over a numerical match percentage. Only show the full date when it resolves ambiguity and always include it in final confirmation. Use a quiet neutral background, strong type, a single primary action colour, high contrast and a distinct warning style. Use original sample film names and imagery. No promotional carousel, fabricated user counts or decorative ratings.

## 4. Essential journeys

### A. Find a booking or register demand

1. Select a film, date and exact seat count. Offer a direct route to browse all active sample listings. Let users narrow by language, format, venue, adjacency, time and maximum total.
2. Show the whole booking price first. A per-seat amount is secondary. Keep filter state across back navigation and refresh, without private identifiers.
3. Select a result, review venue, time and total, then request the full bundle. Require a session only when saving or acting. If the user enters an isolated demo, re-resolve the selected fixture and explain if it changed.
4. With no results, show “No two-seat bookings match these filters. Save this search or change the cinema.” Offer alternatives separately and only when a real alternative exists. Never silently relax a constraint.
5. Save a watch in one action using the search values. Show its end time. A new matching listing creates one alert and a deep link. A watch never sends a request automatically.

### B. Offer a booking

1. Choose a sample booking. Movie, language, format, venue, showtime, seats and face value are read-only. No screenshot, QR, booking reference or personal data entry.
2. Choose Offer. Enter a positive INR total up to the sample face value, excluding fees. Display the per-seat breakdown, total and expiration. No fee, bid, negotiation or split.
3. Review and publish. Show how many distinct active watches currently fit, without exposing identities. Zero is valid. Let the owner edit or withdraw.
4. Review incoming requests in received order. Choose one explicitly or decline. Show the approval consequences before starting an exclusive hold. An owner cannot approve their own request.

### C. Swap a showtime

1. Choose Swap on a sample booking. Select acceptable times and theatres for another screening of the same film, date, language and format. V1 requires equal seat count and equal face value with no cash adjustment.
2. A match must satisfy both owners' requirements, including adjacency where requested. Exclude identical screenings. Show “You give” and “You receive” side by side or stacked on mobile.
3. Sending a proposal locks nothing. When the other holder approves, hold both listings together or neither. Both users must confirm the simulated exchange.
4. If either declines, withdraws or times out, release both eligible listings together. A no-match screen offers preference edits. Never turn a swap into a sale automatically.

### D. Recruiter walkthrough

Try demo creates a private sample wallet and an interactive counterpart. Start with two adjacent seats and an evening preference. Let the visitor request a booking, switch to the labelled sample owner, approve, then return as requester to finish. The owner approval counts as the owner's confirmation. The two required confirmations are approval and final requester confirmation. Display an activity timeline. Offer optional scenarios for no results, mutually compatible swaps, a competing request and an expired hold. Reset affects only that session. A demo-only clock control can advance an isolated fixture, never the shared server clock.

If the hosted backend is unavailable, offer a clearly labelled read-only example journey. It must not report a successful write or imply the database is online.

### E. Reporting

A signed-in participant can report a sample listing for inaccurate details, duplicate listing or inappropriate activity. Use reason codes, no attachments or contact fields. One open report per reporter and listing. Admin may dismiss or remove with a recorded reason. Removal closes pending requests, aborts active holds and releases the unaffected eligible swap partner. Notify participants without identifying the reporter. Completed history remains intact.

## 5. Matching contract

| Input | Rule |
| --- | --- |
| Movie and date | Exact catalog film and local calendar day. Dates cannot be in the past. |
| Time | Show start must fall within the inclusive local range. Both ends fall on the chosen date. Reject reversed ranges. Default to all remaining eligible times. |
| Cinema, language, format | Explicit selections define allowed sets. “Any” is permitted for watches. Swaps enforce the additional restrictions in journey C. |
| Seats | Exact count. Never split a bundle. Together requires contiguous seats in one row and block, using fixture metadata rather than seat numbers alone. |
| Budget | Optional inclusive maximum on the whole bundle. Use integer paise and never round above a limit. |
| Eligibility | Same environment, different owners, active listing, future cutoff, compatible mode, no suspended owner, no withdrawn or completed booking. |

Filter mandatory conditions before ranking. For a watch, order eligible results by ranked cinema, preferred format, distance from optional preferred start time, lower total, earlier publication, then stable listing ID. Skip unset preferences. For reciprocal swaps use the sum of both cinema ranks, then combined preferred-time distance and stable pair ID. Unranked acceptable options tie last. Browse without preferences sorts by earliest showtime, then total and ID. Results explain two or three actual reasons, including explicit trade-offs. Avoid a pseudo-precise percentage.

Re-evaluate on publish, material edit, release and watch creation or change. Never send duplicate alerts for the same watch and listing versions or swap pair. Check eligibility again when opening a match and before each state change. A watch remains active after a declined or expired request and closes when a linked handoff completes, it is deleted or its final permissible start time reaches the cutoff.

## 6. State transitions and authority

**Proposed timing** — Close listings 15 minutes before the advertised show. Use server time. A hold ends at the earlier of five minutes from approval or the earliest participating cutoff. At exact expiry the action fails. Reveal the effective deadline before approval. Reject any new listing already inside the cutoff. Watches without a time range end 15 minutes before the end of the selected local day at the latest.

| Current condition | Event and actor | Expected result |
| --- | --- | --- |
| Draft | Owner publishes eligible booking | Active and discoverable |
| Active | Other user sends request | Pending request. Listing remains active. Duplicate submission returns the same request. |
| Pending | Owner declines or sender withdraws | Close request. Leave eligible listings active. |
| Pending | Recipient approves | Revalidate all records, create one hold, hide held inventory, close conflicting proposals and notify affected users |
| Held | Requester confirms on time | Complete simulation once. Mark all involved listings completed, record confirmations and close the linked watch. |
| Held | Either cancels or hold expires | End hold. Reopen still-eligible listings, expire the rest. Closed competing requests never auto-reserve. |
| Active | Owner changes price or preferences | Warn first, invalidate old requests, re-evaluate matches and require fresh consent |
| Active | Owner withdraws or cutoff passes | Close all associated requests with reason. Hide listing immediately. |
| Any live state | Admin removes listing | Abort associated requests and holds, preserve audit trail and release eligible counterpart |

Enforce one live listing per wallet booking across both modes, one active request per sender and target, and one hold or completed allocation per booking at a time. For swaps, deduplicate the unordered pair. No edits while held. Users may cancel a hold before editing. Every action checks ownership and current version on the server. Retries with the same operation key return the existing result. A stale browser must refresh and explain the changed status. Expiry is enforced on reads and writes even if cleanup jobs are delayed.

**Notifications** — Show an in-app alert for new matches, received requests, approval, rejection, withdrawal, loss to another request, timeout, completion and moderation removal. Prioritize required actions over history. Show the exact deadline alongside a countdown. Deep links resolve current state. An alert never grants permission. Users may mute match suggestions only. No email, SMS or push in V1.

## 7. Accessibility, privacy and failure handling

- Target [WCAG 2.2 AA](https://www.w3.org/TR/WCAG22/). Test keyboard-only navigation, visible focus, accessible dialog return, 200% zoom, labelled fields, text alternatives, contrast and reduced motion. Aim for 44 × 44 CSS pixel touch controls. Avoid colour-only states and countdown announcements every second. Announce a near-expiry warning and final result.
- Test 320, 390, 768 and 1440 pixel widths. Keep action buttons clear of the mobile keyboard. Preserve focus and scroll when returning from details.
- Loading uses stable placeholders. On connection loss preserve input, disable final actions and reconcile server state before retry. A lost response must never generate a second hold. If authentication expires, restore the draft after login and revalidate.
- People see aliases only. Keep watch preferences, email, request data and reports private to authorized roles. No user-supplied images, public phone numbers, payment details or arbitrary external URLs. Never log OAuth tokens. Rate-limit creation, requests and reports. Show a usable retry time.
- On reset, clear the isolated scenario and its alerts. Expire inactive guest sessions after 24 hours. Provide a clear account data deletion path before accepting persistent public sign-ins. Keep only anonymized aggregate counts after deletion. Define audit retention before any live pilot.
- Use [District's movie terms](https://www.district.in/policies/movies/booking-terms/) and [BookMyShow's event marketplace description](https://support.bookmyshow.com/support/solutions/articles/4000225689-what-is-the-list-on-marketplace-feature-) as context. Neither establishes general third-party movie transfer permission. Keep real inventory disabled.

## 8. Release acceptance checklist

All rows are planned tests. Release requires documented results. Use synthetic fixtures and test both desktop and mobile for core journeys.

| ID | Test | Required outcome |
| --- | --- | --- |
| A01 | New visitor opens Try demo | No login. Complete an offer workflow within two minutes in a timed usability test. |
| A02 | Two guests open the same scenario | Changes and resets in one session never affect the other. |
| A03 | Search has zero matches | Save one watch, publish a matching listing, receive exactly one relevant alert even after retry. |
| A04 | Watch permits 6–9 PM and ₹700 | Both endpoints and ₹700 pass. 9:01 PM or ₹700.01 fails. |
| A05 | Two adjacent seats requested | Reject split rows, aisle-separated seats and larger bundles. |
| A06 | Owner tries a second listing or an above-face-value offer | Reject on server even when bypassing the form. |
| A07 | Identical search executed twice | Same ordering for unchanged data. Every explanation matches the fixture. |
| A08 | A likes B but B cannot use A | No reciprocal suggestion. Changing B's filters generates exactly one pair. |
| A09 | Simultaneous approvals against one booking | With 100 competing distinct pending requests, exactly one hold succeeds and all others resolve without double allocation. |
| A10 | Swap competes for an already held listing | No partial hold. Unaffected booking remains available. |
| A11 | Confirm just before, at and after hold expiry | Only the first case succeeds on independent fixtures. Expired state is enforced without cleanup. |
| A12 | Either swap party cancels | Both eligible listings reopen, no automatic promotion, accurate timeline. |
| A13 | Price changes during review | Old requests and stale approval links cannot complete. New consent is necessary. |
| A14 | Network drops after confirmation | Retry returns the same handoff, one timeline event and one completion notification per participant. |
| A15 | Non-owner reads another watch or edits their listing | Denied without leaking private data. Admin actions denied to ordinary users. |
| A16 | Admin removes a held booking | Close hold, release eligible partner, log reason and protect reporter identity. |
| A17 | Backend unavailable | Explain outage. Read-only example is labelled and cannot produce false success. |
| A18 | Test keyboard, zoom and mobile widths | All core actions reachable, no clipped form controls or horizontal page scrolling. |
| A19 | Inspect public pages, requests and logs | No real ticket input, payment path, QR, contact details or session secrets in public output. |
| A20 | Test sign-in, sign-out and expiry | Restore permitted draft after reauthentication. Clear private cached views on sign-out. |

## 9. Validation and boundaries

**Usability check** — Ask five first-time testers to find two adjacent seats, save an unavailable search and complete a swap without coaching. Proposed threshold is four of five completing each task. Record time, abandoned steps and causes. Ask each whether their simulated confirmation grants cinema entry. Any “yes” requires clearer wording before release.

**Demand pilot** — Only after separate approval for real user research. Record qualified watches, offers, first compatible candidate time, responses and expirations. Count each record once per cohort. Report the share of watches with a candidate and the share of listings with a candidate separately. Report swaps separately. Exclude fixtures, duplicates, owners matching themselves and guest walkthroughs. Never present demo events as real adoption or completed ticket transfers.

**Out of scope** — Live resale, payment handling, official booking, ticket uploads, external messaging, price bidding, OCR, scraped inventory, multi-party exchanges, recommendation models and native apps. Reopen each only with evidence of need. Live handoffs require specific permission, a reliable issuer process and a separate review of refunds, privacy, fraud and applicable rules.

**Phase 2 handoff** — Decide where authoritative writes run, model the booking and hold invariants, isolate demo sessions, define API errors and idempotency, plan expiry reconciliation and document a free-tier outage fallback. Implement one vertical slice first: no results → watch → matching listing → request → approval → confirmation → history.
