import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import AdminAreaSettings from "discourse/admin/components/admin-area-settings";

// One tab of the plugin's admin page: Discourse's own settings list,
// filtered to the settings in a single area.
export default class VetterAreaSettings extends Component {
  @tracked filter = "";

  @action
  filterChanged(filter) {
    this.filter = filter;
  }

  <template>
    <div
      class="content-body admin-plugin-config-area__settings admin-detail pull-left"
    >
      <AdminAreaSettings
        @area={{@area}}
        @plugin="discourse-vetter"
        @path={{@path}}
        @filter={{this.filter}}
        @adminSettingsFilterChangedCallback={{this.filterChanged}}
      />
    </div>
  </template>
}
