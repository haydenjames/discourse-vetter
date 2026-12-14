import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { Input } from "@ember/component";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import AdminConfigAreaCard from "discourse/admin/components/admin-config-area-card";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";
import { abuseipdbUrl, networkLabel, shortAgo } from "./vetter-signups";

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
  @tracked status = null;
  @tracked testIp = "";
  @tracked testEmail = "";
  @tracked testing = false;
  @tracked testResult = null;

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

  get presetLabel() {
    const preset = this.status?.preset || "custom";
    return i18n(`admin.vetter.status_page.preset_${preset}`);
  }

  get lists() {
    return (this.status?.blocklists?.lists || []).map((l) => ({
      ...l,
      tierLabel: i18n(`admin.vetter.tier_${l.tier}`),
    }));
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
              <dd>{{this.presetLabel}}</dd>
              <dt>{{i18n "admin.vetter.status_page.last_7_days"}}</dt>
              <dd>{{i18n
                  "admin.vetter.status_page.counts"
                  checked=this.status.last_7_days.checked
                  review=this.status.last_7_days.review
                  silence=this.status.last_7_days.silence
                }}</dd>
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
                      <td class="d-table__cell vetter-url">{{l.url}}</td>
                      <td class="d-table__cell">{{l.tierLabel}}</td>
                      <td class="d-table__cell">{{if l.entries l.entries "–"}}</td>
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
                <span>{{i18n "admin.vetter.status_page.last_7_days"}}</span></div>
              <div><strong>{{this.status.reports.total}}</strong>
                <span>{{i18n "admin.vetter.status_page.total"}}</span></div>
            </div>
            <p class="vetter-muted">{{i18n
                "admin.vetter.status_page.reports_help"
              }}</p>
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
