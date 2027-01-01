# One configuration for two routers

For this feature install `ha-cluster` from the [woffko fork](https://github.com/woffko/openwrt-ha-feed)
on both nodes. Kea exchanges leases by itself. A reservation, however,
belongs to the configuration. To make it available after failover,
have luci-app-kea copy changes between the two routers.

1. Set up high availability on both routers and install the same version of
   the application on them.
2. Open **Overview** on the router whose configuration is right and press
   **Use the configuration of this node for both**. Nothing is passed on
   before that.
3. From then on make a change on either router, with **Save & Apply**. The
   other one follows within seconds.

What to expect:

- Subnets, pools, options, reservations, hooks and loggers are shared, and
  which daemons are switched on, except for the switch of `kea-dhcp4`, which
  [`ha-cluster` sets](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#kea-as-the-dhcp-server). A router keeps only its server name and its own
  interface addresses.
- Each router checks a change with its own Kea and backs up the file it
  replaces. If Kea does not come up with the new one, the router goes back
  to the former file and both say so.
- The routers read a change one after the other. In `hot-standby` the
  primary stops answering for two to three seconds. Clients retry.
  While the partner cannot stand in, a router does not take a change from
  it, and **Save & Apply** and **Reload** on the pages ask before they
  interrupt DHCP.
- A router that was switched off asks its partner for a newer configuration
  before it answers clients. It waits 30 seconds at most.
- When both were changed while they could not reach each other, the later
  change counts. The other one is in the backups, and the page says so until
  you have read it.
- Use `ha-cluster` 2.0.0-r34 with the [fork's build of owsync](https://github.com/woffko/openwrt-ha-feed) 1.3.0-r9 or later on both
  routers. With older versions a change that arrives also makes the router
  apply every other change in its `/etc/config` that is still waiting, even
  one only typed with `uci set`. After the upgrade `owsync` has to be
  restarted, see "Upgrading to r34" in the
  [upgrade notes](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#notes-for-this-fork).

[How the pair works](DESIGN.md#one-configuration-for-a-pair) has the
details.
