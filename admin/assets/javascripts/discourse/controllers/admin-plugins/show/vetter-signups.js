import Controller from "@ember/controller";

// Lets links such as /admin/plugins/discourse-vetter/sign-ups?filter=waiting
// (used in review queue reasons) open the Sign-ups tab on that filter.
export default class AdminPluginsShowVetterSignupsController extends Controller {
  queryParams = ["filter", "user"];
  filter = null;
  user = null;
}
