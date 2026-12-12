export default {
  resource: "admin.adminPlugins.show",
  path: "/plugins",
  map() {
    this.route("vetterAbuseipdb", { path: "abuseipdb" });
    this.route("vetterStopforumspam", { path: "stopforumspam" });
    this.route("vetterBlocklists", { path: "ip-lists" });
    this.route("vetterReporting", { path: "reporting" });
  },
};
