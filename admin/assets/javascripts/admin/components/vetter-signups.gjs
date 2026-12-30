import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import IpLookup from "discourse/admin/components/ip-lookup";
import DMenu from "discourse/float-kit/components/d-menu";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import { clipboardCopy } from "discourse/lib/utilities";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

const FILTERS = ["all", "flagged", "review", "silence", "waiting"];
const MAX_CHIPS = 1;
// Runs of this many clean sign-ups (or more) fold into one line.
const FOLD_MIN = 3;

// AbuseIPDB usage types → short tag text and whether to highlight it.
const NETWORK_TYPES = {
  "Data Center/Web Hosting/Transit": ["data_center", true],
  "Fixed Line ISP": ["fixed_line", false],
  "Mobile ISP": ["mobile", false],
  "University/College/School": ["university", false],
  Commercial: ["commercial", false],
  "Content Delivery Network": ["cdn", true],
  "Search Engine Spider": ["crawler", true],
  Government: ["government", false],
  Military: ["military", false],
  Library: ["library", false],
  Organization: ["organization", false],
  Reserved: ["reserved", true],
};

export function networkTag(usageType) {
  if (!usageType) {
    return null;
  }
  const [key, flag] = NETWORK_TYPES[usageType] || [null, false];
  return {
    text: key
      ? i18n(`admin.vetter.network.${key}`)
      : usageType.split("/")[0],
    flag,
  };
}

// "Data Center/Web Hosting/Transit", "Vultr Holdings LLC", "US"
// → "Data Center · Vultr Holdings LLC · US"
// StopForumSpam results, also from records saved before findings had a source.
const isSfs = (f) => f.source === "StopForumSpam" || /^SFS /.test(f.label || "");

export function networkLabel(c) {
  let isp = c.isp;
  if (isp && c.country_code) {
    try {
      const name = new Intl.DisplayNames(["en"], { type: "region" }).of(
        c.country_code
      );
      if (name && isp.endsWith(`, ${name}`)) {
        isp = isp.slice(0, -(name.length + 2));
      }
    } catch {
      // unknown code: keep the ISP name as it is
    }
  }
  return [c.usage_type?.split("/")[0], isp, c.country_code]
    .filter(Boolean)
    .join(" · ");
}

export function abuseipdbUrl(ip) {
  return `https://www.abuseipdb.com/check/${encodeURIComponent(ip)}`;
}

// Opens the IP check on vetter.sh with the address filled in.
export function vetterUrl(ip) {
  return `https://vetter.sh/?ip=${encodeURIComponent(ip)}#check`;
}

export function sfsUrl(ip) {
  return `https://www.stopforumspam.com/ipcheck/${encodeURIComponent(ip)}`;
}

function minutesSince(value) {
  return Math.max(0, (Date.now() - new Date(value).getTime()) / 60000);
}

// "12m", "5h", "2d"
export function tinyAgo(value) {
  if (!value) {
    return null;
  }
  const mins = minutesSince(value);
  if (mins < 1) {
    return i18n("admin.vetter.tiny.now");
  }
  if (mins < 60) {
    return i18n("admin.vetter.tiny.minutes", { count: Math.round(mins) });
  }
  if (mins < 60 * 24) {
    return i18n("admin.vetter.tiny.hours", { count: Math.round(mins / 60) });
  }
  return i18n("admin.vetter.tiny.days", { count: Math.round(mins / 1440) });
}

// "12m ago", "5h ago", "2d ago"
export function shortAgo(value) {
  if (!value) {
    return null;
  }
  const mins = minutesSince(value);
  if (mins < 1) {
    return i18n("admin.vetter.ago.now");
  }
  if (mins < 60) {
    return i18n("admin.vetter.ago.minutes", { count: Math.round(mins) });
  }
  if (mins < 60 * 24) {
    return i18n("admin.vetter.ago.hours", { count: Math.round(mins / 60) });
  }
  return i18n("admin.vetter.ago.days", { count: Math.round(mins / 1440) });
}

