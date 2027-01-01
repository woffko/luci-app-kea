# Other ways to install

### The development version

Every CI run on `main` keeps the package it built for 90 days. It is what
the next release will be made from. Downloading it needs a GitHub account.

In the browser: open
[the CI runs of `main`](https://github.com/woffko/luci-app-kea/actions/workflows/ci.yml?query=branch%3Amain),
choose the newest run with a green mark, and download `luci-app-kea` under
**Artifacts**. It is a zip file with the package inside.

Or with the [GitHub CLI](https://cli.github.com/):

```sh
run=$(gh run list --repo woffko/luci-app-kea --workflow CI --branch main \
        --status success --limit 1 --json databaseId --jq '.[0].databaseId')
gh run download "$run" --repo woffko/luci-app-kea --name luci-app-kea --dir .
```

[Install it like a release](../README.md#installation).

### Building it yourself

The repository is an OpenWrt feed. In an OpenWrt tree that has the `luci`
and `packages` feeds, add it to `feeds.conf`:

```sh
cd /path/to/openwrt
[ -f feeds.conf ] || cp feeds.conf.default feeds.conf
echo "src-git kea https://github.com/woffko/luci-app-kea.git" >> feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a
make menuconfig
make package/luci-app-kea/compile V=s
```

In menuconfig, select a Kea daemon under **Network > IP Addresses and Names**
first. `luci-app-kea` appears under **LuCI > 3. Applications** only after
that.

The package is written to `bin/packages/<arch>/kea/`. Copy it to the router
and [install it like a release](../README.md#installation). `./scripts/feeds update kea` fetches a newer
version later.

The feed line above builds the development version. To build a release,
append its tag: `...luci-app-kea.git;<tag>`. This works for releases after
`v0.7.0`; up to that tag the package is at the root of the repository,
where the feed scripts do not find it.
