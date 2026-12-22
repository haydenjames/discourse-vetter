import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { Input } from "@ember/component";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";
import {
  abuseipdbUrl,
  networkLabel,
  shortAgo,
  statusText,
} from "./vetter-signups";

// 108.52.157.223 → 108.52.x.x (IPv6: first two groups)
function maskIp(ip) {
  if (!ip) {
    return "";
  }
  if (ip.includes(":")) {
    return `${ip.split(":").slice(0, 2).join(":")}:…`;
  }
  return `${ip.split(".").slice(0, 2).join(".")}.x.x`;
}

// Status tab: mode, recent numbers, source health, and a test box.
export default class VetterStatus extends Component {
  @service dialog;

  @tracked status = null;
  @tracked testIp = "";
  @tracked testEmail = "";
  @tracked testing = false;
  @tracked testResult = null;
  @tracked pickedPreset = null;
  @tracked applyingPreset = false;
  @tracked presetApplied = false;
  @tracked cloudflareQueued = false;

  constructor() {
    super(...arguments);
    this.load();
  }

  async load() {
    try {
      this.status = await ajax(
        "/admin/plugins/discourse-vetter/api/status.json"
      );
    } catch (e) {
      popupAjaxError(e);
    }
  }

  get modeLabel() {
    if (!this.status.enabled) {
      return i18n("admin.vetter.status_page.mode_off");
    }
    return this.status.dry_run
      ? i18n("admin.vetter.status_page.mode_dry_run")
      : i18n("admin.vetter.status_page.mode_live");
  }

  get blockedIpsUrl() {
    return getURL("/admin/logs/screened_ip_addresses");
  }

  get expirySettingUrl() {
    return getURL(
      "/admin/site_settings/category/all_results?filter=max_age_unmatched_ips"
    );
  }

  // Preset picker: the rows shown in the comparison table.
  get presetRows() {
    const presets = this.status?.presets;
    if (!presets) {
      return [];
    }
    const now = presets.current;
    const next = this.pickedPreset ? presets.choices[this.pickedPreset] : null;
    const fmtPair = (v, a, b) => `${v[a]} / ${v[b]}`;
    const yesNo = (value) =>
      i18n(`admin.vetter.status_page.${value ? "yes" : "no"}`);
    const rows = [
      [
        "abuseipdb",
        (v) =>
          fmtPair(
            v,
            "vetter_abuseipdb_review_score",
            "vetter_abuseipdb_silence_score"
          ),
      ],
      [
        "stopforumspam",
        (v) =>
          fmtPair(
            v,
            "vetter_stopforumspam_review_confidence",
            "vetter_stopforumspam_silence_confidence"
          ),
      ],
      ["datacenter", (v) => yesNo(v.vetter_review_datacenter_ips)],
      ["history", (v) => yesNo(v.vetter_review_deleted_ips)],
      ["invited", (v) => yesNo(!v.vetter_skip_invited_users)],
    ];
    return rows.map(([key, fmt]) => {
      const nowText = fmt(now);
      const nextText = next ? fmt(next) : null;
      return {
        label: i18n(`admin.vetter.status_page.preset_row_${key}`),
        now: nowText,
        next: nextText,
        changed: next && nextText !== nowText,
      };
    });
  }

  get presetButtons() {
    const current = this.status?.preset;
    const shown = this.pickedPreset || current;
    // The live preset keeps a ✓ while another one is being previewed, so
    // "selected" (blue) and "in use" (✓) are never confused.
    return ["standard", "aggressive", "custom"].map((id) => {
      const name = i18n(`admin.vetter.status_page.preset_name_${id}`);
      return {
        id,
        label: id === current ? `✓ ${name}` : name,
        title:
          id === current
            ? i18n("admin.vetter.status_page.preset_in_use")
            : null,
        active: shown === id,
        disabled: id === "custom",
      };
    });
  }

