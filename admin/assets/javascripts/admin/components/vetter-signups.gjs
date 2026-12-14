import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import IpLookup from "discourse/admin/components/ip-lookup";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import { clipboardCopy } from "discourse/lib/utilities";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";

const FILTERS = ["all", "flagged", "review", "silence", "waiting"];
const MAX_CHIPS = 3;

// "Data Center/Web Hosting/Transit", "Vultr Holdings LLC", "US"
// → "Data Center · Vultr Holdings LLC · US"
export function networkLabel(c) {
  return [c.usage_type?.split("/")[0], c.isp, c.country_code]
    .filter(Boolean)
    .join(" · ");
}

export function abuseipdbUrl(ip) {
  return `https://www.abuseipdb.com/check/${encodeURIComponent(ip)}`;
}

export function sfsUrl(ip) {
  return `https://www.stopforumspam.com/ipcheck/${encodeURIComponent(ip)}`;
}

// "2d ago", "5h ago", "12m ago"
export function shortAgo(value) {
  if (!value) {
    return null;
  }
  const mins = Math.max(0, (Date.now() - new Date(value).getTime()) / 60000);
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
  return { label, tier, short, detail, link };
}

function findingsFor(c) {
  if (c.findings?.length) {
    return c.findings;
  }
  return (c.matches || []).map(legacyFinding);
}

// Sign-ups tab: one row per vetted sign-up, newest first.
export default class VetterSignups extends Component {
  @tracked filter = "all";
  @tracked checks = [];
  @tracked total = 0;
  @tracked counts = {};
  @tracked thresholds = { review: 10, silence: 75 };
  @tracked loading = false;
  @tracked showAllIps = false;
  @tracked revealed = new Set();
  @tracked expanded = new Set();
  @tracked copied = null;

