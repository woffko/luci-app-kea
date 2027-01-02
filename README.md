# luci-app-kea

[![CI](https://github.com/woffko/luci-app-kea/actions/workflows/ci.yml/badge.svg)](https://github.com/woffko/luci-app-kea/actions/workflows/ci.yml)

LuCI application for managing the [ISC Kea](https://www.isc.org/kea/) DHCP server on OpenWrt.

> **Status: alpha (0.17.6).** Usable for testing on a lab router. Not ready to
> replace a production dnsmasq/odhcpd setup yet: see
> [Known limitations](#known-limitations).

The DHCPv4 page. Each interface has a tab; a reservation can be switched off
without deleting it.

<img src="docs/images/dhcp4.png" alt="DHCPv4 editor with a subnet, its pools, options and three reservations" width="820">

## Purpose

OpenWrt packages Kea but has no LuCI application for it. `kea-uci` only
provides on/off switches for the Kea daemons. Subnets, pools, reservations and
everything else live in Kea's JSON files.

This application adds a LuCI interface for the common DHCP settings and keeps
the JSON files reachable for everything else.

It is developed as a standalone package for now, with a later submission to
[openwrt/luci](https://github.com/openwrt/luci) as the goal.

## Requirements

- OpenWrt with LuCI.
- At least one of `kea-dhcp4`, `kea-dhcp6`, `kea-dhcp-ddns`, `kea-ctrl` from
  the OpenWrt packages feed.

`ucode-mod-socket`, `kea-uci` and `kea-lfc` are installed as dependencies. `kea-lfc` is needed
because the configuration files shipped with Kea enable lease file cleanup,
and the DHCP daemons do not start without it.

Tested on OpenWrt 25.12.7 and 25.12.6 x86-64 with Kea 3.0.4 (December 2026).
Earlier versions were tested on OpenWrt 25.12.3 with Kea 3.0.2.

You can also use [luci-rs](https://github.com/woffko/luci-rs) as the web interface. Install
luci-app-kea 0.17.6 or later there. Check [Upgrading](#upgrading) if
you are replacing an older version.

## Installation

The package is for OpenWrt 25.12 (`apk`). It contains no compiled code, so
the same file fits every router architecture.

### From a release

Download `luci-app-kea-<version>.apk` from the newest entry on the
[Releases page](https://github.com/woffko/luci-app-kea/releases). The
releases are marked as pre-releases while the application is alpha.

Copy the package to the router and install it there. The router fetches the
dependencies, `ucode-mod-socket`, `kea-uci` and `kea-lfc`, from the OpenWrt package
repositories:

```sh
scp -O luci-app-kea-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
apk update
apk add kea-dhcp4 kea-dhcp6 kea-hook-lease-cmds
apk add --allow-untrusted /tmp/luci-app-kea-*.apk
```

Choose the daemons you need. The example installs both DHCP servers
and `kea-hook-lease-cmds` for moving active leases. Add `kea-hook-ha`
for high availability. Reload LuCI and open **Services > Kea DHCP**.

Kea starts disabled in `/etc/config/kea`. Installing the app starts
nothing. Before enabling a daemon on **Services**, check the items below.

## Before you use it

### First start

1. Back up `/etc/config/dhcp`, `/etc/config/kea` and `/etc/kea/*.conf`.
2. Run one DHCP server per interface. Check **Services** and disable the
   competing DHCP service on each interface Kea will serve. **Keep dnsmasq
   running for DNS.** The app never stops dnsmasq or odhcpd for you.
3. Keep leases in `/var/lib/kea` and logs in `/var/log/kea`. Other paths
   can pass validation but stop Kea 3.0 from starting. The app warns you.
   To see Kea's messages on **Overview**, set **Log Output** to the system
   log on the **Global settings** tab of the DHCPv4 and DHCPv6 pages. Kea's
   default log file is in `/var/log/kea`, which OpenWrt does not have, so
   messages written there are lost.
4. On the same **Global settings** tab, set **Socket Retries** and
   **Socket Retry Wait**, for example 60 and 2000. The forms supply them
   for new listeners. Without them Kea may start before its interface
   and never listen.
5. For DHCPv6, Kea loses its server ID on reboot because `/var/lib/kea`
   is in memory. Clients renew later but keep their addresses. To avoid
   this, set `server-id` manually in **Configuration**.
   See [boot measurements](docs/STATUS.md#kea-at-boot-and-at-run-time).

Open **Overview** to check which daemons are listening and read the
latest messages.

## Features

Menu location: **Services > Kea DHCP**.

### State and services

**Overview** shows versions, hooks, file checks, listening sockets, HA
state and log messages. **Services** controls startup, reloads and restarts.
Enable individual Kea daemons there. Check what dnsmasq and odhcpd serve,
or start or restart them. Disable competing DHCP per interface in LuCI.

### DHCPv4 and DHCPv6

Each subnet or interface has its own tab for pools, gateway, DNS,
domain, timers, options and reservations. DHCPv4 reservations use a MAC
address, client ID, DUID, circuit ID or flex ID. DHCPv6 reservations use
a DUID, MAC address or flex ID. DHCPv6 also has prefix delegation pools.
The global tab
sets defaults, cleanup, logs, socket retries and
[client names in DNS](docs/DESIGN.md#client-names-in-dns).

Use **Remove example entries** to clear the sample entries shipped with
Kea. For a file with `<?include`, use **Configuration**. The editor
rejects includes and `run_script` paths outside the allowed directories.

### Leases and names

- **Leases**: the DHCPv4 and DHCPv6 leases in use, with remaining time,
  read from the lease files of Kea; also on the Overview page and on the
  status overview of LuCI, where the leases of dnsmasq are shown otherwise,
  each with a button that reserves its address in Kea.

To publish client names in dnsmasq, build `kea-hook-run-script` separately
and install [`kea-dnsmasq-hosts`](https://github.com/woffko/openwrt-ha-feed/blob/master/kea-dnsmasq-hosts/README.md) from the HA feed.
The helper needs the hook even on a single router. Neither package is
in the stock [OpenWrt Kea packages](https://github.com/openwrt/packages/tree/openwrt-25.12/net/kea).

### From dnsmasq to Kea

**Setup** builds the DHCPv4 configuration from dnsmasq's pools. It backs
up the file and asks before overwriting a configuration of your own.
Moving active leases requires `kea-hook-lease-cmds`. A hot standby setup
also needs `kea-hook-ha`. On a cluster, `ha-cluster` from the
[woffko fork of openwrt-ha-feed](https://github.com/woffko/openwrt-ha-feed) runs the same setup tool when
[switching to Kea](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#switching-between-dnsmasq-and-kea).

**Import dnsmasq** turns static leases from `/etc/config/dhcp` into DHCPv4
and DHCPv6 reservations. Review the result for each entry, then select
what to import. Import does not reload Kea.

### Saving changes

**Configuration** edits all four files as JSON and restores backups.
The forms preserve unedited settings. Disable a reservation or move it
by giving it an address in another subnet. Fields flag errors as you type
and warn about competing DHCP servers. **Show changes** previews the diff.

Kea checks each file before replacement, loading hooks for DHCP (`-T`).
The app keeps ten backups per file in `/etc/kea/backups/`. **Save & Apply**
reloads running daemons and checks whether they stayed up.

If the file changed while you were editing it, the app refuses to save.
LuCI shows changes you saved but have yet to apply at the top of every
page under **Unsaved Changes: Kea**. Open it to review the lines and
apply or undo the changes. Check [First start](#first-start) for file
locations and socket retries that can prevent a working start.

### High availability

With `kea-hook-ha`, the DHCPv4 and DHCPv6 pages have a tab for hot
standby, load balancing or passive backup. Set peer roles and timers
there. Edit other hook parameters as JSON.

| With Kea alone | With `ha-cluster` from the [woffko fork](https://github.com/woffko/openwrt-ha-feed) |
|---|---|
| Set up the peers on each router. Kea replicates leases. | [Fill in peers from the cluster](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#setting-up-keas-high-availability) and let the running cluster update its firewall rules for the listener ports. |
| Apply configuration changes on each router. | [Let the cluster manage DHCPv4](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#kea-as-the-dhcp-server) and optionally share one configuration. |

## One configuration for two routers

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

Use `ha-cluster` 2.0.0-r34 and `owsync` 1.3.0-r9 or later from the
[woffko feed](https://github.com/woffko/openwrt-ha-feed) on both routers. Older versions can apply unrelated
staged UCI changes on receipt. Restart owsync after the upgrade as
described in [Upgrading to r34](https://github.com/woffko/openwrt-ha-feed/blob/master/ha-cluster/README.md#notes-for-this-fork).

[What the routers share](docs/PAIR.md) explains startup, rollback and
conflicts. The primary pauses for two to three seconds on reload in
hot standby. If the partner cannot take over, the pages ask before
interrupting DHCP.

## For scripts and other packages

Use `setup-from-dnsmasq`, `import-dnsmasq` and `pair` from
`/usr/libexec/luci-app-kea/`. The app emits `kea.service` through procd.
See [command options and event consumers](docs/COMMANDS.md).

## Known limitations

- Client classes, option definitions, hooks, loggers and shared networks
  themselves have to be edited on the Configuration page. The DHCPv4 and
  DHCPv6 pages preserve them, and edit the subnets inside shared networks.
- Saving from the DHCPv4 and DHCPv6 pages removes comments from the file. The
  page tells you when the file has any.
- A file of more than about 47 KB, which is some 400 reservations, cannot be
  saved from the pages: the web server of OpenWrt takes 64 KB at once. The page
  says so, and the file has to be changed on the router.
- The value of a DHCP option is checked by Kea, not by the form: a mistake
  there is reported when you save.
- The import cannot convert a static lease with several MAC addresses, and
  it does not carry over per-host lease times or dnsmasq tags. It tells you
  which leases are affected.
- The **High availability** tab shows and edits one relationship per
  daemon. If the file contains several, use **Configuration** to edit it.
  Check **Overview** or **Services** for the state of the pair.
- In hot standby, the primary pauses for two to three seconds when it
  reads a new configuration. Comments stay on the local node.
- The Leases page is read only: it cannot remove a lease, and it does not
  show leases that ran out.
- English only. The source repository has a template for translations.

The full list is in [docs/STATUS.md](docs/STATUS.md).

In luci-rs, **Unsaved Changes: Kea** appears only on Kea pages.
Use **Reserve IP** on a Kea page. It does not work on the start page.

## Upgrading

To upgrade, install a newer package the same way. `apk del luci-app-kea`
removes the application; the Kea configuration and the backups in
`/etc/kea/backups/` stay.

After upgrading from 0.17.4 or earlier, log in to LuCI again. With
luci-rs, run `/etc/init.d/luci-rs-broker reload` once or reboot the router.

The pair's files survive a sysupgrade that keeps settings.
Upgrade both nodes together. Before downgrading, end the pair on
**Overview** and check both nodes.

## Users other than root

Read-only users see masked secrets.
A LuCI login other than root needs the ACL groups `unauthenticated`,
`luci-base` and `luci-app-kea` in `/etc/config/rpcd`. With
`luci-app-kea` alone, LuCI says that the login session expired.
Read access shows the state of the pair and the reasons for any
differences. The system log and detailed diagnostics require write
access because older messages can quote credentials.

## Other ways to install

### The development version

[Download a CI build](docs/INSTALL.md#the-development-version) with a GitHub account.

### Building it yourself

[Add the OpenWrt feed](docs/INSTALL.md#building-it-yourself) to build a tag or the current branch.

## Screenshots

What a save would change, before it is made.

<img src="docs/images/changes.png" alt="Dialog listing the lines of the configuration file that a save would change" width="820">

<img src="docs/images/pair.png" alt="Overview with the notice that the configurations of both nodes match" width="820">

The import of OpenWrt static leases. Every lease gets a state and, where it
cannot be imported, the reason.

<img src="docs/images/import.png" alt="Import page listing static leases with their states" width="820">

All pages are shown in [docs/SCREENSHOTS.md](docs/SCREENSHOTS.md).

## Documentation

- [CHANGELOG.md](CHANGELOG.md): what changed in each version.
- [docs/SCREENSHOTS.md](docs/SCREENSHOTS.md): every page.
- [docs/STATUS.md](docs/STATUS.md): what is implemented, known defects, what
  is missing.
- [Kea documentation](https://kea.readthedocs.io/)

### For developers

- [docs/ROADMAP.md](docs/ROADMAP.md): the work plan and open questions.
- [docs/PACKAGING.md](docs/PACKAGING.md): conformance with the OpenWrt and
  LuCI packaging rules.
- [docs/DESIGN.md](docs/DESIGN.md): intended behavior of each feature.
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md): building, deploying to a test
  target, checks, debugging.
- [docs/RELEASING.md](docs/RELEASING.md): version numbers and how a release
  is made.
- [docs/HISTORY.md](docs/HISTORY.md): development log.

## License

Apache-2.0.