  get nowHeading() {
    return i18n("admin.vetter.status_page.preset_now", {
      preset: i18n(
        `admin.vetter.status_page.preset_name_${this.status?.preset}`
      ),
    });
  }

  get pickedHeading() {
    return this.pickedPreset
      ? i18n(`admin.vetter.status_page.preset_name_${this.pickedPreset}`)
      : null;
  }

  get applyLabel() {
    return i18n("admin.vetter.status_page.preset_apply", {
      preset: this.pickedHeading,
    });
  }

  @action
  pickPreset(id) {
    this.presetApplied = false;
    this.pickedPreset = id === this.status?.preset ? null : id;
  }

  @action
  cancelPreset() {
    this.pickedPreset = null;
  }

  @action
  async applyPreset() {
    if (!this.pickedPreset) {
      return;
    }
    this.applyingPreset = true;
    try {
      const result = await ajax("/admin/plugins/discourse-vetter/api/preset.json", {
        type: "PUT",
        data: { preset: this.pickedPreset },
      });
      this.status = { ...this.status, ...result };
      this.pickedPreset = null;
      this.presetApplied = true;
    } catch (e) {
      popupAjaxError(e);
    } finally {
      this.applyingPreset = false;
    }
  }

  get presetLabel() {
    const preset = this.status?.preset || "custom";
    return i18n(`admin.vetter.status_page.preset_${preset}`);
  }

  get lists() {
    return (this.status?.blocklists?.lists || []).map((l) => ({
      ...l,
      tierLabel: i18n(`admin.vetter.tier_${l.tier}`),
      entriesLabel: this.entriesLabel(l),
      aboutUrl: this.aboutUrl(l.url || ""),
    }));
  }

  // Info page for the default lists (Vetter and Spamhaus DROP); none for
  // other lists, since we don't know where their page is.
  aboutUrl(url) {
    if (/^https:\/\/vetter\.sh\//.test(url)) {
      return "https://vetter.sh";
    }
    if (/^https:\/\/(www\.)?spamhaus\.org\/drop\//.test(url)) {
      return "https://www.spamhaus.org/blocklists/do-not-route-or-peer/";
    }
    return null;
  }

  // "10,000 addresses (7,657 ranges)" when neighbouring addresses were
  // merged; otherwise just the count. Lists downloaded before 0.17.0 only
  // know their range count.
  entriesLabel(l) {
    if (!l.entries) {
      return "–";
    }
    if (!l.addresses || l.addresses === l.entries) {
      return l.entries.toLocaleString();
    }
    return i18n("admin.vetter.status_page.entries_detail", {
      addresses: l.addresses.toLocaleString(),
      ranges: l.entries.toLocaleString(),
    });
  }

  // What staff did with flagged sign-ups, plus advice on the thresholds.
  get outcomes() {
    const o = this.status?.outcomes;
    return o && o.flagged > 0 ? o : null;
  }

  get outcomesLine() {
    const o = this.outcomes;
    const line = i18n("admin.vetter.status_page.outcomes_line", {
      days: o.days,
      flagged: o.flagged,
      approved: o.approved,
      removed: o.removed,
      waiting: o.waiting,
    });
    return o.other
      ? `${line} ${i18n("admin.vetter.status_page.outcomes_other", {
          count: o.other,
        })}`
      : line;
  }

  get outcomesAdvice() {
    const o = this.outcomes;
    return i18n(`admin.vetter.status_page.advice_${o.advice}`, {
      count: o.silenced_approved,
    });
  }

  get testSources() {
    const sources = this.testResult?.sources;
    if (!sources) {
      return null;
    }
    return ["abuseipdb", "stopforumspam", "blocklists", "history"]
      .filter((key) => sources[key])
      .map((key) => `${i18n(`admin.vetter.sources.${key}`)} ${statusText(sources[key])}`)
      .join(" · ");
  }

  get cloudflare() {
    return this.status?.cloudflare || {};
  }