  constructor() {
    super(...arguments);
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

  get rows() {
    return this.checks.map((c) => this.decorate(c));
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
            : null,
      tierClass: f.tier === "silence" ? "--silence" : "--review",
    }));
    const isExpanded = this.expanded.has(c.id);
    const score = c.abuseipdb_score;

    return {
      ...c,
      userUrl: c.user_id
        ? getURL(`/admin/users/${c.user_id}/${c.username}`)
        : null,
      resultLabel: c.tier
        ? i18n(`admin.vetter.tier_${c.tier}`)
        : i18n("admin.vetter.clean"),
      resultClass: c.tier ? `--${c.tier}` : "--clean",
      ipClass: ip?.includes(":") ? "--v6" : "--v4",
      ipShown: this.showAllIps || this.revealed.has(c.id),
      copied: this.copied === c.id,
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
      reportsLine: this.reportsLine(c),
      chips: isExpanded ? findings : findings.slice(0, MAX_CHIPS),
      hiddenChips:
        !isExpanded && findings.length > MAX_CHIPS
          ? findings.length - MAX_CHIPS
          : 0,
      findings,
      // The AbuseIPDB summary line already covers the score match.
      detailFindings: findings.filter((f) => f.label !== "AbuseIPDB"),
      isExpanded,
      stateLine: this.stateLine(c),
      history: this.historyLine(c),
      reviewUrl: c.state?.reviewable_id
        ? getURL(`/review/${c.state.reviewable_id}`)
        : null,
    };
  }

  reportsLine(c) {
    if (c.abuseipdb_score === null || c.abuseipdb_score === undefined) {
      return null;
    }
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
    return ago ? `${reports} · ${ago}` : reports;
  }

  // The current state, short: "Waiting for review", "Rejected · blocked".
  stateLine(c) {
    const s = c.state || {};
    const t = (key, opts) => i18n(`admin.vetter.state.${key}`, opts);

    if (!c.tier) {
      return null;
    }
    if (c.dry_run) {
      return {
        text: t(c.tier === "silence" ? "dry_run_silence" : "dry_run_review"),
      };
    }

    const parts = [];
    let waiting = false;
    if (s.review_status === "pending" && !s.deleted) {
      waiting = true;
      parts.push(t(c.tier === "silence" ? "silenced_waiting" : "waiting"));
    } else if (s.review_status === "approved") {
      parts.push(
        s.decided_by
          ? t("approved_by", { username: s.decided_by })
          : t("approved")
      );
    } else if (s.review_status === "rejected") {
      parts.push(t("rejected"));
    } else if (s.review_status === "ignored") {
      parts.push(t("ignored"));
    } else if (s.deleted) {
      parts.push(t("deleted"));
    } else {
      parts.push(c.outcome);
    }
    if (s.blocked) {
      parts.push(t("blocked"));
    }
    return { text: parts.join(" · "), reported: !!s.reported, waiting };
  }

  // The full story, for the expanded row.
  historyLine(c) {
    const s = c.state || {};
    const t = (key, opts) => i18n(`admin.vetter.history.${key}`, opts);
    const parts = [c.outcome];
    if (s.review_status && s.review_status !== "pending") {
      parts.push(
        s.decided_by
          ? t(`${s.review_status}_by`, { username: s.decided_by })
          : t(s.review_status)
      );
    }
    if (s.deleted) {
      parts.push(t("deleted"));
    }
    if (s.blocked) {
      parts.push(t("blocked"));
    }
    if (s.reported) {
      parts.push(t("reported"));
    }
    return parts.filter(Boolean).join(" · ");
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
          },
        }
      );
      this.checks = append ? [...this.checks, ...result.checks] : result.checks;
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
    this.load();
  }

  // IPs are hidden until asked for, like Discourse's own admin pages.
  @action
  revealIp(id) {
    this.revealed = new Set([...this.revealed, id]);
  }

  @action
  toggleAllIps() {
    this.showAllIps = !this.showAllIps;
    if (!this.showAllIps) {
      this.revealed = new Set();
    }
  }

  @action
  toggleExpanded(id) {
    const next = new Set(this.expanded);
    if (next.has(id)) {
      next.delete(id);
    } else {
      next.add(id);
    }
    this.expanded = next;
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
        <DButton
          @icon={{if this.showAllIps "far-eye-slash" "far-eye"}}
          @label={{if
            this.showAllIps
            "admin.vetter.signups_page.hide_ips"
            "admin.vetter.signups_page.show_all_ips"
          }}
          @action={{this.toggleAllIps}}
          class="btn-default btn-small vetter-toggle-ips"
        />
      </div>

      {{#if this.rows.length}}
        <table class="d-table vetter-table">
          <thead class="d-table__header">
            <tr class="d-table__row">
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.when"
                }}</th>
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.user"
                }}</th>
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.ip"
                }}</th>
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.abuseipdb"
                }}</th>
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.result"
                }}</th>
              <th class="d-table__header-cell">{{i18n
                  "admin.vetter.signups_page.details"
                }}</th>
            </tr>
          </thead>
          <tbody class="d-table__body">
            {{#each this.rows as |row|}}
              <tr class="d-table__row {{if row.isExpanded '--expanded'}}">
                <td class="d-table__cell vetter-when">{{dFormatDate
                    row.created_at
                    leaveAgo="true"
                  }}</td>
                <td class="d-table__cell">
                  {{#if row.userUrl}}
                    <a href={{row.userUrl}}>{{row.username}}</a>
                  {{else}}
                    <span class="vetter-deleted">{{row.username}}
                      ({{i18n "admin.vetter.signups_page.deleted"}})</span>
                  {{/if}}
                </td>
                <td class="d-table__cell vetter-ip {{row.ipClass}}">
                  {{#if row.ip_address}}
                    {{#if row.ipShown}}
                      <div class="vetter-ip-tools">
                        <span class="vetter-ip-value">{{row.ip_address}}</span>
                        <DButton
                          @icon={{if row.copied "check" "copy"}}
                          @translatedTitle={{i18n
                            "admin.vetter.signups_page.copy_ip"
                          }}
                          @action={{fn this.copyIp row}}
                          class="btn-flat btn-small vetter-copy"
                        />
                      </div>
                      <div class="vetter-ip-tools">
                        {{#if row.user_id}}
                          <IpLookup
                            @ip={{row.ip_address}}
                            @userId={{row.user_id}}
                            @ipType="registration"
                          />
                        {{/if}}
                        <a
                          class="btn btn-default btn-small"
                          href={{row.sfsUrl}}
                          target="_blank"
                          rel="noopener noreferrer"
                        >SFS ↗</a>
                      </div>
                    {{else}}
                      <DButton
                        @icon="far-eye"
                        @label="admin.vetter.signups_page.show_ip"
                        @action={{fn this.revealIp row.id}}
                        class="btn-default btn-small vetter-show-ip"
                      />
                    {{/if}}
                  {{/if}}
                  {{#if row.network}}
                    <div class="vetter-network">{{row.network}}</div>
                  {{/if}}
                </td>
                <td class="d-table__cell vetter-score-cell">
                  {{#if row.hasScore}}
                    {{#if row.abuseipdbUrl}}
                      <a
                        class="vetter-score {{row.scoreClass}}"
                        href={{row.abuseipdbUrl}}
                        target="_blank"
                        rel="noopener noreferrer"
                        title={{i18n "admin.vetter.signups_page.open_abuseipdb"}}
                      >{{row.abuseipdb_score}}% ↗</a>
                    {{else}}
                      <span
                        class="vetter-score {{row.scoreClass}}"
                      >{{row.abuseipdb_score}}%</span>
                    {{/if}}
                    {{#if row.reportsLine}}
                      <div class="vetter-sub">{{row.reportsLine}}</div>
                    {{/if}}
                  {{else}}
                    –
                  {{/if}}
                </td>
                <td class="d-table__cell">
                  <span
                    class="vetter-badge {{row.resultClass}}"
                  >{{row.resultLabel}}</span>
                  {{#if row.stateLine}}
                    <div
                      class="vetter-state {{if row.stateLine.waiting '--waiting'}}"
                    >
                      {{row.stateLine.text}}
                      {{#if row.stateLine.reported}}
                        ·
                        {{i18n "admin.vetter.state.reported"}}
                        <span class="vetter-ok">✓</span>
                      {{/if}}
                      {{#if row.stateLine.waiting}}
                        {{#if row.reviewUrl}}
                          ·
                          <a href={{row.reviewUrl}}>{{i18n
                              "admin.vetter.state.review_link"
                            }}</a>
                        {{/if}}
                      {{/if}}
                    </div>
                  {{/if}}
                </td>
                <td class="d-table__cell vetter-why">
                  {{#if row.chips.length}}
                    <div class="vetter-chips">
                      {{#each row.chips as |chip|}}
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
                      {{/each}}
                      {{#if row.hiddenChips}}
                        <button
                          type="button"
                          class="vetter-chip --more"
                          {{on "click" (fn this.toggleExpanded row.id)}}
                        >+{{row.hiddenChips}}</button>
                      {{/if}}
                      <button
                        type="button"
                        class="btn-link vetter-expand"
                        {{on "click" (fn this.toggleExpanded row.id)}}
                      >{{if
                          row.isExpanded
                          (i18n "admin.vetter.signups_page.less")
                          (i18n "admin.vetter.signups_page.more")
                        }}</button>
                    </div>
                  {{else}}
                    <span class="vetter-dash">—</span>
                  {{/if}}
                </td>
              </tr>
              {{#if row.isExpanded}}
                <tr class="d-table__row vetter-detail-row">
                  <td class="d-table__cell"></td>
                  <td class="d-table__cell" colspan="5">
                    <dl class="vetter-facts">
                      {{#if row.hasScore}}
                        <dt>AbuseIPDB</dt>
                        <dd>
                          {{i18n
                            "admin.vetter.signups_page.abuseipdb_detail"
                            score=row.abuseipdb_score
                          }}
                          {{#if row.reportsLine}}({{row.reportsLine}}).{{/if}}
                          {{#if row.abuseipdb_categories}}
                            {{i18n "admin.vetter.signups_page.categories"}}
                            {{row.abuseipdb_categories}}.
                          {{/if}}
                          {{#if row.abuseipdbUrl}}
                            <a
                              href={{row.abuseipdbUrl}}
                              target="_blank"
                              rel="noopener noreferrer"
                            >{{i18n "admin.vetter.signups_page.view_abuseipdb"}}
                              ↗</a>
                          {{/if}}
                        </dd>
                      {{/if}}
                      {{#each row.detailFindings as |f|}}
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
                      {{#if row.sfsUrl}}
                        <dt>StopForumSpam</dt>
                        <dd><a
                            href={{row.sfsUrl}}
                            target="_blank"
                            rel="noopener noreferrer"
                          >{{i18n "admin.vetter.signups_page.check_sfs"}}
                            ↗</a></dd>
                      {{/if}}
                      <dt>{{i18n "admin.vetter.signups_page.what_happened"}}</dt>
                      <dd>{{row.history}}
                        {{#if row.reviewUrl}}
                          ·
                          <a href={{row.reviewUrl}}>{{i18n
                              "admin.vetter.signups_page.review_item"
                            }}</a>
                        {{/if}}
                      </dd>
                    </dl>
                  </td>
                </tr>
              {{/if}}
            {{/each}}
          </tbody>
        </table>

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
