import { withPluginApi } from "discourse/lib/plugin-api";

const PLUGIN_ID = "discourse-vetter";

export default {
  name: "vetter-admin-plugin-configuration-nav",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");
    if (!currentUser?.admin) {
      return;
    }

    withPluginApi((api) => {
      api.setAdminPluginIcon(PLUGIN_ID, "user-shield");
      api.addAdminPluginConfigurationNav(PLUGIN_ID, [
        { label: "admin.vetter.signups", route: "adminPlugins.show.vetterSignups" },
        { label: "admin.vetter.status", route: "adminPlugins.show.vetterStatus" },
        { label: "admin.vetter.abuseipdb", route: "adminPlugins.show.vetterAbuseipdb" },
        { label: "admin.vetter.stopforumspam", route: "adminPlugins.show.vetterStopforumspam" },
        { label: "admin.vetter.blocklists", route: "adminPlugins.show.vetterBlocklists" },
        { label: "admin.vetter.reporting", route: "adminPlugins.show.vetterReporting" },
        { label: "admin.vetter.cloudflare", route: "adminPlugins.show.vetterCloudflare" },
      ]);
    });
  },
};
