import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import { eq } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";

const FILTERS = ["all", "flagged", "review", "silence"];

// Sign-ups tab: one row per vetted sign-up, newest first.
export default class VetterSignups extends Component {
  @tracked filter = "all";
  @tracked checks = [];
  @tracked total = 0;
  @tracked loading = false;

  constructor() {
    super(...arguments);
    this.load();
  }

  get filters() {
    return FILTERS.map((id) => ({
      id,
      label: i18n(`admin.vetter.signups_page.filter_${id}`),
    }));
  }

  get rows() {
    return this.checks.map((c) => ({
      ...c,
      userUrl: c.user_id
        ? getURL(`/admin/users/${c.user_id}/${c.username}`)
        : null,
      reviewUrl: c.reviewable_id ? getURL(`/review/${c.reviewable_id}`) : null,
      resultLabel: c.tier
        ? i18n(`admin.vetter.tier_${c.tier}`)
        : i18n("admin.vetter.clean"),
      resultClass: c.tier ? `--${c.tier}` : "--clean",
    }));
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
    } catch (e) {
      popupAjaxError(e);
    } finally {
      this.loading = false;
    }
  }

  @action
  setFilter(id) {
    this.filter = id;
    this.load();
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
            @action={{fn this.setFilter f.id}}
            class={{if (eq f.id this.filter) "btn-primary" "btn-default"}}
          />
        {{/each}}
        <span class="vetter-total">{{i18n
            "admin.vetter.signups_page.total"
            count=this.total
          }}</span>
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
              <tr class="d-table__row">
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
                <td class="d-table__cell vetter-ip">{{row.ip_address}}</td>
                <td class="d-table__cell">
                  {{#if (eq row.abuseipdb_score null)}}
                    –
                  {{else}}
                    {{row.abuseipdb_score}}%
                  {{/if}}
                </td>
                <td class="d-table__cell">
                  <span
                    class="vetter-badge {{row.resultClass}}"
                  >{{row.resultLabel}}</span>
                  {{#if row.tier}}
                    <div class="vetter-outcome">{{row.outcome}}</div>
                  {{/if}}
                  {{#if row.reviewUrl}}
                    <div><a href={{row.reviewUrl}}>{{i18n
                          "admin.vetter.signups_page.review_item"
                        }}</a></div>
                  {{/if}}
                </td>
                <td class="d-table__cell vetter-matches">
                  {{#each row.matches as |m|}}
                    <div>{{m}}</div>
                  {{/each}}
                </td>
              </tr>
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
