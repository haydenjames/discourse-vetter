import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { next } from "@ember/runloop";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import getURL from "discourse/lib/get-url";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

const VETTER_REASONS = ["vetter_flagged", "vetter_screened"];

// "Open in Vetter" on review items that Vetter flagged, shown below the
// "Add note" button. Admins only: moderators can't open plugin admin pages.
//
// Discourse's plugin slot sits between the note box and "Add note", so the
// button is rendered into the note form's container instead (after the
// form). If that container isn't found, it stays in the slot.
export default class VetterOpenInVetter extends Component {
  @service currentUser;

  @tracked target = null;
  @tracked inline = false;

  findTarget = modifier((element) => {
    const container = element.closest(".reviewable-note-form");
    next(() => {
      if (container) {
        this.target = container;
      } else {
        this.inline = true;
      }
    });
  });

  get reviewable() {
    return this.args.outletArgs?.reviewable;
  }

  get username() {
    return this.reviewable?.payload?.username;
  }

  get show() {
    const r = this.reviewable;
    if (!this.currentUser?.admin || r?.type !== "ReviewableUser") {
      return false;
    }
    if (!this.username) {
      return false;
    }
    const scores = r.reviewable_scores;
    if (!scores) {
      return true;
    }
    return scores.some((s) => VETTER_REASONS.includes(s.reason_type));
  }

  get url() {
    return getURL(
      `/admin/plugins/discourse-vetter/sign-ups?user=${encodeURIComponent(
        this.username
      )}`
    );
  }

  <template>
    {{#if this.show}}
      <span class="vetter-anchor" hidden {{this.findTarget}}></span>
      {{#if this.target}}
        {{#in-element this.target insertBefore=null}}
          <div class="vetter-open-in-vetter">
            <a class="btn btn-default btn-small" href={{this.url}}>
              {{dIcon "user-shield"}}
              {{i18n "vetter.open_in_vetter"}}
            </a>
          </div>
        {{/in-element}}
      {{else if this.inline}}
        <div class="vetter-open-in-vetter">
          <a class="btn btn-default btn-small" href={{this.url}}>
            {{dIcon "user-shield"}}
            {{i18n "vetter.open_in_vetter"}}
          </a>
        </div>
      {{/if}}
    {{/if}}
  </template>
}