  // One line for the Sources card: off, waiting for settings, never synced,
  // last result (count, or the error / paused notice).
  get cloudflareSummary() {
    const cf = this.cloudflare;
    const last = cf.last || {};
    const list = cf.list_name;
    if (!cf.enabled) {
      if (last.action === "clear" && last.ok && last.at) {
        return i18n("admin.vetter.status_page.cloudflare_cleared", {
          list,
          ago: shortAgo(last.at),
        });
      }
      return cf.requested && !cf.configured
        ? i18n("admin.vetter.status_page.cloudflare_not_configured")
        : i18n("admin.vetter.status_page.cloudflare_off");
    }
    if (!last.at) {
      return i18n("admin.vetter.status_page.cloudflare_never");
    }
    const ago = shortAgo(last.at);
    if (last.error) {
      return i18n("admin.vetter.status_page.cloudflare_failed", { list, ago });
    }
    if (last.notice) {
      return i18n("admin.vetter.status_page.cloudflare_paused", { list, ago });
    }
    return i18n("admin.vetter.status_page.cloudflare_items", {
      count: last.items ?? 0,
      list,
      ago: shortAgo(last.at),
    });
  }

  // An error or "paused" notice from the last sync (or from Clear list).
  // Old sync results aren't shown once sync is turned off.
  get cloudflareProblem() {
    const last = this.cloudflare.last || {};
    if (!this.cloudflare.enabled && last.action !== "clear") {
      return null;
    }
    if (last.error) {
      return { text: last.error, kind: "error" };
    }
    return last.notice ? { text: last.notice, kind: "notice" } : null;
  }

  get canClearCloudflare() {
    return this.cloudflare.configured && !this.cloudflare.enabled;
  }

  @action
  async syncCloudflare() {
    try {
      await ajax("/admin/plugins/discourse-vetter/api/cloudflare/sync.json", {
        type: "POST",
      });
      this.cloudflareQueued = true;
    } catch (e) {
      popupAjaxError(e);
    }
  }

  @action
  clearCloudflare() {
    this.dialog.yesNoConfirm({
      message: i18n("admin.vetter.status_page.cloudflare_clear_confirm", {
        list: this.cloudflare.list_name,
      }),
      didConfirm: async () => {
        try {
          await ajax(
            "/admin/plugins/discourse-vetter/api/cloudflare/clear.json",
            { type: "POST" }
          );
          this.cloudflareQueued = true;
        } catch (e) {
          popupAjaxError(e);
        }
      },
    });
  }

  get recentReports() {
    return (this.status?.reports?.recent || []).map((r) => ({
      ago: shortAgo(r.at),
      masked: maskIp(r.ip),
      url: r.ip ? abuseipdbUrl(r.ip) : null,
    }));
  }

  get testTierLabel() {
    const tier = this.testResult?.tier;
    return tier
      ? i18n(`admin.vetter.tier_${tier}`)
      : i18n("admin.vetter.clean");
  }

  get testTierClass() {
    const tier = this.testResult?.tier;
    return tier ? `--${tier}` : "--clean";
  }

  get testNetwork() {
    return this.testResult ? networkLabel(this.testResult) : "";
  }

  get testNote() {
    const note = this.testResult?.note;
    return note ? i18n(`admin.vetter.status_page.note_${note}`) : null;
  }

  @action
  async runTest(event) {
    event?.preventDefault();
    if (!this.testIp.trim() && !this.testEmail.trim()) {
      return;
    }
    this.testing = true;
    this.testResult = null;
    try {
      this.testResult = await ajax(
        "/admin/plugins/discourse-vetter/api/test.json",
        {
          type: "POST",
          data: { ip: this.testIp.trim(), email: this.testEmail.trim() },
        }
      );
    } catch (e) {
      popupAjaxError(e);
    } finally {
      this.testing = false;
    }
  }

