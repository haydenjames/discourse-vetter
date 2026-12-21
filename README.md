# discourse-vetter

> **Beta.** discourse-vetter runs in production on [LinuxCommunity.io](https://linuxcommunity.io) and is still being refined. It was tested privately for about a year before this public release, which is why the repository history is short. Feedback and bug reports are very welcome; see [Support](#support).

A Discourse plugin that vets every new sign-up against several spam and abuse sources, and reports confirmed spammers back to AbuseIPDB and StopForumSpam, so other communities are protected too. Optionally, it also keeps a Cloudflare IP list in sync with the IPs your staff block, so one Cloudflare rule can challenge them before they reach your forum.

![Sign-ups tab: every checked sign-up, one line each, with result, network, AbuseIPDB score and reason](docs/screenshots/sign-ups.png)

Spam accounts usually come from IP addresses and email addresses that other sites have already reported. discourse-vetter checks each new account in the background and, if any enabled source flags it, logs it, sends it to the review queue, or silences it. It works alongside Akismet, Discourse AI spam detection and the built-in new-user limits, and catches spammers at sign-up instead of after their first post.

> discourse-vetter uses AbuseIPDB, StopForumSpam, Spamhaus, Cloudflare and any IP blocklist you configure. It is not affiliated with or endorsed by any of them. The default review list, [Vetter](https://vetter.sh), is run by the same author.

## Early results

First 3 days on LinuxCommunity.io (December 2026, beta):

| | |
|---|---|
| Sign-ups checked | 31 |
| Flagged | 8 (6 review, 2 silence) |
| Confirmed spammers removed by staff | 6 |
| Real members flagged | 1, sent to review (could still post) and approved. **Nobody was silenced wrongly.** |
| Spammer IPs reported to AbuseIPDB | 10 |

These numbers will be updated as the plugin runs longer.

## Sources

| Source | What it checks | Needs |
|---|---|---|
| **AbuseIPDB** | The sign-up IP's abuse confidence score, and optionally whether it's a data center or hosting IP | Free API key |
| **StopForumSpam** | The sign-up **email** (sent only as an MD5 hash) and IP against a database of known forum spammers | Nothing |
| **IP blocklists** | The sign-up IP against downloaded lists, each refreshed about once a day and checked locally. Defaults to Spamhaus DROP (silence) and the [Vetter](https://vetter.sh) 7-day list (review); also works with CrowdSec "Raw IP List" URLs, FireHOL lists or any list with one IP or CIDR per line | Nothing |
| **IP history** | Whether the sign-up IP was used by an account that staff deleted in the last 180 days (configurable), from Discourse's own logs. IPv6 addresses match anywhere in the same /64 | Nothing |

Each source can be switched on or off. The staff log and review note say exactly which source matched, at which tier and why, for example `StopForumSpam (silence): email listed 14 times, confidence 96%`.

## What it does

- **Vets every new sign-up** in a background job, so registration is never slowed down.
- **Presets:** `vetter preset` on the Settings tab sets all thresholds at once. **Standard** (default) is AbuseIPDB 20 / 80 and StopForumSpam 30 / 80. **Aggressive** is AbuseIPDB 2 / 40 and StopForumSpam 5 / 40, sends data center sign-ups to review and vets invited users too. To use your own values, change the thresholds on the AbuseIPDB and StopForumSpam tabs: the preset then switches to **Custom** automatically. The Status tab also has a preset picker that shows what would change before you apply it.
- **Two tiers**, so borderline sign-ups get a look and high-risk ones are stopped:

  | Tier | AbuseIPDB score | StopForumSpam confidence | What happens |
  |---|---|---|---|
  | **Review** | ≥ 20 | ≥ 30 | Added to the **review queue**. The user can still post. |
  | **Silence** | ≥ 80 | ≥ 80 | **Silenced** and added to the review queue. Approving lifts the silence; rejecting deletes the account. |
  | IP list hit | | | Depends on the list: **silence lists** (Spamhaus DROP by default) or **review lists** (the Vetter 7-day list by default, and broader lists such as CrowdSec or FireHOL) |
  | IP history | | | **Review**: the IP was used by an account that staff deleted in the last 180 days (on by default; the number of days is a setting). For IPv6, any address in the same /64 counts, since one connection usually gets a whole /64. Discourse logs the deleted account's last-used IP, so a return from a different IP isn't matched. |
  | Data center IP | | | **Review**: AbuseIPDB classes the IP as data center or hosting, such as Vultr, DigitalOcean or AWS (off by default) |

  Numbers shown are the Standard preset. If several sources match, the strongest tier wins. All thresholds are settings.
- **Dry run** (on by default): records which tier each sign-up would have hit, and does nothing else. Use it for a week or two, then turn it off.
- **Reports blocked IPs** to AbuseIPDB when staff use **Delete spammer** or block a single IP under Screened IPs (optional, off by default).
- **Challenges blocked IPs at Cloudflare** (optional, off by default): keeps a Cloudflare IP list in sync with your blocked IPs, so one Managed Challenge rule can challenge them. See [Challenging blocked IPs at Cloudflare](#challenging-blocked-ips-at-cloudflare).
- **Fails open.** If a source is down, slow or out of quota, nobody is blocked.
- **Saves quota** by caching AbuseIPDB results (24 hours by default). Blocklists cost no API calls at all.
- **Skips** staff, bots, staged users, invited users (optional), private and loopback addresses, and anything on your allowlist.

## Admin page

**Admin → Plugins → Vetter** has these tabs:

- **Sign-ups**: every sign-up the plugin has checked, newest first, one line each. Rows are kept for 180 days, even after the account is deleted (for example with **Delete spammer**).
  - **Status** pill: the result and current state in one, e.g. *● Waiting · Review →* (links to the review item), *✓ Approved by …*, *✕ Rejected · blocked · reported ✓*, *✓ Clean*.
  - **Network & AbuseIPDB**: the network type (Data center, Fixed line, Mobile, …), the AbuseIPDB score linking straight to the IP's AbuseIPDB page, and the report count. The IP itself is hidden behind an **IP** button that opens a small pop-up with the IP, a copy button, Discourse's **IP Lookup**, the provider and the country.
  - **Why**: the main reason as a short label (e.g. `SFS IP 17× · 79%`, `Hosting Vultr`, `AbuseIPDB Web Spam · Brute-Force`), with "+N" when there are more.
  - Click a row (or ▸) for the full findings, report categories, a StopForumSpam check link and what happened.
  - Clean sign-ups are dimmed, and runs of three or more fold into one line ("▸ 7 clean sign-ups") that opens on click.
  - If a source couldn't be reached during a check (Vetter fails open), a clean row says so in red, e.g. "⚠ StopForumSpam failed". The details show how each source's check went ("Checked: AbuseIPDB ✓ (cached) · StopForumSpam ✓ · IP lists ✓ · IP history ✓") and "What happened" as a timeline: "silenced and queued for review → rejected by … → account deleted · IP blocked → reported to AbuseIPDB".
  - Filters with counts: all, flagged, review, silence and **waiting** (flagged and not yet approved or rejected). The address bar follows the filter, so a view such as `?filter=waiting` can be bookmarked.
- **Status**: whether the plugin is off, in dry run or live; sign-ups checked and flagged in the last 7 days; **review outcomes** for the last 30 days (how many flagged sign-ups staff approved or removed) with advice on the settings, for example to switch to Standard if many flagged members turn out to be real; AbuseIPDB checks left today; reports sent to AbuseIPDB (today, 7 days, total, and the most recent); and, for each IP list, its number of entries, when it was last downloaded and any download error.
- **Test an IP or email** (on the Status tab): runs the same checks as a sign-up and shows the result. Nothing is recorded and nobody is affected. AbuseIPDB lookups count towards your daily quota.
- **AbuseIPDB**, **StopForumSpam**, **IP lists**, **Reporting** and **Cloudflare**: the settings for each part. **Settings** lists everything.

In the **review queue**, each sign-up Vetter flagged has a note that starts with the rule that sent it there, for example "Sent to review: data center or hosting IP, and data center sign-ups are set to be reviewed.", followed by the facts behind it, so moderators can decide right there. The Sign-ups tab shows the same reason at the top of each row's details. Admins also get an **Open in Vetter** button below "Add note" that opens that user's row on the Sign-ups tab.

Blocked IPs are handled by Discourse itself: a blocked IP is removed after `max age unmatched ips` days (365 by default) without a new attempt, and 5 or more blocked IPs in the same /24 are merged into a range block. The Status tab shows the current count and links to both.

Flagged sign-ups are also recorded in **Admin → Logs → Staff Actions** (custom type `vetter_check`). Successful AbuseIPDB reports are logged as `vetter_report`.

## Screenshots

**IP pop-up:** the IP stays hidden until you open it; then it shows the provider, country, AbuseIPDB details and Discourse's IP Lookup.

![IP pop-up on the Sign-ups tab](docs/screenshots/ip-popup.png)

**Review queue:** flagged sign-ups get a note with the exact reasons, so moderators can decide right there. Admins also get an "Open in Vetter" button.

![Review item with the Vetter note and Open in Vetter button](docs/screenshots/review-item.png)

**Status tab:** mode, preset picker (shows what would change before applying), sources, IP list downloads, reports to AbuseIPDB, blocked IPs and a test box.

![Status tab with the preset picker](docs/screenshots/status.png)

Screenshots use example data.

## Example

A real sign-up caught on a live forum in dry run, as recorded in **Admin → Logs → Staff Actions** (`vetter_check`). Username and IP are redacted:

```
username: [redacted]
ip: 193.93.x.x
tier: silence
outcome: dry run: would silence and queue for review
matches: StopForumSpam (silence): email listed 24 times, confidence 84%, last seen 2026-12-12 06:44:02
       | StopForumSpam (silence): IP listed 17 times, confidence 79%, last seen 2026-12-12 15:42:23
```

The email had been reported 24 times on other forums, and the IP was last reported an hour before this sign-up. With dry run off, this account would have been silenced and sent to the review queue before it could post.

## Performance

- **Browsing: no effect.** The plugin runs no server code on page loads. Its admin page code and styles load only for admins; everyone else gets just a few lines that register the admin tabs and exit. The only other addition is one extra field in the data the admin user page receives.
- **Signing up: no added delay.** When someone registers, Discourse saves the account and the plugin only queues a background job (a single Redis write, well under a millisecond). The new member sees the same speed as before; all checks run afterwards in the background.
- **The background check:** up to two web requests (AbuseIPDB and StopForumSpam, typically 0.1–0.3 s each, 5 s timeout), with AbuseIPDB results cached per IP. Blocklists cost no web requests: they are checked in memory with a binary search, in microseconds.
- **Once a day:** each blocklist is downloaded, merged and stored. Spamhaus DROP is about 100 KB.
- **Memory and storage:** a few hundred KB per Sidekiq process for cached blocklists, and well under 1 MB in Redis for typical lists. One small database row per checked sign-up, deleted after 180 days.
- **Sign-up floods:** during a large bot sign-up wave, each check can hold a Sidekiq worker for up to about 10 seconds if a lookup service is slow. The timeouts and the IP cache limit this, and if your AbuseIPDB daily quota runs out the plugin fails open while StopForumSpam and blocklists keep working.

## Installation

Follow the [standard plugin install guide](https://meta.discourse.org/t/install-plugins-on-a-self-hosted-site/19157). Add to `app.yml`:

```yaml
hooks:
  after_code:
    - exec:
        cd: $home/plugins
        cmd:
          - git clone https://github.com/haydenjames/discourse-vetter.git
```

Then rebuild: `./launcher rebuild app`.

## Setup

1. Create an AbuseIPDB API key at **abuseipdb.com → Account → API → Keys**. A separate key just for your forum makes it easy to revoke.
2. Go to **Admin → Plugins → Vetter** (see [Admin page](#admin-page)).
3. On the **AbuseIPDB** tab, paste the key into `vetter abuseipdb api key` (AbuseIPDB checks are on whenever a key is set). Then enable `vetter enabled` on the Settings tab.
4. Optionally enable StopForumSpam and IP lists on their tabs.
5. Leave `vetter dry run` on for a week or two and check the **Sign-ups** tab to see who would have been sent to review or silenced. It also shows the AbuseIPDB score of every checked sign-up, so you can see your real score spread. Use **Status → Test an IP or email** to try known addresses.
6. Adjust the thresholds if needed, then **turn `vetter dry run` off.** In dry run the plugin only records sign-ups; it does not stop anyone.

## Reporting spammers to AbuseIPDB

On the **Reporting** tab, turn on `vetter report blocked ips` to report an IP whenever staff block it.

**You need a verified AbuseIPDB account to submit reports.** AbuseIPDB rejects reports from unverified accounts; the plugin logs the error and carries on.

Verifying a domain you own under **Account → Webmasters** is also worth doing. It adds a ✓ to your reports, gives them more weight, and raises your daily limits from 1,000 to 3,000 checks and reports.

Reports are sent under categories 10 (Web Spam) and 12 (Blog Spam) with the comment `Forum spam account, blocked by staff.`, followed by what the plugin found at sign-up that AbuseIPDB doesn't already know, for example `Flagged at sign-up: SFS IP 17× · 79%, Spamhaus DROP.` Only findings about the IP are included, never the email address. AbuseIPDB's own score isn't repeated, since its report page already shows it. Reports are sent about 30 seconds after the block.

Optionally (`vetter report include reject reason`, off by default) the reason a moderator typed when rejecting the account in the review queue is added as `Moderator note: …`. Reports are public on AbuseIPDB, so email addresses, links and @usernames are removed from the note automatically, and it is cut to 300 characters. AbuseIPDB reports can't be edited afterwards, only deleted.

No usernames, email addresses or post content are sent.

### Reporting to StopForumSpam

Optionally (`vetter report stopforumspam`, off by default) confirmed spammers are also reported to [StopForumSpam](https://www.stopforumspam.com), the database other forums check at sign-up. Each report adds to the spammer's record there, so the next forum they try is warned.

- **Only confirmed spammers:** a report is sent only when staff delete an account **and** block its IP (Delete spammer, or Reject → Delete and block in the review queue). Never automatically, never for a plain delete.
- **StopForumSpam requires the username, email address and IP** together, and its database is public. Mention this in your privacy policy before turning it on.
- The plugin doesn't store the email: when staff delete the account it holds the username, email and IP in Redis for up to 15 minutes, just long enough to send the report, and sends it once even if two IPs are blocked. Staff logs record only the IP and username.
- Needs a free StopForumSpam API key (`vetter stopforumspam api key`); checks don't need one, only reporting does. StopForumSpam only gives API keys to members of its forum:
  1. **Create Account** at [stopforumspam.com](https://www.stopforumspam.com) (this registers you on their forum), then log in.
  2. Go to **User Panel → Get API Key** ([stopforumspam.com/signup](https://www.stopforumspam.com/signup)). Enter your name and your forum's website, then click **I accept the rules**. The key is shown on screen and emailed to you.
  3. Your keys are always listed under **User Panel → API Keys** ([stopforumspam.com/keys](https://www.stopforumspam.com/keys)). Paste the key into `vetter stopforumspam api key` on the Reporting tab, and tick `vetter report stopforumspam` to turn reporting on.
- On the same sign-up page you can ask to have your site listed on StopForumSpam's [contributors page](https://www.stopforumspam.com/contributors).
- By using an API key you agree to StopForumSpam's rules: only submit real spammers, never people you just don't like. Vetter only reports accounts that your staff delete and block.

## Challenging blocked IPs at Cloudflare

For sites behind Cloudflare, Vetter can keep a **Cloudflare IP list** in sync with the IPs your staff block (`vetter cloudflare sync`, off by default). One Cloudflare rule then challenges those IPs before they reach your forum, not only when they try to sign up.

- Vetter only changes the **items in one list**. It never creates or edits your Cloudflare rules, and its token has no permission to do so.
- It adds IPs that Discourse blocks (Delete spammer, Reject → Delete and block, or Screened IPs). It removes them when Discourse unblocks them, when the block expires, or when Discourse merges them into a /24 range block.
- Vetter keeps only IPs blocked or seen again in the last 90 days (`vetter cloudflare max age days`), newest first, up to 5,000 (`vetter cloudflare max items`).
- Vetter never adds IPs on your allowlist, the IPs your staff last used, or private and reserved addresses.

**Use Managed Challenge, not Block.** Spammers often use IPs that real people share (mobile networks, VPNs). A challenge lets a real person through, usually without them noticing or with one checkbox. A block would stop them from reading the forum at all.

### Setup

1. **Create the list.** In the Cloudflare dashboard, open your account (not a site) and go to **Settings → Configurations → Lists → Create new list**. Name it `vetter_blocked`, type **IP**. Use this list only for Vetter. If it contains entries that Vetter didn't add (on this or another forum), Vetter won't change it.
2. **Create the token.** Go to **My Profile → API Tokens → Create Token**. Under Policies choose **Start from scratch → Start with an Account policy**, pick your account, search for **Filter Lists** and tick **Edit** for **Account Filter Lists**. Add nothing else. Copy the token.
3. **Fill in the Cloudflare tab** in Vetter: the token, your **Account ID** (on your account's home page in Cloudflare), and the list name if you chose another one. Then tick `vetter cloudflare sync`.
4. **Check the list.** On **Status**, the Reports card shows "Cloudflare: List vetter_blocked: N IPs, synced …". Open the list in Cloudflare and check the IPs are there, each with the comment `discourse-vetter:<your forum>`.
5. **Create the rule.** In your site (zone), go to **Security → WAF → Custom rules → Create rule** (in the newer dashboard: **Security → Security rules → Create rule → Custom rules**). Use the expression `(ip.src in $vetter_blocked)` and choose the action **Managed Challenge**. Cloudflare runs rules from top to bottom, and a challenge stops the check. So put this rule **below** any rules that skip security for trusted services (webhooks, uptime monitors).

### Good to know

- **Plans:** Cloudflare's Free plan includes 1 custom list with up to 10,000 items, and 5 custom rules. Vetter uses that one list and one rule.
- **Several forums** can share one list. Each forum adds and removes only its own items. Keep the total of their `max items` settings under 10,000.
- **Your origin must accept web traffic from Cloudflare only.** Otherwise a bot that knows your server's IP address can bypass Cloudflare, and the list won't stop it.
- **Syncing:** Vetter syncs about a minute after an IP is blocked or unblocked, and once a day as a safety net. You can also click **Sync now** on the Status tab. Only the changes are sent.
- **Safety brake:** if an automatic sync would remove more than half of this forum's items (and more than 100), it pauses and waits for you to click **Sync now**. Until then, the old entries stay in the list and are still challenged.
- **Turning sync off** leaves the list as it is. To remove this forum's items, use **Clear list** on the Status tab (shown while sync is off).
- Cloudflare errors never affect sign-ups or Discourse's own blocks. You'll see them on the Status tab.

## Blocklists

On the **IP lists** tab there are two list settings: `vetter silence blocklist urls` (Spamhaus DROP by default, which lists criminal networks) and `vetter review blocklist urls` (the [Vetter](https://vetter.sh) 7-day list by default, and broader lists such as CrowdSec raw IP lists or FireHOL). Each takes one URL per entry. Each list is downloaded about once a day (at most once every 24 hours; a list you add is downloaded right away), stored as ranges, and checked locally on sign-up. Editing the setting only downloads lists you added, not every list again. If a download fails, the previous copy is kept for up to 7 days.

Only public `http`/`https` URLs are allowed (internal and private addresses are refused), and downloads stop at 20 MB. Redirects are not followed, so use the list's direct URL.

Supported formats: one IP or CIDR per line (with `;`, `#` or `//` comments), and Spamhaus-style NDJSON (`{"cidr": "..."}` per line). URLs with credentials, such as CrowdSec raw IP lists (`https://user:password@...`), work, and credentials and query strings are never shown in logs.

Defaults: Spamhaus DROP for IPv4 and IPv6 (silence), and the Vetter 7-day list (review). Check each list's terms of use before enabling it.

The Status tab shows each list's size as addresses and ranges, for example "10,000 addresses (7,657 ranges)": neighbouring addresses are merged into one range, so the range count is lower, but every address is still covered.

### The Vetter IP list

[Vetter](https://vetter.sh) publishes free IP blocklists built from attacks on real servers and websites: login brute-forcing, CMS and plugin exploit scans, SSH and mail attacks. The lists are rebuilt every hour. The 7-day list (`https://vetter.sh/lists/vetter-all-7d.txt`) holds addresses seen attacking in the last 7 days, and is the default review list. Matching sign-ups go to the review queue, so staff decide. Once it has proven itself on your forum (few flagged sign-ups approved on the Sign-ups tab), you can move it to `vetter silence blocklist urls`. Setup guides for firewalls and servers, and the list terms, are at [vetter.sh](https://vetter.sh); docs and issues at [github.com/vetter-sh/vetter](https://github.com/vetter-sh/vetter).

### Using CrowdSec lists

1. In the CrowdSec Console, go to **Blocklists → Integrations** and create a **Raw IP List** integration. Copy the endpoint, username and password: they are shown only once.
2. Subscribe the lists you want (for example *Firehol BotScout* and *CrowdSec Top Attackers Lite*) to that integration, not to your whole organization.
3. Add the URL to `vetter review blocklist urls` as `https://USERNAME:PASSWORD@admin.api.crowdsec.net/v1/integrations/ID/content`.

The password is never shown in logs or on the Status tab, but Discourse stores list settings as plain text and shows them to admins in the settings, so use an integration credential created just for this.

On CrowdSec's free plan an integration may be downloaded **once every 24 hours**; faster pulls get HTTP 429. The plugin downloads each list at most once every 24 hours. If a provider still answers 429, it keeps the previous copy and waits as long as the provider asks (6 hours if it doesn't say) before trying again; the Status tab shows when. Use one integration per forum, and don't point a test site at the same integration.

## Settings

| Tab | Setting | Default | |
|---|---|---|---|
| Settings | `vetter_enabled` | off | Master switch |
| Settings | `vetter_preset` | standard | standard, aggressive or custom; sets the thresholds below |
| Settings | `vetter_dry_run` | on | Record only, take no action |
| Settings | `vetter_skip_invited_users` | on | Don't vet invited users |
| Settings | `vetter_ip_allowlist` | | IPs or ranges to never check or report |
| Settings | `vetter_review_deleted_ips` | on | Review sign-ups whose IP was used by an account staff deleted recently (IPv6: same /64) |
| Settings | `vetter_review_deleted_ips_days` | 180 | How far back that check looks, in days |
| AbuseIPDB | `vetter_abuseipdb_api_key` | | Your API key (stored as a secret). Checks are on when set. |
| AbuseIPDB | `vetter_abuseipdb_review_score` | 20 | Review at or above this score |
| AbuseIPDB | `vetter_abuseipdb_silence_score` | 80 | Silence at or above this score |
| AbuseIPDB | `vetter_review_datacenter_ips` | off | Review sign-ups from data center or hosting IPs, whatever their score |
| AbuseIPDB | `vetter_abuseipdb_max_age_days` | 90 | Only count reports this recent |
| AbuseIPDB | `vetter_abuseipdb_cache_hours` | 24 | Cache results per IP (0 = off) |
| StopForumSpam | `vetter_stopforumspam_enabled` | off | Use StopForumSpam |
| StopForumSpam | `vetter_stopforumspam_check_email` | on | Check the email (MD5 hash only) |
| StopForumSpam | `vetter_stopforumspam_check_ip` | on | Check the IP |
| StopForumSpam | `vetter_stopforumspam_review_confidence` | 30 | Review at or above this confidence |
| StopForumSpam | `vetter_stopforumspam_silence_confidence` | 80 | Silence at or above this confidence |
| IP lists | `vetter_blocklists_enabled` | off | Use IP lists |
| IP lists | `vetter_silence_blocklist_urls` | Spamhaus DROP v4 + v6 | Silence-tier lists, downloaded daily |
| IP lists | `vetter_review_blocklist_urls` | Vetter 7-day list | Review-tier lists, downloaded daily |
| Reporting | `vetter_report_blocked_ips` | off | Report IPs that staff block to AbuseIPDB |
| Reporting | `vetter_report_categories` | 10, 12 | AbuseIPDB category IDs for reports |
| Reporting | `vetter_report_comment` | Forum spam account, blocked by staff. | Comment sent with reports |
| Reporting | `vetter_report_include_findings` | on | Add the plugin's IP findings to reports |
| Reporting | `vetter_report_include_reject_reason` | off | Add the moderator's reject reason (cleaned) to reports |
| Reporting | `vetter_report_stopforumspam` | off | Report deleted-and-blocked spammers to StopForumSpam (username, email, IP) |
| Reporting | `vetter_stopforumspam_api_key` | | Your StopForumSpam API key (stored as a secret), needed only for reporting |
| Cloudflare | `vetter_cloudflare_sync` | off | Keep a Cloudflare IP list in sync with blocked IPs |
| Cloudflare | `vetter_cloudflare_api_token` | | Token with only Account Filter Lists: Edit (stored as a secret) |
| Cloudflare | `vetter_cloudflare_account_id` | | Your Cloudflare account ID |
| Cloudflare | `vetter_cloudflare_list_name` | vetter_blocked | The Cloudflare IP list Vetter keeps up to date |
| Cloudflare | `vetter_cloudflare_max_age_days` | 90 | Only IPs blocked or seen again in this many days |
| Cloudflare | `vetter_cloudflare_max_items` | 5000 | Most IPs kept in the list, newest first |

## API limits

Free AbuseIPDB accounts get 1,000 checks and 1,000 reports per day; verified webmasters get 3,000. For IPs that have reports, the plugin also makes one call to AbuseIPDB's separate `reports` endpoint to get the report categories; if that limit is reached, categories are simply left out. StopForumSpam lookups are free. Blocklists cost one download per list per day.

## Privacy

This plugin sends the IP address of each new sign-up to AbuseIPDB and StopForumSpam (if enabled), and an MD5 hash of the email address to StopForumSpam (if enabled). If reporting is on, it also sends the IP addresses of blocked accounts to AbuseIPDB. If StopForumSpam reporting is on, it sends the **username, email address and IP** of accounts that staff delete and block to StopForumSpam, whose database is public. If Cloudflare sync is on, it sends the IPs that staff block to your own Cloudflare account. Check results (the sign-up IP, username, AbuseIPDB score and which sources matched) are also stored locally: in the plugin's own table for 180 days, in Discourse's staff action logs for flagged sign-ups, and in the user's custom fields. Mention these services in your privacy policy as services you use for spam prevention.

### Privacy policy text you can copy

A starting point for your privacy policy. Delete the lines for services you don't use, and check it fits your policy and local law (this is not legal advice).

> **Spam and abuse prevention**
>
> To protect our community from spam and abuse, we check new accounts against third-party abuse databases when you sign up:
>
> - **AbuseIPDB** (abuseipdb.com): we send the IP address you signed up from, to check its abuse history.
> - **StopForumSpam** (stopforumspam.com): we send the IP address you signed up from and a one-way hash (MD5) of your email address. Your email address itself is not sent.
>
> We keep the results of these checks with your account for up to 180 days. Accounts that look risky may be held for review by our moderators.
>
> If our staff confirm that an account is used for spam and remove it, we may report it to these services to help protect other websites:
>
> - to **AbuseIPDB**: the IP address used by the account;
> - to **StopForumSpam**: the account's username, email address and IP address. StopForumSpam's database is public.
>
> We do this based on our legitimate interest in keeping the community and other websites safe from spam and abuse. These services handle the data under their own privacy policies, available on their websites.

Which lines you need depends on your settings:

| You use | Keep these lines |
|---|---|
| An AbuseIPDB API key (checks, including the data center check) | AbuseIPDB check |
| `vetter stopforumspam enabled` | StopForumSpam check |
| `vetter report blocked ips` | Report to AbuseIPDB |
| `vetter report stopforumspam` | Report to StopForumSpam |

### Local-only mode: no third parties, no policy change

To use Vetter without sending any member data to other services, use these settings:

| Setting | Value | Why |
|---|---|---|
| `vetter abuseipdb api key` | empty | No IP checks with AbuseIPDB (this also turns off the data center check) |
| `vetter stopforumspam enabled` | off | No IP or email-hash checks with StopForumSpam |
| `vetter report blocked ips` | off | No reports to AbuseIPDB |
| `vetter report stopforumspam` | off | No reports to StopForumSpam |
| `vetter cloudflare sync` | off | No blocked IPs sent to Cloudflare (optional: Cloudflare already handles your traffic if you use it) |

What still works: **IP lists** (Spamhaus DROP, CrowdSec and others are downloaded to your server and checked there; nothing about your members is sent out), the **IP history** check, the review queue, silencing and the Sign-ups tab. The plugin still keeps its check results on your own server for 180 days, as Discourse does with IP addresses in general.

## Development

Run the tests from a [Discourse development environment](https://meta.discourse.org/t/install-discourse-for-development-using-docker/102009):

```
LOAD_PLUGINS=1 bin/rspec plugins/discourse-vetter/spec
```

## Support

Questions, bug reports and ideas: please post in the plugin's topic on [Meta Discourse](https://meta.discourse.org/t/discourse-vetter-vet-new-sign-ups-against-abuseipdb-stopforumspam-and-ip-blocklists/420019) or on [LinuxCommunity.io](https://linuxcommunity.io).

## Credits

Built by Hayden James ([hydn on LinuxCommunity.io](https://linuxcommunity.io/u/hydn)).

## License

MIT