// Findings recorded before 0.7.0 only exist as text, e.g.
// "StopForumSpam (silence): IP listed 17 times, confidence 79%, ..." (0.3.0+)
// or "StopForumSpam: IP listed 17 times, ..." (0.2.0). Turn them into the
// same short labels as new rows.
export function legacyFinding(text) {
  const found = text.match(/^(.+?)(?: \((\w+)\))?: (.*)$/);
  if (!found) {
    return { label: text, tier: "review", short: "", detail: text };
  }
  const [, source, tierRaw, detail] = found;
  const tier = ["block", "silence"].includes(tierRaw) ? "silence" : "review";
  let label = source;
  let short = detail;
  let link = null;
  let x;
  if (
    source === "StopForumSpam" &&
    (x = detail.match(/^(email|IP) listed (\d+) times, confidence (\d+)%/))
  ) {
    label = `SFS ${x[1]}`;
    short = `${x[2]}× · ${x[3]}%`;
    link = x[1] === "IP" ? "sfs_ip" : null;
  } else if (
    source === "AbuseIPDB" &&
    (x = detail.match(/^data center or hosting IP \(([^,)]+)/))
  ) {
    label = "Hosting";
    short = x[1];
    link = "abuseipdb";
  } else if (
    source === "AbuseIPDB" &&
    (x = detail.match(/^score (\d+)%, (\d+) reports/))
  ) {
    short = `${x[1]}% · ${x[2]} reports`;
    link = "abuseipdb";
  } else if (
    source === "Blocklist" &&
    (x = detail.match(/listed on https?:\/\/([^/]+)/))
  ) {
    const host = x[1];
    label = host.includes("spamhaus")
      ? "Spamhaus"
      : host.includes("crowdsec")
        ? "CrowdSec"
        : host;
    short = detail.includes("drop") ? "DROP" : "listed";
  } else if (source === "History" && (x = detail.match(/^IP used by (\S+),/))) {
    short = x[1];
  } else if (short.length > 40) {
    short = `${short.slice(0, 39)}…`;
  }
  return { source, label, tier, short, detail, link };
}

// Source names and check results for the "Checked" line, e.g.
// "AbuseIPDB ✓ (cached) · StopForumSpam ✗ failed · IP lists ✓".
const SOURCE_KEYS = [
  "abuseipdb",
  "vetter",
  "stopforumspam",
  "blocklists",
  "history",
];
const SOURCE_STATUSES = ["ok", "cached", "no_data", "failed"];

// "✓", "✓ (cached)", "✗ failed"… An unknown value is shown as is.
export function statusText(status) {
  return SOURCE_STATUSES.includes(status)
    ? i18n(`admin.vetter.sources.status_${status}`)
    : status;
}

function sourcesLine(sources) {
  if (!sources) {
    return null;
  }
  return SOURCE_KEYS.filter((key) => sources[key])
    .map((key) => `${i18n(`admin.vetter.sources.${key}`)} ${statusText(sources[key])}`)
    .join(" · ");
}

// Sources that failed, for a clean row that was not fully checked.
function failedSources(sources) {
  return SOURCE_KEYS.filter((key) => sources?.[key] === "failed").map((key) =>
    i18n(`admin.vetter.sources.${key}`)
  );
}

