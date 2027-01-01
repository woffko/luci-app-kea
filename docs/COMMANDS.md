# For scripts and other packages

The setup and import commands in `/usr/libexec/luci-app-kea/` return
JSON and an exit status. Use `--dry-run` to preview either without writing.
`pair status` also prints JSON. `pair start`, `pair stop` and `pair retry`
report through the exit status and standard error.

```text
setup-from-dnsmasq [--dry-run] [--cluster FILE|-]
import-dnsmasq [--dry-run] [--include-review]
import-dnsmasq --leases [--leases-file FILE]
pair start|stop|retry|status
```

Pass the cluster nodes as a file or standard input to
[setup](DESIGN.md#setting-kea-up-from-dnsmasq). Review
[import options](DESIGN.md#the-import-from-a-shell) before
including entries that lose a setting. Use `pair status` to check a pair.

The app sends a [`kea.service` event](DESIGN.md#telling-other-packages-about-kea)
through procd. The running [cluster](https://github.com/woffko/openwrt-ha-feed) handles it with `kea_changed`.
[network-topology](https://github.com/woffko/network-topology) also listens for changes.