  <template>
    <div class="vetter-status-page admin-detail">
      {{#if this.status}}
        <AdminConfigAreaCard @heading="admin.vetter.status_page.overview">
          <:content>
            <dl class="vetter-facts">
              <dt>{{i18n "admin.vetter.status_page.mode"}}</dt>
              <dd>{{this.modeLabel}}</dd>
              <dt>{{i18n "admin.vetter.status_page.preset"}}</dt>
              <dd>
                <div class="vetter-preset-buttons">
                  {{#each this.presetButtons as |b|}}
                    <DButton
                      @translatedLabel={{b.label}}
                      @translatedTitle={{b.title}}
                      @action={{fn this.pickPreset b.id}}
                      @disabled={{b.disabled}}
                      class={{if b.active "btn-primary" "btn-default"}}
                    />
                  {{/each}}
                  {{#if this.presetApplied}}
                    <span class="vetter-ok">✓
                      {{i18n "admin.vetter.status_page.preset_applied"}}</span>
                  {{/if}}
                </div>
                <table class="vetter-preset-table">
                  <thead>
                    <tr>
                      <th></th>
                      <th>{{this.nowHeading}}</th>
                      {{#if this.pickedPreset}}
                        <th>{{this.pickedHeading}}</th>
                      {{/if}}
                    </tr>
                  </thead>
                  <tbody>
                    {{#each this.presetRows as |r|}}
                      <tr>
                        <td>{{r.label}}</td>
                        <td>{{r.now}}</td>
                        {{#if this.pickedPreset}}
                          <td class={{if r.changed "--changed"}}>{{r.next}}</td>
                        {{/if}}
                      </tr>
                    {{/each}}
                  </tbody>
                </table>
                {{#if this.pickedPreset}}
                  <div class="vetter-preset-actions">
                    <DButton
                      @translatedLabel={{this.applyLabel}}
                      @action={{this.applyPreset}}
                      @disabled={{this.applyingPreset}}
                      class="btn-primary"
                    />
                    <DButton
                      @label="admin.vetter.status_page.preset_cancel"
                      @action={{this.cancelPreset}}
                      class="btn-default"
                    />
                    <span class="vetter-muted">{{i18n
                        "admin.vetter.status_page.preset_hint"
                      }}</span>
                  </div>
                {{else}}
                  <div class="vetter-muted">{{i18n
                      "admin.vetter.status_page.preset_custom_hint"
                    }}</div>
                {{/if}}
              </dd>
              <dt>{{i18n "admin.vetter.status_page.last_7_days"}}</dt>
              <dd>{{i18n
                  "admin.vetter.status_page.counts"
                  checked=this.status.last_7_days.checked
                  review=this.status.last_7_days.review
                  silence=this.status.last_7_days.silence
                }}</dd>
              {{#if this.outcomes}}
                <dt>{{i18n "admin.vetter.status_page.outcomes"}}</dt>
                <dd>
                  {{this.outcomesLine}}
                  <div
                    class="vetter-advice --{{this.outcomes.advice}}"
                  >{{this.outcomesAdvice}}</div>
                </dd>
              {{/if}}
            </dl>
          </:content>
        </AdminConfigAreaCard>

        <AdminConfigAreaCard @heading="admin.vetter.status_page.sources">
          <:content>
            <dl class="vetter-facts">
              <dt>AbuseIPDB</dt>
              <dd>
                {{#if this.status.abuseipdb.enabled}}
                  {{#if this.status.abuseipdb.quota}}
                    {{i18n
                      "admin.vetter.status_page.quota"
                      remaining=this.status.abuseipdb.quota.remaining
                      limit=this.status.abuseipdb.quota.limit
                    }}
                    ({{dFormatDate
                      this.status.abuseipdb.quota.at
                      leaveAgo="true"
                    }})
                  {{else}}
                    {{i18n "admin.vetter.status_page.quota_unknown"}}
                  {{/if}}
                {{else}}
                  {{i18n "admin.vetter.status_page.no_key"}}
                {{/if}}
              </dd>
              <dt>StopForumSpam</dt>
              <dd>{{if
                  this.status.stopforumspam.enabled
                  (i18n "admin.vetter.status_page.on")
                  (i18n "admin.vetter.status_page.off")
                }}</dd>
              <dt>{{i18n "admin.vetter.blocklists"}}</dt>
              <dd>{{if
                  this.status.blocklists.enabled
                  (i18n "admin.vetter.status_page.on")
                  (i18n "admin.vetter.status_page.off")
                }}</dd>
            </dl>

            {{#if this.lists.length}}
              <table class="d-table vetter-table">
                <thead class="d-table__header">
                  <tr class="d-table__row">
                    <th class="d-table__header-cell">{{i18n
                        "admin.vetter.status_page.list"
                      }}</th>
                    <th class="d-table__header-cell">{{i18n
                        "admin.vetter.status_page.tier"
                      }}</th>
                    <th class="d-table__header-cell">{{i18n
                        "admin.vetter.status_page.entries"
                      }}</th>
                    <th class="d-table__header-cell">{{i18n
                        "admin.vetter.status_page.downloaded"
                      }}</th>
                    <th class="d-table__header-cell">{{i18n
                        "admin.vetter.status_page.last_error"
                      }}</th>
                  </tr>
                </thead>
                <tbody class="d-table__body">
                  {{#each this.lists as |l|}}
                    <tr class="d-table__row">
                      <td class="d-table__cell vetter-url">
                        {{l.url}}
                        {{#if l.aboutUrl}}
                          <a
                            href={{l.aboutUrl}}
                            target="_blank"
                            rel="noopener noreferrer"
                          >{{i18n "admin.vetter.status_page.about_list"}}</a>
                        {{/if}}
                      </td>
                      <td class="d-table__cell">{{l.tierLabel}}</td>
                      <td class="d-table__cell">{{l.entriesLabel}}</td>
                      <td class="d-table__cell">
                        {{#if l.downloaded_at}}
                          {{dFormatDate l.downloaded_at leaveAgo="true"}}
                        {{else if l.earlier}}
                          {{i18n "admin.vetter.status_page.earlier"}}
                        {{else}}
                          {{i18n "admin.vetter.status_page.never"}}
                        {{/if}}
                      </td>
                      <td class="d-table__cell vetter-error">
                        {{#if l.error}}
                          {{l.error}}
                          ({{dFormatDate l.attempted_at leaveAgo="true"}})
                        {{/if}}
                      </td>
                    </tr>
                  {{/each}}
                </tbody>
              </table>
            {{/if}}

          </:content>
        </AdminConfigAreaCard>

        <AdminConfigAreaCard @heading="admin.vetter.status_page.reports">
          <:content>
            <div class="vetter-stats">
              <div><strong>{{this.status.reports.today}}</strong>
                <span>{{i18n "admin.vetter.status_page.today"}}</span></div>
              <div><strong>{{this.status.reports.last_7_days}}</strong>
                <span>{{i18n "admin.vetter.status_page.week"}}</span></div>
              <div><strong>{{this.status.reports.total}}</strong>
                <span>{{i18n "admin.vetter.status_page.total"}}</span></div>
            </div>
            <p class="vetter-muted">{{i18n
                "admin.vetter.status_page.reports_help"
              }}</p>
            {{#if this.recentReports.length}}
              <ul class="vetter-recent">
                {{#each this.recentReports as |r|}}
                  <li>
                    <span class="vetter-muted">{{r.ago}}</span>
                    <span class="vetter-ip-value">{{r.masked}}</span>
                    {{#if r.url}}
                      <a
                        href={{r.url}}
                        target="_blank"
                        rel="noopener noreferrer"
                      >AbuseIPDB ↗</a>
                    {{/if}}
                  </li>
                {{/each}}
              </ul>
            {{/if}}
            {{#if this.status.reports.stopforumspam.enabled}}
              <p>{{i18n
                  "admin.vetter.status_page.sfs_reports"
                  week=this.status.reports.stopforumspam.last_7_days
                  total=this.status.reports.stopforumspam.total
                }}</p>
            {{/if}}
            <p class="vetter-blocked">
              {{i18n
                "admin.vetter.status_page.blocked_ips"
                count=this.status.blocked_ips.count
                days=this.status.blocked_ips.expire_days
                roll_up=this.status.blocked_ips.roll_up
              }}
              <a href={{this.blockedIpsUrl}}>{{i18n
                  "admin.vetter.status_page.view_blocked_ips"
                }}</a>
              ·
              <a href={{this.expirySettingUrl}}>{{i18n
                  "admin.vetter.status_page.change_expiry"
                  days=this.status.blocked_ips.expire_days
                }}</a>
            </p>
            <div class="vetter-cloudflare">
              <strong>{{i18n "admin.vetter.cloudflare"}}:</strong>
              {{this.cloudflareSummary}}
              {{#if this.cloudflareQueued}}
                <span class="vetter-muted">{{i18n
                    "admin.vetter.status_page.cloudflare_queued"
                  }}</span>
              {{else if this.cloudflare.enabled}}
                <DButton
                  @label="admin.vetter.status_page.cloudflare_sync_now"
                  @action={{this.syncCloudflare}}
                  class="btn-default btn-small"
                />
              {{else if this.canClearCloudflare}}
                <DButton
                  @label="admin.vetter.status_page.cloudflare_clear"
                  @action={{this.clearCloudflare}}
                  class="btn-default btn-small"
                />
              {{/if}}
              {{#if this.cloudflareProblem}}
                <div
                  class="vetter-cloudflare__problem --{{this.cloudflareProblem.kind}}"
                >{{this.cloudflareProblem.text}}</div>
              {{/if}}
            </div>
          </:content>
        </AdminConfigAreaCard>

        <AdminConfigAreaCard
          @heading="admin.vetter.status_page.test"
          @description="admin.vetter.status_page.test_description"
        >
          <:content>
            <form class="vetter-test-form" {{on "submit" this.runTest}}>
              <Input
                @value={{this.testIp}}
                placeholder={{i18n "admin.vetter.status_page.test_ip"}}
                class="vetter-test-ip"
              />
              <Input
                @type="email"
                @value={{this.testEmail}}
                placeholder={{i18n "admin.vetter.status_page.test_email"}}
                class="vetter-test-email"
              />
              <DButton
                @label="admin.vetter.status_page.test_button"
                @action={{this.runTest}}
                @disabled={{this.testing}}
                class="btn-primary"
              />
            </form>

            {{#if this.testResult}}
              <div class="vetter-test-result">
                <span
                  class="vetter-badge {{this.testTierClass}}"
                >{{this.testTierLabel}}</span>
                {{#if this.testNote}}
                  <span class="vetter-note">{{this.testNote}}</span>
                {{/if}}
                {{#unless (eq this.testResult.abuseipdb_score null)}}
                  <span class="vetter-note">AbuseIPDB
                    {{this.testResult.abuseipdb_score}}%</span>
                {{/unless}}
                {{#if this.testNetwork}}
                  <span class="vetter-note">{{this.testNetwork}}</span>
                {{/if}}
                {{#if this.testSources}}
                  <div class="vetter-muted">{{this.testSources}}</div>
                {{/if}}
                {{#each this.testResult.matches as |m|}}
                  <div class="vetter-match">{{m.source}}
                    ({{m.tier}}):
                    {{m.detail}}</div>
                {{/each}}
              </div>
            {{/if}}
          </:content>
        </AdminConfigAreaCard>
      {{else}}
        <div class="spinner"></div>
      {{/if}}
    </div>
  </template>
}