// The rules that sent a sign-up to review, e.g. "Data center or hosting IP,
// and data center sign-ups are set to be reviewed". Older checks have none.
function reasonLine(findings) {
  const reasons = [...new Set(findings.map((f) => f.reason).filter(Boolean))];
  if (!reasons.length) {
    return null;
  }
  const text = reasons.join(" · ");
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function findingsFor(c) {
  if (c.findings?.length) {
    return c.findings;
  }
  return (c.matches || []).map(legacyFinding);
}

// Sign-ups tab: one line per vetted sign-up, newest first. Details open
// underneath on click; the IP sits in a pop-up so rows never grow.
export default class VetterSignups extends Component {
  @service router;

  @tracked filter = "all";
  @tracked checks = [];
  @tracked total = 0;
  @tracked counts = {};
  @tracked thresholds = { review: 10, silence: 75 };
  @tracked loading = false;
  @tracked expanded = new Set();
  @tracked openGroups = new Set();
  @tracked copied = null;
  @tracked onlyUser = null;

  // Clicking anywhere on a row (except links, buttons and menus) opens its
  // details. Listens once on the table body; each row also has a ▸ button.
  rowClicks = modifier((element) => {
    const handler = (event) => {
      if (event.target.closest("a, button, .fk-d-menu, input")) {
        return;
      }
      const row = event.target.closest("tr[data-check-id]");
      if (row) {
        this.toggleRow(Number(row.dataset.checkId));
      }
    };
    element.addEventListener("click", handler);
    return () => element.removeEventListener("click", handler);
  });

  constructor() {
    super(...arguments);
    // Links from the review queue open a filter directly, e.g. ?filter=waiting.
    const wanted =
      this.args.initialFilter ||
      new URLSearchParams(window.location.search).get("filter");
    if (FILTERS.includes(wanted)) {
      this.filter = wanted;
    }
    // "Open in Vetter" from the review queue: just that user, details open.
    this.onlyUser =
      this.args.initialUser ||
      new URLSearchParams(window.location.search).get("user");
    this.load();
  }

  get filters() {
    return FILTERS.map((id) => ({
      id,
      label: i18n(`admin.vetter.signups_page.filter_${id}`),
      title: i18n(`admin.vetter.signups_page.filter_${id}_title`),
      count: this.counts[id] ?? "",
    }));
  }

  // Rows plus folded runs of clean sign-ups (only on the All filter).
  get items() {
    const rows = this.checks.map((c) => this.decorate(c));
    if (this.filter !== "all") {
      return rows;
    }
    const items = [];
    let run = [];
    const flush = () => {
      if (run.length >= FOLD_MIN && !this.openGroups.has(run[0].id)) {
        items.push({
          isGroup: true,
          key: run[0].id,
          label: i18n("admin.vetter.signups_page.clean_group", {
            count: run.length,
            newest: tinyAgo(run[0].created_at),
            oldest: tinyAgo(run[run.length - 1].created_at),
          }),
        });
      } else {
        items.push(...run);
      }
      run = [];
    };
    for (const row of rows) {
      if (row.tier) {
        flush();
        items.push(row);
      } else {
        run.push(row);
      }
    }
    flush();
    return items;
  }

  decorate(c) {
    const ip = c.ip_address;
    const findings = findingsFor(c).map((f) => ({
      ...f,
      url:
        ip && f.link === "abuseipdb"
          ? abuseipdbUrl(ip)
          : ip && f.link === "sfs_ip"
            ? sfsUrl(ip)
            : ip && f.link === "vetter"
              ? vetterUrl(ip)
              : null,
      tierClass: f.tier === "silence" ? "--silence" : "--review",
    }));
    const score = c.abuseipdb_score;

    return {
      ...c,
      userUrl: c.user_id
        ? getURL(`/admin/users/${c.user_id}/${c.username}`)
        : null,
      isClean: !c.tier,
      status: this.status(c),
      net: networkTag(c.usage_type),
      network: networkLabel(c),
      hasScore: score !== null && score !== undefined,
      scoreClass:
        score >= this.thresholds.silence
          ? "--high"
          : score >= this.thresholds.review
            ? "--mid"
            : "--low",
      abuseipdbUrl: ip ? abuseipdbUrl(ip) : null,
      sfsUrl: ip ? sfsUrl(ip) : null,
      vetterUrl: ip ? vetterUrl(ip) : null,
      vetterLine: this.vetterLine(c, findings),
      sfsLine: this.sfsLine(c, findings),
      reportsLine: this.reportsLine(c),
      chips: findings.slice(0, MAX_CHIPS),
      hiddenChips: Math.max(0, findings.length - MAX_CHIPS),
      abuseLine: this.abuseLine(c),
      // AbuseIPDB, Vetter and StopForumSpam (email and IP) have rows of their own.
      detailFindings: findings.filter(
        (f) =>
          f.label !== "AbuseIPDB" &&
          f.source !== "Vetter" &&
          !isSfs(f)
      ),
      reasonLine: reasonLine(findings),
      isExpanded: this.expanded.has(c.id),
      copied: this.copied === c.id,
      when: tinyAgo(c.created_at),
      whenTitle: new Date(c.created_at).toLocaleString(),
      history: this.historyLine(c),
      checkedLine: sourcesLine(c.sources),
      failedLabel: c.tier
        ? null
        : failedSources(c.sources).join(", ") || null,
      reviewUrl: c.state?.reviewable_id
        ? getURL(`/review/${c.state.reviewable_id}`)
        : null,
    };
  }

  // "Listed: seen 3,682 times · wordpress, bot · last seen 2h ago",
  // "Not listed", or null when this sign-up wasn't checked against Vetter.
  vetterLine(c, findings) {
    const t = (key, opts) => i18n(`admin.vetter.signups_page.${key}`, opts);
    const f = findings.find((x) => x.source === "Vetter");
    if (f) {
      const d = f.data || {};
      const parts = [];
      if (d.hits) {
        parts.push(t("vetter_hits", { count: d.hits.toLocaleString() }));
      }
      if (d.categories?.length) {
        parts.push(d.categories.join(", "));
      }
      const ago = d.last_seen ? shortAgo(d.last_seen) : null;
      if (ago) {
        parts.push(t("vetter_last_seen", { ago }));
      }
      return parts.length
        ? `${t("listed")}: ${parts.join(" · ")}`
        : t("listed");
    }
    const status = c.sources?.vetter;
    if (!status) {
      return null;
    }
    if (status === "no_data") {
      return statusText(status);
    }
    if (status === "failed") {
      return t("check_failed");
    }
    return t("not_listed");
  }

  // One line for StopForumSpam, email and IP together:
  // "Email listed 3×, 40%, last seen 1d ago · IP not listed". null for older
  // checks that don't record whether StopForumSpam was asked about the IP.
  sfsLine(c, findings) {
    const t = (key) => i18n(`admin.vetter.signups_page.${key}`);
    const short = (f) => {
      const m = (f.detail || "").match(
        /^(\w+) listed (\d+) times, confidence (\d+)%(?:, last seen (.+))?/
      );
      if (!m) {
        return f.detail;
      }
      const what = m[1].charAt(0).toUpperCase() + m[1].slice(1);
      const ago = m[4] ? shortAgo(m[4].replace(" ", "T") + "Z") : null;
      return `${what} listed ${m[2]}×, ${m[3]}%${ago ? `, last seen ${ago}` : ""}`;
    };
    const parts = findings
      .filter((x) => isSfs(x) && x.link !== "sfs_ip")
      .map(short);
    const ipFinding = findings.find((x) => x.link === "sfs_ip");
    const status = c.sources?.stopforumspam;
    if (ipFinding) {
      parts.push(short(ipFinding));
    } else if (status === "ok" || status === "cached") {
      parts.push(parts.length ? t("ip_not_listed") : t("not_listed"));
    } else if (status === "failed") {
      parts.push(t("check_failed"));
    }
    return parts.length ? parts.join(" · ") : null;
  }

  // "100%, 51 reports, last 1d ago · Web App Attack, Brute-Force"
  abuseLine(c) {
    const score = i18n("admin.vetter.signups_page.abuseipdb_detail", {
      score: c.abuseipdb_score,
    });
    const reports = this.reportsLine(c);
    const head = reports ? `${score}, ${reports}` : score;
    return c.abuseipdb_categories
      ? `${head} · ${c.abuseipdb_categories}`
      : head;
  }

  reportsLine(c) {
    if (c.abuseipdb_reports === 0) {
      return i18n("admin.vetter.signups_page.no_reports");
    }
    if (!c.abuseipdb_reports) {
      return null;
    }
    const reports = i18n("admin.vetter.signups_page.reports", {
      count: c.abuseipdb_reports,
    });
    const ago = shortAgo(c.abuseipdb_last_reported_at);
    return ago ? `${reports}, last ${ago}` : reports;
  }

  // One pill for result + current state: "● Waiting · Review →",
  // "✕ Rejected · blocked · reported ✓", "✓ Clean".
  status(c) {
    const s = c.state || {};
    const t = (key, opts) => i18n(`admin.vetter.state.${key}`, opts);

    if (!c.tier) {
      return { text: `✓ ${i18n("admin.vetter.clean")}`, cls: "--clean" };
    }
    if (c.dry_run) {
      return {
        text: t(c.tier === "silence" ? "dry_run_silence" : "dry_run_review"),
        cls: "--dry",
      };
    }
    if (s.review_status === "pending" && !s.deleted) {
      return {
        text: `● ${t(c.tier === "silence" ? "silenced_waiting" : "waiting")}`,
        cls: c.tier === "silence" ? "--silence" : "--waiting",
        link: true,
      };
    }

    let text;
    let cls = "--done";
    if (s.review_status === "approved") {
      text = `✓ ${
        s.decided_by
          ? t("approved_by", { username: s.decided_by })
          : t("approved")
      }`;
      cls = "--approved";
    } else if (s.review_status === "rejected") {
      text = `✕ ${t("rejected")}`;
    } else if (s.review_status === "ignored") {
      text = t("ignored");
    } else if (s.deleted) {
      text = `✕ ${t("deleted")}`;
    } else {
      text = `${i18n(`admin.vetter.tier_${c.tier}`)} · ${c.outcome}`;
      cls = c.tier === "silence" ? "--silence" : "--waiting";
    }
    if (s.blocked) {
      text += ` · ${t("blocked")}`;
    }
    if (s.reported || s.sfs_reported) {
      text += ` · ${t("reported")} ✓`;
    }
    return { text, cls };
  }

  // The full story, for the details row: stages in order, joined by "→";
  // things that happen together within a stage are joined by "·".
  historyLine(c) {
    const s = c.state || {};
    const t = (key, opts) => i18n(`admin.vetter.history.${key}`, opts);
    const decision =
      s.review_status && s.review_status !== "pending"
        ? s.decided_by
          ? t(`${s.review_status}_by`, { username: s.decided_by })
          : t(s.review_status)
        : null;
    const stages = [
      [c.outcome],
      [decision],
      [s.deleted && t("deleted"), s.blocked && t("blocked")],
      [s.reported && t("reported"), s.sfs_reported && t("sfs_reported")],
    ];
    return stages
      .map((stage) => stage.filter(Boolean).join(" · "))
      .filter(Boolean)
      .join(" → ");
  }

  get canLoadMore() {
    return this.checks.length < this.total;
  }

  @action
  async load(append = false) {
    this.loading = true;
    try {
      const result = await ajax(
        "/admin/plugins/discourse-vetter/api/checks.json",
        {
          data: {
            filter: this.filter,
            offset: append ? this.checks.length : 0,
            username: this.onlyUser || undefined,
          },
        }
      );
      this.checks = append ? [...this.checks, ...result.checks] : result.checks;
      if (this.onlyUser && !append) {
        this.expanded = new Set(this.checks.map((c) => c.id));
      }
      this.total = result.total;
      this.counts = result.counts || {};
      if (result.thresholds) {
        this.thresholds = result.thresholds;
      }
    } catch (e) {
      popupAjaxError(e);
    } finally {
      this.loading = false;
    }
  }

  @action
  setFilter(id) {
    this.filter = id;
    this.expanded = new Set();
    this.syncUrl();
    this.load();
  }

  // Keeps the address bar in step with the view, so a filtered list can be
  // bookmarked or shared. Replaces the history entry instead of adding one.
  syncUrl() {
    this.router.replaceWith({
      queryParams: {
        filter: this.filter === "all" ? null : this.filter,
        user: this.onlyUser || null,
      },
    });
  }

  @action
  toggleRow(id) {
    const next = new Set(this.expanded);
    if (next.has(id)) {
      next.delete(id);
    } else {
      next.add(id);
    }
    this.expanded = next;
  }

  @action
  showEveryone() {
    this.onlyUser = null;
    this.expanded = new Set();
    this.syncUrl();
    this.load();
  }

  @action
  openGroup(key) {
    this.openGroups = new Set([...this.openGroups, key]);
  }

  @action
  copyIp(row) {
    clipboardCopy(row.ip_address);
    this.copied = row.id;
  }

  @action
  loadMore() {
    this.load(true);
  }

  <template>
    <div class="vetter-signups-page admin-detail">
      <p class="vetter-intro">{{i18n "admin.vetter.signups_page.intro"}}</p>

      <div class="vetter-filters">
        {{#each this.filters as |f|}}
          <DButton
            @translatedLabel={{f.label}}
            @translatedTitle={{f.title}}
            @action={{fn this.setFilter f.id}}
            class={{if (eq f.id this.filter) "btn-primary" "btn-default"}}
          ><span class="vetter-count">{{f.count}}</span></DButton>
        {{/each}}
      </div>

      {{#if this.onlyUser}}
        <div class="vetter-only-user">
          {{i18n "admin.vetter.signups_page.only_user" username=this.onlyUser}}
          ·
          <DButton
            @label="admin.vetter.signups_page.show_everyone"
            @action={{this.showEveryone}}
            class="btn-link"
          />
        </div>
      {{/if}}

      {{#if this.items.length}}
        <div class="vetter-table-wrap">
          <table class="vetter-table vetter-compact">
            <thead>
              <tr>
                <th class="vetter-col-status">{{i18n
                    "admin.vetter.signups_page.result"
                  }}</th>
                <th class="vetter-col-user">{{i18n
                    "admin.vetter.signups_page.user"
                  }}</th>
                <th class="vetter-col-net">{{i18n
                    "admin.vetter.signups_page.network_short"
                  }}</th>
                <th class="vetter-col-score">AbuseIPDB</th>
                <th class="vetter-col-ip">{{i18n
                    "admin.vetter.signups_page.ip"
                  }}</th>
                <th class="vetter-col-why">{{i18n
                    "admin.vetter.signups_page.details"
                  }}</th>
                <th class="vetter-col-when">{{i18n
                    "admin.vetter.signups_page.when"
                  }}</th>
              </tr>
            </thead>
            <tbody {{this.rowClicks}}>
              {{#each this.items as |item|}}
                {{#if item.isGroup}}
                  <tr class="vetter-group">
                    <td colspan="7">
                      <button
                        type="button"
                        class="btn-link"
                        {{on "click" (fn this.openGroup item.key)}}
                      >▸ {{item.label}}</button>
                    </td>
                  </tr>
                {{else}}
                  <tr
                    class="vetter-row
                      {{if item.isClean '--clean'}}
                      {{if item.isExpanded '--expanded'}}"
                    data-check-id={{item.id}}
                  >
                    <td class="vetter-col-status">
                      {{#if item.status.link}}
                        <a
                          class="vetter-pill {{item.status.cls}}"
                          href={{item.reviewUrl}}
                          title={{item.history}}
                        >{{item.status.text}} · {{i18n
                            "admin.vetter.state.review_link"
                          }}</a>
                      {{else}}
                        <span
                          class="vetter-pill {{item.status.cls}}"
                          title={{item.history}}
                        >{{item.status.text}}</span>
                      {{/if}}
                    </td>
                    <td class="vetter-col-user">
                      {{#if item.userUrl}}
                        <a href={{item.userUrl}}>{{item.username}}</a>
                      {{else}}
                        <span class="vetter-deleted">{{item.username}}
                          ({{i18n "admin.vetter.signups_page.deleted"}})</span>
                      {{/if}}
                    </td>
                    <td class="vetter-col-net">
                      {{#if item.net}}
                        <span
                          class="vetter-net {{if item.net.flag '--flag'}}"
                          title={{item.network}}
                        >{{item.net.text}}</span>
                      {{/if}}
                    </td>
                    <td class="vetter-col-score">
                      {{#if item.hasScore}}
                        {{#if item.abuseipdbUrl}}
                          <a
                            class="vetter-score {{item.scoreClass}}"
                            href={{item.abuseipdbUrl}}
                            target="_blank"
                            rel="noopener noreferrer"
                            title={{if
                              item.reportsLine
                              item.reportsLine
                              (i18n "admin.vetter.signups_page.open_abuseipdb")
                            }}
                          >{{item.abuseipdb_score}}%
                            {{dIcon "up-right-from-square"}}</a>
                        {{else}}
                          <span
                            class="vetter-score {{item.scoreClass}}"
                          >{{item.abuseipdb_score}}%</span>
                        {{/if}}
                        {{#if item.abuseipdb_reports}}
                          <span
                            class="vetter-rc"
                            title={{item.reportsLine}}
                          >{{item.abuseipdb_reports}}</span>
                        {{/if}}
                      {{else}}
                        <span class="vetter-dash">—</span>
                      {{/if}}
                    </td>
                    <td class="vetter-col-ip">
                      {{#if item.ip_address}}
                        <DMenu
                          @identifier="vetter-ip"
                          @icon="far-eye"
                          @label={{i18n "admin.vetter.signups_page.ip"}}
                          @triggerClass="btn-default btn-small vetter-ip-trigger"
                          @closeOnClickOutside={{false}}
                          @modalForMobile={{true}}
                        >
                          <:content>
                            <div class="vetter-ip-pop">
                              <div class="vetter-ip-tools">
                                <span
                                  class="vetter-ip-value"
                                >{{item.ip_address}}</span>
                                <DButton
                                  @icon={{if item.copied "check" "copy"}}
                                  @translatedTitle={{i18n
                                    "admin.vetter.signups_page.copy_ip"
                                  }}
                                  @action={{fn this.copyIp item}}
                                  class="btn-flat btn-small"
                                />
                                {{#if item.user_id}}
                                  <IpLookup
                                    @ip={{item.ip_address}}
                                    @userId={{item.user_id}}
                                    @ipType="registration"
                                  />
                                {{/if}}
                              </div>
                              <dl class="vetter-facts">
                                {{#if item.network}}
                                  <dt>{{i18n
                                      "admin.vetter.signups_page.network_short"
                                    }}</dt>
                                  <dd>{{item.network}}</dd>
                                {{/if}}
                                {{#if item.hasScore}}
                                  <dt>AbuseIPDB</dt>
                                  <dd>{{item.abuseipdb_score}}%{{#if
                                      item.reportsLine
                                    }}, {{item.reportsLine}}{{/if}}
                                    ·
                                    <a
                                      href={{item.abuseipdbUrl}}
                                      target="_blank"
                                      rel="noopener noreferrer"
                                    >{{i18n
                                        "admin.vetter.signups_page.view_abuseipdb"
                                      }}
                                      ↗</a></dd>
                                {{/if}}
                                {{#if item.vetterLine}}
                                  <dt>Vetter</dt>
                                  <dd>{{item.vetterLine}}
                                    {{#if item.vetterUrl}}
                                      ·
                                      <a
                                        href={{item.vetterUrl}}
                                        target="_blank"
                                        rel="noopener noreferrer"
                                      >{{i18n
                                          "admin.vetter.signups_page.view_vetter"
                                        }}
                                        ↗</a>
                                    {{/if}}</dd>
                                {{/if}}
                              </dl>
                            </div>
                          </:content>
                        </DMenu>
                      {{/if}}
                    </td>
                    <td class="vetter-col-why">
                      <div class="vetter-why-inner">
                      {{#each item.chips as |chip|}}
                        {{#if chip.url}}
                          <a
                            class="vetter-chip {{chip.tierClass}}"
                            href={{chip.url}}
                            target="_blank"
                            rel="noopener noreferrer"
                            title={{chip.detail}}
                          ><strong>{{chip.label}}</strong>
                            {{chip.short}}
                            ↗</a>
                        {{else}}
                          <span
                            class="vetter-chip {{chip.tierClass}}"
                            title={{chip.detail}}
                          ><strong>{{chip.label}}</strong>
                            {{chip.short}}</span>
                        {{/if}}
                      {{else if item.failedLabel}}
                        <span
                          class="vetter-warn"
                          title={{i18n
                            "admin.vetter.signups_page.not_fully_checked_title"
                          }}
                        >⚠ {{i18n
                            "admin.vetter.signups_page.not_fully_checked"
                            sources=item.failedLabel
                          }}</span>
                      {{else}}
                        <span class="vetter-dash">—</span>
                      {{/each}}
                      {{#if item.hiddenChips}}
                        <span class="vetter-more">+{{item.hiddenChips}}</span>
                      {{/if}}
                      </div>
                    </td>
                    <td class="vetter-col-when" title={{item.whenTitle}}>
                      {{item.when}}
                      <button
                        type="button"
                        class="btn-flat vetter-toggle"
                        aria-expanded={{if item.isExpanded "true" "false"}}
                        title={{i18n "admin.vetter.signups_page.more"}}
                        {{on "click" (fn this.toggleRow item.id)}}
                      >{{if item.isExpanded "▾" "▸"}}</button>
                    </td>
                  </tr>
                  {{#if item.isExpanded}}
                    <tr class="vetter-detail-row">
                      <td colspan="7">
                        <dl class="vetter-facts">
                          {{#if item.reasonLine}}
                            <dt>{{i18n "admin.vetter.signups_page.reason"}}</dt>
                            <dd>{{item.reasonLine}}</dd>
                          {{/if}}
                          {{#if item.hasScore}}
                            <dt>AbuseIPDB</dt>
                            <dd>
                              {{item.abuseLine}}
                              {{#if item.abuseipdbUrl}}
                                ·
                                <a
                                  href={{item.abuseipdbUrl}}
                                  target="_blank"
                                  rel="noopener noreferrer"
                                >{{i18n
                                    "admin.vetter.signups_page.see_current"
                                  }}
                                  ↗</a>
                              {{/if}}
                            </dd>
                          {{/if}}
                          {{#if item.vetterLine}}
                            <dt>Vetter</dt>
                            <dd>{{item.vetterLine}}
                              {{#if item.vetterUrl}}
                                ·
                                <a
                                  href={{item.vetterUrl}}
                                  target="_blank"
                                  rel="noopener noreferrer"
                                >{{i18n
                                    "admin.vetter.signups_page.see_current"
                                  }}
                                  ↗</a>
                              {{/if}}
                            </dd>
                          {{/if}}
                          {{#each item.detailFindings as |f|}}
                            <dt>{{f.label}}</dt>
                            <dd>{{f.detail}}
                              {{#if f.url}}
                                <a
                                  href={{f.url}}
                                  target="_blank"
                                  rel="noopener noreferrer"
                                >↗</a>
                              {{/if}}
                            </dd>
                          {{/each}}
                          {{#if item.network}}
                            <dt>{{i18n
                                "admin.vetter.signups_page.network_short"
                              }}</dt>
                            <dd>{{item.network}}</dd>
                          {{/if}}
                          {{#if item.sfsUrl}}
                            <dt>StopForumSpam</dt>
                            <dd>{{#if item.sfsLine}}{{item.sfsLine}} · {{/if}}<a
                                href={{item.sfsUrl}}
                                target="_blank"
                                rel="noopener noreferrer"
                              >{{if
                                  item.sfsLine
                                  (i18n "admin.vetter.signups_page.see_current")
                                  (i18n "admin.vetter.signups_page.check_sfs")
                                }}
                                ↗</a></dd>
                          {{/if}}
                          {{#if item.checkedLine}}
                            <dt>{{i18n
                                "admin.vetter.signups_page.checked"
                              }}</dt>
                            <dd>{{item.checkedLine}}</dd>
                          {{/if}}
                          <dt>{{i18n
                              "admin.vetter.signups_page.what_happened"
                            }}</dt>
                          <dd>{{item.history}}
                            {{#if item.reviewUrl}}
                              ·
                              <a href={{item.reviewUrl}}>{{i18n
                                  "admin.vetter.signups_page.review_item"
                                }}</a>
                            {{/if}}
                          </dd>
                        </dl>
                      </td>
                    </tr>
                  {{/if}}
                {{/if}}
              {{/each}}
            </tbody>
          </table>
        </div>

        {{#if this.canLoadMore}}
          <DButton
            @label="admin.vetter.signups_page.load_more"
            @action={{this.loadMore}}
            @disabled={{this.loading}}
            class="btn-default vetter-load-more"
          />
        {{/if}}
      {{else if this.loading}}
        <div class="spinner"></div>
      {{else}}
        <p class="vetter-empty">
          {{#if (eq this.filter "all")}}
            {{i18n "admin.vetter.signups_page.empty"}}
          {{else}}
            {{i18n "admin.vetter.signups_page.empty_filter"}}
          {{/if}}
        </p>
      {{/if}}
    </div>
  </template>
}
