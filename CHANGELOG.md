# Changelog

All notable changes to discourse-vetter. Versions follow [Semantic Versioning](https://semver.org/): the version in `plugin.rb` matches the git tag.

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
