import Component from "@glimmer/component";
import { service } from "@ember/service";
import getURL from "discourse/lib/get-url";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";

const VETTER_REASONS = ["vetter_flagged", "vetter_screened"];

// "Open in Vetter" under the note box of review items that Vetter flagged.
// Admins only: moderators can't open plugin admin pages.
export default class VetterOpenInVetter extends Component {
  @service currentUser;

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
      <div class="vetter-open-in-vetter">
        <a class="btn btn-default btn-small" href={{this.url}}>
          {{dIcon "user-shield"}}
          {{i18n "vetter.open_in_vetter"}}
        </a>
      </div>
    {{/if}}
  </template>
}
