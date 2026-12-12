# discourse-vetter

A Discourse plugin that vets every new sign-up against several spam and abuse sources, and can report spammer IPs back to AbuseIPDB.

Spam accounts usually come from IP addresses and email addresses that other sites have already reported. discourse-vetter checks each new account in the background and, if any enabled source flags it, logs it, sends it to the review queue, or silences it. It works alongside Akismet, Discourse AI spam detection and the built-in new-user limits, and catches spammers at sign-up instead of after their first post.

> discourse-vetter uses AbuseIPDB, StopForumSpam, Spamhaus and any IP blocklist you configure. It is not affiliated with or endorsed by any of them.

## Sources

| Source | What it checks | Needs |
|---|---|---|
| **AbuseIPDB** | The sign-up IP's abuse confidence score (main check) | Free API key |
| **StopForumSpam** | The sign-up **email** (sent only as an MD5 hash) and IP against a database of known forum spammers | Nothing |
| **IP blocklists** | The sign-up IP against downloaded lists, refreshed daily and checked locally. Defaults to Spamhaus DROP; also works with CrowdSec "Raw IP List" URLs, FireHOL lists or any list with one IP or CIDR per line | Nothing |

Each source can be switched on or off. If any enabled source flags a sign-up, the configured action is taken, and the staff log and review note say exactly which source matched and why, for example `StopForumSpam: email listed 14 times, confidence 96%`.

## What it does

- **Vets every new sign-up** in a background job, so registration is never slowed down.
- **One action for all sources:**
  - `log`: record only. Does **not** stop anyone.
  - `review` (recommended): silence the account and add it to the review queue, where a moderator decides. Approving it lifts the silence; rejecting it deletes the account.
  - `silence`: silence the account without adding it to the review queue.
- **Reports blocked IPs** to AbuseIPDB when staff use **Delete spammer** or block a single IP under Screened IPs (optional, off by default).
- **Fails open.** If a source is down, slow or out of quota, nobody is blocked.
- **Saves quota** by caching AbuseIPDB results (24 hours by default). Blocklists cost no API calls at all.
- **Skips** staff, bots, staged users, invited users (optional), private and loopback addresses, and anything on your allowlist.

Flagged sign-ups are recorded in **Admin → Logs → Staff Actions** (custom type `vetter_check`). Successful AbuseIPDB reports are logged as `vetter_report`.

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
2. In **Admin → Plugins → Vetter → Settings**, paste the key into `vetter abuseipdb api key` and enable `vetter enabled`.
3. Optionally enable `vetter stopforumspam enabled` and `vetter blocklists enabled`.
4. Leave `vetter action` on **log** for a week or two and check the staff action logs to see who would have been caught.
5. **Then switch `vetter action` to `review` (recommended) or `silence`.** In `log` mode the plugin only records high-risk sign-ups; it does not stop them.

## Reporting spammers to AbuseIPDB

Turn on `vetter abuseipdb report blocked ips` to report an IP whenever staff block it.

**You need a verified AbuseIPDB account to submit reports.** AbuseIPDB rejects reports from unverified accounts; the plugin logs the error and carries on.

Verifying a domain you own under **Account → Webmasters** is also worth doing. It adds a ✓ to your reports, gives them more weight, and raises your daily limits from 1,000 to 3,000 checks and reports.

Reports are sent under categories 10 (Web Spam) and 12 (Blog Spam) with the comment `Forum spam account, blocked by staff.` No usernames, email addresses or post content are sent. Change both in the settings.

## Blocklists

`vetter blocklist urls` takes one URL per entry. Each list is downloaded once a day (and right away when you change the setting), stored as ranges, and checked locally on sign-up. If a download fails, the previous copy is kept for up to 3 days.

Only public `http`/`https` URLs are allowed (internal and private addresses are refused), and downloads stop at 20 MB.

Supported formats: one IP or CIDR per line (with `;`, `#` or `//` comments), and Spamhaus-style NDJSON (`{"cidr": "..."}` per line). URLs with credentials, such as CrowdSec raw IP lists (`https://user:password@...`), work, and credentials and query strings are never shown in logs.

Defaults: Spamhaus DROP for IPv4 and IPv6. Check each list's terms of use before enabling it.

## Settings

| Setting | Default | |
|---|---|---|
| `vetter_enabled` | off | Master switch |
| `vetter_action` | log | `log` (record only), `review` (silence + review queue) or `silence` |
| `vetter_skip_invited_users` | on | Don't vet invited users |
| `vetter_ip_allowlist` | | IPs or CIDR ranges to never check or report |
| `vetter_abuseipdb_enabled` | on | Use AbuseIPDB (needs a key) |
| `vetter_abuseipdb_api_key` | | Your API key (stored as a secret) |
| `vetter_abuseipdb_score_threshold` | 75 | Flag at or above this score |
| `vetter_abuseipdb_max_age_days` | 90 | Only count reports this recent |
| `vetter_abuseipdb_cache_hours` | 24 | Cache results per IP (0 = off) |
| `vetter_abuseipdb_report_blocked_ips` | off | Report IPs that staff block |
| `vetter_abuseipdb_report_categories` | 10, 12 | AbuseIPDB category IDs for reports |
| `vetter_abuseipdb_report_comment` | Forum spam account, blocked by staff. | Comment sent with reports |
| `vetter_stopforumspam_enabled` | off | Use StopForumSpam |
| `vetter_stopforumspam_check_email` | on | Check the email (MD5 hash only) |
| `vetter_stopforumspam_check_ip` | on | Check the IP |
| `vetter_stopforumspam_confidence_threshold` | 50 | Flag at or above this confidence |
| `vetter_blocklists_enabled` | off | Use IP blocklists |
| `vetter_blocklist_urls` | Spamhaus DROP v4 + v6 | Lists to download daily |

## API limits

Free AbuseIPDB accounts get 1,000 checks and 1,000 reports per day; verified webmasters get 3,000. StopForumSpam lookups are free. Blocklists cost one download per list per day.

## Privacy

This plugin sends the IP address of each new sign-up to AbuseIPDB and StopForumSpam (if enabled), and an MD5 hash of the email address to StopForumSpam (if enabled). If reporting is on, it also sends the IP addresses of blocked accounts to AbuseIPDB. Check results (the sign-up IP and which sources matched) are also stored locally in Discourse's staff action logs and the user's custom fields. Mention these services in your privacy policy as services you use for spam prevention.

## Development

Run the tests from a [Discourse development environment](https://meta.discourse.org/t/install-discourse-for-development-using-docker/102009):

```
LOAD_PLUGINS=1 bin/rspec plugins/discourse-vetter/spec
```

## Credits

Built by Hayden James, [consult.haydenjames.io](https://consult.haydenjames.io).

## License

MIT
