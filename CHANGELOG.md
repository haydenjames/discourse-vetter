# Changelog

All notable changes to discourse-vetter. Versions follow [Semantic Versioning](https://semver.org/): the version in `plugin.rb` matches the git tag.

## [0.17.5] - 2026-12-30

### Changed
- Sign-ups tab: shorter detail rows that fit on one line. StopForumSpam shows the email and IP results in one row, the AbuseIPDB row lists score, reports and categories on one line, and links read "Live status".
- Shorter reasons in the Sign-ups tab, review notes and staff log, e.g. "AbuseIPDB 100% (silence at 80%)".

## [0.17.4] - 2026-12-23

### Changed
- Sign-ups tab: the AbuseIPDB score link now ends with an external-link icon instead of "↗", which next to a percentage could be read as a trend arrow. Thanks to Bart (bartv on Meta) for [reporting it](https://meta.discourse.org/t/discourse-vetter-vet-new-sign-ups-against-abuseipdb-stopforumspam-and-ip-blocklists/420019/21).

## [0.17.3] - 2026-12-22

### Changed
- Shorter description for the IP lists setting.
- README: Privacy section and privacy policy text cover every service the plugin can contact.

## [0.17.2] - 2026-12-22

### Changed
- Status tab: the default Spamhaus DROP lists now have an "About this list" link too, like the Vetter list.

## [0.17.1] - 2026-12-22

### Changed
- **Clearer IP list setting description.** The review list setting now says what the default Vetter list holds (the 10,000 strongest attackers seen in the last 7 days, updated hourly), links to all Vetter lists, and gives FireHOL Level 1 as an example of another list.
- README: simpler blocklist section, with a short guide to adding other lists and how lists that need a login or limit downloads are handled.

## [0.17.0] - 2026-12-21

### Added
- **Vetter IP list as the default review list.** `vetter_review_blocklist_urls` now defaults to the free [Vetter](https://vetter.sh) 7-day list, addresses seen attacking real servers and websites in the last 7 days, rebuilt hourly. Matching sign-ups go to the review queue. Forums that never changed this setting get the list after updating (it is used only when IP lists are enabled); forums with their own review lists keep them unchanged.
- **Addresses and ranges on the Status tab.** Each list shows how many addresses it holds and how many ranges they merge into, for example "10,000 addresses (7,657 ranges)", so the count matches what the list publisher states. Lists downloaded before this version show the range count until their next download.
- **Vetter row in the sign-up details.** Vetter now has its own source and its own row, right after AbuseIPDB: "Listed: seen 3,682 times · bot, waf, wordpress · last seen 10h ago" or "Not listed". Listed-or-not comes from the downloaded list, so it works even if vetter.sh is unreachable; for a listed IP only, the public Vetter lookup adds the details (5-second timeout, cached for 6 hours, fails open). When the Vetter list catches a sign-up, the reason reads "Vetter: seen attacking (…)", and "Checked" shows "Vetter ✓". The IP pop-up has a Vetter line and link too.
- The Vetter list on the Status tab links to its website, and the README has a section about it, with links to [vetter.sh](https://vetter.sh) and [github.com/vetter-sh/vetter](https://github.com/vetter-sh/vetter).

### Changed
- **Clearer source rows.** The AbuseIPDB, Vetter and StopForumSpam rows now say what the check found ("Score 0%, no reports", "Not listed", "IP listed 3 times, confidence 40%") and link to "See current status", since the result can change after sign-up.
- The IP lists setting says that a sign-up IP found on the Vetter list is sent to vetter.sh for details, and that removing the Vetter URL stops it.

## [0.16.0] - 2026-12-18

### Changed
- **IP lists respect provider rate limits.** CrowdSec's free plan allows one download per integration every 24 hours, and Vetter could pull a list again sooner (after any edit on the IP lists tab, or when the daily job ran early), which got HTTP 429. Each list is now downloaded only when it is due: at most once every 24 hours (plus 10 minutes), checked hourly. Adding a list downloads only that list.
- **HTTP 429 is "rate limited", not an error.** Vetter waits as long as the provider's Retry-After says (6 hours if it doesn't say, at most 2 days) and the Status tab shows the next try time.
- If a download fails, the previous copy of a list is now kept for 7 days instead of 3.

## [0.15.0] - 2026-12-17

### Fixed
- **Works on the latest Discourse again.** Discourse removed the Excon HTTP library on 2026-12-16 (latest / tests-passed), so every AbuseIPDB, StopForumSpam, blocklist and Cloudflare request failed with "uninitialized constant Excon". All outbound requests now go through Discourse's own `FinalDestination::HTTP` client, which also blocks internal addresses, enforces TLS verification and applies core's time and size limits. Works on both the ESR and latest.
- Credentials in a blocklist URL (`https://user:pass@host/...`, as CrowdSec raw IP lists use) are still sent as HTTP Basic auth, and are never shown in error messages.

## [0.14.0] - 2026-12-16

### Added
- **Reason for every flag:** the review note now starts with the rule that sent the sign-up to review, for example "Sent to review: data center or hosting IP, and data center sign-ups are set to be reviewed." or "Silenced and sent to review: AbuseIPDB score 90% reached the silence threshold (80%).". The Sign-ups tab shows the same reason as the first line of each row's details. Before, the note listed the facts but not which rule acted on them, which was confusing when every score was 0%. Sign-ups checked before this version have no reason line.

## [0.13.1] - 2026-12-15

### Changed
- AbuseIPDB reports no longer repeat AbuseIPDB's own score ("AbuseIPDB 65%") or its hosting flag in the comment; its report page already shows them. The findings line now only adds what other sources found, such as StopForumSpam or an IP list, and is left out when there's nothing to add.

### Fixed
- Cloudflare sync: IPs blocked with **Delete spammer** or **Reject → Delete and block** now reach the Cloudflare list within a minute. Before, they were only added by the daily sync, because Discourse creates the block and updates its counter in one step.

## [0.13.0] - 2026-12-15

### Added
- **Review outcomes on the Status tab:** how many flagged sign-ups staff approved, removed or haven't decided yet in the last 30 days, with advice on the settings once there are enough decisions (20). For example: many approvals suggest switching to Standard or raising the review thresholds; approved silenced members suggest raising the silence thresholds; almost no approvals suggest Aggressive could catch more.
- **Source status per sign-up:** each check records whether AbuseIPDB, StopForumSpam, the IP lists and the IP history answered, were cached, had no data yet or failed. A clean sign-up that a source couldn't check shows "⚠ … failed" on the Sign-ups tab, and the details list how each source went. The test box on the Status tab shows the same.
- `vetter_review_deleted_ips_days` (default 180): how far back the IP history check looks.

### Changed
- **IP history matches IPv6 by /64:** a sign-up from any address in the same /64 as an account staff deleted is sent to review, since one connection usually gets a whole /64. IPv4 still matches exactly. Addresses are compared as addresses, not text.
- "What happened" on the Sign-ups tab reads as a timeline: "→" between steps, "·" for things that happen together.

### Fixed
- On the Sign-ups tab, a sign-up from the last minute showed "just now" in the narrow When column, covering the ▸ button. It now shows "now".

## [0.12.0] - 2026-12-14

### Added
- **Challenge blocked IPs at Cloudflare** (`vetter_cloudflare_sync`, off by default, with its own Cloudflare tab). Vetter keeps a Cloudflare IP list in sync with the IPs staff block in Discourse. You create one WAF custom rule that uses the list (Managed Challenge recommended). Vetter only changes that list's items, with a token that can do nothing else.
  - Sends only the changes. Removes IPs when they are unblocked, expire or are rolled up into a /24 block. Checks again once a day.
  - Keeps IPs blocked or seen again in the last 90 days, newest first, up to 5,000 (fits within Cloudflare's Free plan).
  - Never adds IPs on your allowlist, your staff's IPs, or private and reserved addresses.
  - Won't change a list that contains entries it didn't add. Several forums can share one list.
  - If an automatic sync would remove most of this forum's items, it pauses until you click **Sync now**.
- Status tab: Cloudflare list state, **Sync now**, and **Clear list** while sync is off.

## [0.11.0] - 2026-12-14

First public beta.

### Changed
- Status tab: the preset in use keeps a ✓ while you preview another one, so the preview and the live setting are easy to tell apart.
- Sign-ups tab: the address bar follows the selected filter (e.g. `?filter=waiting`), so a filtered view can be bookmarked or shared.
- Status tab, Reports: consistent labels, and the recent reports list now sits directly under its description.
- The `vetter report blocked ips` description lists exactly what each report contains.

## [0.10.1] - 2026-12-14

### Changed
- Improved setting descriptions and documentation.

## [0.10.0] - 2026-12-14

### Added
- **Report confirmed spammers to StopForumSpam** (`vetter_report_stopforumspam`, off by default, with `vetter_stopforumspam_api_key`). Sent only when staff delete an account and block its IP (Delete spammer, or Reject → Delete and block); StopForumSpam requires the username, email address and IP. The email is held in Redis for at most 15 minutes for the report and never stored by the plugin; staff logs record only the IP and username. One report per account.
- Status tab: StopForumSpam report counts. Sign-ups details: "reported to StopForumSpam".

### Changed
- The README is marked **Beta**, with screenshots and early results.
- README: privacy policy text you can copy, and a "local-only mode" (which settings to turn off so no member data is sent to other services).

## [0.9.1] - 2026-12-14

### Added
- **Preset picker on the Status tab:** choose Standard or Aggressive, see exactly which values would change (highlighted) before applying, then apply without reloading the page. The `vetter preset` dropdown on the Settings tab still works too.

### Changed
- The `vetter preset` setting description now says clearly to reload the page after saving.

## [0.9.0] - 2026-12-14

### Added
- **Presets** (`vetter_preset`): **standard** (default: AbuseIPDB 20 / 80, StopForumSpam 30 / 80), **aggressive** (AbuseIPDB 2 / 40, StopForumSpam 5 / 40, data center sign-ups sent to review, invited users vetted) and **custom**. Choosing a preset fills in the thresholds; changing any of them by hand switches to custom. The Status tab shows the current preset.

- **Review queue:** flagged sign-ups get a note from the system user with the exact reasons (e.g. "Vetter: AbuseIPDB 21% from 5 reports (Web Spam, Brute-Force) · Network: Fixed Line ISP · Verizon Business · US"), so moderators can decide without leaving the review item.
- **Open in Vetter** button below the "Add note" button on review items Vetter flagged. Admins only; it opens that user's row on the Sign-ups tab with details open.
- Status tab: how many IPs Discourse has blocked, when unused blocks expire (Discourse's `max age unmatched ips`) and the /24 roll-up, with links.
- The Sign-ups tab accepts `?filter=` and `?user=` in its address.

### Changed
- The review reason no longer points to the admin page in plain text; the exact reasons are in the note.
- New default thresholds (the standard preset): AbuseIPDB 20 / 80 (was 10 / 75), StopForumSpam 30 / 80 (was 25 / 75).

### Upgrading from 0.8.0
- **Your thresholds don't change.** A migration keeps the values you had (including old defaults you never changed) and sets the preset to custom. Pick standard or aggressive whenever you like.

## [0.8.0] - 2026-12-14

### Changed
- **Sign-ups tab is now one line per row, in fixed columns:** Result · User · Network · AbuseIPDB · IP · Why · When. Every pill, tag, score and button lines up in every row and every row has the same height, whatever the text; long text ends in "…" with the full text on hover.
- Result and state are merged into one status pill (e.g. "● Waiting · Review →", "✕ Rejected · blocked · reported ✓").
- The IP, provider, country and IP Lookup moved into a pop-up behind the **IP** button, so rows never grow.
- One reason label per row with "+N" for the rest.
- Click a row (or ▸) to open its details. Clean sign-ups are dimmed, and runs of three or more fold into one line.
- The StopForumSpam link moved from the IP column to the details (where it says whether the IP is listed).

## [0.7.0] - 2026-12-14

### Changed
- **Sign-ups tab redesign** (fewer clicks, shorter rows):
  - The AbuseIPDB score links straight to the IP's AbuseIPDB page, with report count and last report.
  - **Result** shows the current state: waiting for review (with a link), approved by, rejected, deleted, IP blocked and reported to AbuseIPDB.
  - **Why** shows short labels per source; ▸ details expands the full findings, report categories and what happened. Rows from earlier versions get short labels too.
  - After **Show**: copy button, IP Lookup and a StopForumSpam link.
  - Filter counts and a new **Waiting** filter.
- AbuseIPDB checks also record the report categories (e.g. Web Spam, Brute-Force) and when the IP was last reported.

### Added
- **Reports to AbuseIPDB** card on the Status tab: today, last 7 days, total and the most recent.
- Reports include what the plugin found about the IP at sign-up (`vetter_report_include_findings`, on by default).
- Optional moderator note in reports (`vetter_report_include_reject_reason`, off by default): the reject reason from the review queue, with emails, links and @usernames removed.

### Upgrading from 0.6.0
- A migration adds four columns to `discourse_vetter_checks`.
- Reports now include the plugin's IP findings. Turn off `vetter report include findings` to keep only the fixed comment.

## [0.6.0] - 2026-12-13

### Added
- **Data center IPs** (`vetter_review_datacenter_ips`, off by default): sends sign-ups from data center or hosting IPs, as classed by AbuseIPDB, to the review queue whatever their score. Review only, because some real people sign up from a VPS or VPN.
- **IP history** (`vetter_review_deleted_ips`, on by default): sends a sign-up to the review queue when its IP was used by an account that staff deleted in the last 180 days. Automatic clean-ups of abandoned accounts don't count. Uses Discourse's own logs, so it also covers deletions from before the plugin was installed.
- The Sign-ups tab and the test box show each IP's network type, provider and country.
- IPs on the Sign-ups tab are hidden until you click **Show** or **Show all IPs**. A shown IP has Discourse's **IP Lookup** button next to it (location and other accounts on that IP).

### Fixed
- Changing the IP list URLs could download only the old lists, because the download sometimes ran before the background worker saw the new setting. It now waits a few seconds.
- Long IPv6 addresses made the Sign-ups table too wide.
- When a low AbuseIPDB score already sent a sign-up to review, the data center reason is now shown as well.

### Upgrading from 0.5.0
- A migration adds three columns to `discourse_vetter_checks`. IP history is on after upgrading; turn off `vetter review deleted ips` if you don't want it.

## [0.5.0] - 2026-12-12

### Added
- **Sign-ups tab:** every checked sign-up, newest first, including clean ones, with IP, AbuseIPDB score, result, outcome and the reasons. Links to the user and their review item; filter by all, flagged, review or silence. Rows are kept for 180 days, even after the account is deleted.
- **Status tab:** mode (off, dry run or live), last 7 days' numbers, AbuseIPDB checks left today, and each IP list's size, last download and last error.
- **Test an IP or email** box on the Status tab. Runs the same checks as a sign-up without recording or affecting anything.

### Upgrading from 0.4.0
- A new table, `discourse_vetter_checks`, is created. Checks made by earlier versions are copied into it (their outcome shows as "checked before 0.5.0").

## [0.4.0] - 2026-12-12

### Changed
- **Clearer admin page.** Settings are grouped into tabs on Admin → Plugins → Vetter: AbuseIPDB, StopForumSpam, IP lists and Reporting (the Settings tab still lists everything).
- Tiers are now called **review** (review queue only) and **silence** (silence + review queue), matching Discourse's own terms.
- Plain-language setting descriptions.
- AbuseIPDB is on whenever an API key is set; the separate on/off switch is gone.

### Upgrading from 0.3.0
- Settings are renamed and **existing values are carried over automatically** by a migration (for example `vetter_abuseipdb_screen_threshold` → `vetter_abuseipdb_review_score`, `vetter_blocklist_urls` → `vetter_silence_blocklist_urls`, `vetter_abuseipdb_report_blocked_ips` → `vetter_report_blocked_ips`). If AbuseIPDB had been switched off, its key is removed so it stays off.

## [0.3.0] - 2026-12-12

### Changed
- **Two tiers instead of one action.** Screen tier (review queue only, user can still post) and block tier (silence + review queue). Thresholds per source: AbuseIPDB 10 / 75, StopForumSpam 25 / 75. Blocklists are split into block-tier lists (`vetter_blocklist_urls`, Spamhaus DROP by default) and screen-tier lists (`vetter_screen_blocklist_urls`, for broader lists such as CrowdSec or FireHOL). The strongest matching tier wins.
- **Dry run** replaces the old `log` action and is on by default.
- Staff logs and match details now show the tier, e.g. `AbuseIPDB (screen): score 20%`.
- Documented CrowdSec Raw IP List setup (free plan: one download per 24 hours). Blocklist URLs with credentials are sent as HTTP Basic auth.

### Upgrading from 0.2.0
- `vetter_action`, `vetter_abuseipdb_score_threshold` and `vetter_stopforumspam_confidence_threshold` are replaced by `vetter_dry_run` and the new screen/block thresholds. Dry run is on after upgrading, so nothing is blocked until you turn it off.

## [0.2.0] - 2026-12-12

First public release.

### Sources
- **AbuseIPDB:** checks each sign-up IP's abuse confidence score (default threshold 75), with per-IP caching.
- **StopForumSpam:** checks the sign-up email (sent only as an MD5 hash) and IP. No API key needed.
- **IP blocklists:** downloads lists daily (Spamhaus DROP IPv4 and IPv6 by default; also CrowdSec raw IP lists, FireHOL or any IP/CIDR list) and checks sign-ups locally.

### Actions
- `log` (record only), `review` (silence and add to the review queue; approving lifts the silence) and `silence`.
- Staff action logs and review notes name the source that matched and why.

### Reporting
- Optionally reports IPs that staff block (Delete spammer, Screened IPs) to AbuseIPDB. Requires a verified AbuseIPDB account.

### Safety
- Runs in a background job and fails open: if a source is down or out of quota, nobody is blocked.
- Blocklist URLs must be public http(s); internal addresses are refused. Downloads stop at 20 MB. Credentials and query strings in URLs are hidden in logs.
- Skips staff, bots, staged users, invited users (optional), private addresses and an allowlist.

Requires Discourse 2026.7 or later.
