# discourse-abuseipdb

A Discourse plugin that checks new sign-ups against [AbuseIPDB](https://www.abuseipdb.com/) and can report spammer IPs back to it.

Spam accounts usually come from IP addresses that other sites have already reported. This plugin looks up each new account's sign-up IP and, if AbuseIPDB's confidence score is high, logs it, sends the account to the review queue, or silences it. It works alongside Akismet, Discourse AI spam detection and the built-in new-user limits, and catches spammers at sign-up instead of after their first post.

## What it does

- **Checks every new sign-up** in a background job, so registration is never slowed down.
- **Acts on high scores** (default threshold 75): `log` only, `review` (adds the account to the review queue), or `silence`.
- **Reports blocked IPs** to AbuseIPDB when staff use **Delete spammer** or block a single IP under Screened IPs (optional, off by default).
- **Fails open.** If AbuseIPDB is down, slow (5 second timeout) or your daily quota is used up, nobody is blocked.
- **Saves quota** by caching each IP's result (24 hours by default).
- **Skips** staff, bots, staged users, invited users (optional), private and loopback addresses, IP ranges, and anything on your allowlist.

Every flagged sign-up is recorded in **Admin → Logs → Staff Actions** (custom type `abuseipdb_check`) with the score, report count, ISP, usage type and country. Each successful report is logged as `abuseipdb_report`.

## Installation

Follow the [standard plugin install guide](https://meta.discourse.org/t/install-plugins-on-a-self-hosted-site/19157). Add to `app.yml`:

```yaml
hooks:
  after_code:
    - exec:
        cd: $home/plugins
        cmd:
          - git clone https://github.com/haydenjames/discourse-abuseipdb.git
```

Then rebuild: `./launcher rebuild app`.

## Setup

1. Create an API key at **abuseipdb.com → Account → API → Keys**. A separate key just for your forum makes it easy to revoke.
2. In **Admin → Plugins → discourse-abuseipdb → Settings**, paste the key into `abuseipdb api key` and enable `abuseipdb enabled`.
3. Leave `abuseipdb action` on **log** for a week or two and check the staff action logs to see who would have been caught.
4. **Then switch `abuseipdb action` to `review` or `silence`.** In `log` mode the plugin only records high-risk sign-ups; it does not stop them.

## Reporting spammers

Turn on `abuseipdb report blocked ips` to report an IP whenever staff block it.

**You need a verified AbuseIPDB account to submit reports.** AbuseIPDB rejects reports from unverified accounts; the plugin logs the error and carries on.

Verifying a domain you own under **Account → Webmasters** is also worth doing. It adds a ✓ to your reports, gives them more weight, and raises your daily limits from 1,000 to 3,000 checks and reports.

Reports are sent under categories 10 (Web Spam) and 12 (Blog Spam) with a short generic comment. No usernames, email addresses or post content are sent. Change both in the settings.

## Settings

| Setting | Default | |
|---|---|---|
| `abuseipdb_enabled` | off | Master switch |
| `abuseipdb_api_key` | | Your AbuseIPDB API key (stored as a secret) |
| `abuseipdb_check_signups` | on | Check new sign-ups |
| `abuseipdb_score_threshold` | 75 | Act at or above this confidence score |
| `abuseipdb_action` | log | `log`, `review` or `silence` |
| `abuseipdb_max_age_days` | 90 | Only count reports this recent |
| `abuseipdb_cache_hours` | 24 | Cache results per IP (0 = off) |
| `abuseipdb_skip_invited_users` | on | Don't check invited users |
| `abuseipdb_ip_allowlist` | | IPs or CIDR ranges to never check or report |
| `abuseipdb_report_blocked_ips` | off | Report IPs that staff block |
| `abuseipdb_report_categories` | 10, 12 | AbuseIPDB category IDs for reports |
| `abuseipdb_report_comment` | generic | Comment sent with reports |

## API limits

Free AbuseIPDB accounts get 1,000 checks and 1,000 reports per day; verified webmasters get 3,000. Most forums get far fewer sign-ups than that, and the cache reduces repeat lookups.

## Privacy

This plugin sends the IP address of each new sign-up to AbuseIPDB, and, if reporting is on, the IP addresses of blocked accounts. Mention AbuseIPDB in your privacy policy as a service you use for spam prevention.

## Development

Run the tests from a [Discourse development environment](https://meta.discourse.org/t/install-discourse-for-development-using-docker/102009):

```
bin/rspec plugins/discourse-abuseipdb/spec
```

## License

MIT
