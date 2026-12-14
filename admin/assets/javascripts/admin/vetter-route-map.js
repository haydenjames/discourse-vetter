export default {
  resource: "admin.adminPlugins.show",
  path: "/plugins",
  map() {
    this.route("vetterSignups", { path: "sign-ups" });
    this.route("vetterStatus", { path: "status" });
    this.route("vetterAbuseipdb", { path: "abuseipdb" });
    this.route("vetterStopforumspam", { path: "stopforumspam" });
    this.route("vetterBlocklists", { path: "ip-lists" });
    this.route("vetterReporting", { path: "reporting" });
    this.route("vetterCloudflare", { path: "cloudflare" });
  },
};
