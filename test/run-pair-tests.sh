#!/bin/sh

# The configuration of a high availability pair on two real systems: two
# OpenWrt machines with Kea, ha-cluster and owsync on a network of their own.
#
#   test/run-pair-tests.sh PACKAGE CLUSTER_PACKAGES   both machines, from
#                                                     nothing to switched off
#   test/run-pair-tests.sh --running [TEST...]        the tests only, on
#                                                     machines left running
#
# PACKAGE is the luci-app-kea package file. CLUSTER_PACKAGES is a directory
# with the package files of ha-cluster, luci-app-ha-cluster, owsync and
# keepalived: OpenWrt's own feeds do not have all of them, which is why this
# test is run by hand and not in the CI.
#
# With KEEP=1 the machines stay up for "--running".

# What is in single quotes here is expanded on the machines, not on this host.
# shellcheck disable=SC2016

set -eu

ROOT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
WORK="${KEA_PAIR_DIR:-${TMPDIR:-/tmp}/luci-app-kea-pair}"
NET="${KEA_PAIR_NET:-230.0.0.77:7777}"
PORT_ONE="${KEA_PAIR_PORT_ONE:-2323}"
PORT_TWO="${KEA_PAIR_PORT_TWO:-2324}"

# vm one|two COMMAND...: test/qemu-target.sh for that machine
vm() {
	case "$1" in
		one) port="$PORT_ONE" ;;
		two) port="$PORT_TWO" ;;
	esac
	node="$1"
	shift

	KEA_VM_DIR="$WORK/$node" KEA_VM_SSH_PORT="$port" KEA_VM_HTTP_PORT="$((port + 5858))" \
		KEA_VM_PAIR_NET="$NET" "$ROOT_DIR/test/qemu-target.sh" "$@"
}

on() {
	node="$1"
	shift
	vm "$node" ssh ". /tmp/pair-lib.sh; $*"
}

# What the machines run themselves.
library() {
	cat <<'E'
CONF=/etc/kea/kea-dhcp4.conf
PAIR=/usr/libexec/luci-app-kea/pair

lifetime() { sed -n 's/.*"valid-lifetime": *\([0-9]*\).*/\1/p' "$CONF" | head -n 1; }

live_lifetime() {
	ucode -e '
		import * as config from "luci.kea.config";
		import * as runtime from "luci.kea.runtime";
		let reply = runtime.control(config.context(), "dhcp4", "config-get");
		print(reply.arguments.Dhcp4.subnet4[0]["valid-lifetime"]);'
}

# Use the actual reload second even if the shell crosses a clock tick.
cold_save() {
	/etc/init.d/kea-pair stop || return 1
	ucode -e '
		import * as config from "luci.kea.config";
		import * as runtime from "luci.kea.runtime";
		let ctx = config.context();
		let cmd = name => runtime.control(ctx, "dhcp4", name);
		if (cmd("config-reload").result !== 0)
			exit(1);
		print(time() - cmd("status-get").arguments.reload);' > /tmp/reload-second || return 1
	edit "$1"
	touch -d "@$(cat /tmp/reload-second)" "$CONF"
	/etc/init.d/kea-pair start
}

# A previous reload can still be settling. A successful ubus call
# alone does not mean that Apply was accepted.
apply() {
	for attempt in $(seq 1 30); do
		reply="$(ubus call luci.kea setInitAction '{"action":"reload"}')" || return 1
		[ "$(echo "$reply" | jsonfilter -e '@.result')" = true ] && return 0
		[ "$(echo "$reply" | jsonfilter -e '@.reason')" = partner-away ] || break
		sleep 1
	done
	echo "Apply failed: $reply" >&2
	return 1
}

# Change the file as an editor does, behind the back of the application.
write() {
	sed "$1" "$CONF" > /etc/kea/edit.new
	chmod 600 /etc/kea/edit.new
	mv /etc/kea/edit.new "$CONF"
}

edit() { write "s/\"valid-lifetime\": *[0-9]*/\"valid-lifetime\": $1/"; }

serves() { ubus call luci.kea getDaemonState | grep -q hot-standby && ubus call luci.kea getDaemonState | grep -q '"status": "ready"'; }

status() { "$PAIR" status | jsonfilter -e "$1" 2>/dev/null; }

codes() {
	paste_codes="$(status '@.problems[*].node')"
	set -- $(status '@.problems[*].code')
	for one_node in $paste_codes; do printf '%s:%s ' "$one_node" "$1"; shift; done
}

# until SECONDS COMMAND...: whether the command succeeded in time
until_true() {
	limit="$1"; shift
	while ! eval "$*"; do
		limit=$((limit - 1))
		[ "$limit" -gt 0 ] || return 1
		sleep 1
	done
}

E
}

setup_node() {
	me="$1"
	other="$2"
	priority="$3"

	cat <<E
set -e
uci -q batch <<B
set network.pair=interface
set network.pair.device=br-pair
set network.pair.proto=static
set network.pair.ipaddr=10.77.0.$me/24
set network.brpair=device
set network.brpair.name=br-pair
set network.brpair.type=bridge
add_list network.brpair.ports=eth2
set dhcp.pair=dhcp
set dhcp.pair.interface=pair
set dhcp.pair.start=100
set dhcp.pair.limit=50
set dhcp.pair.leasetime=1h
set system.@system[0].hostname=node$me
add_list firewall.@zone[0].network=pair
B
uci commit
/etc/init.d/system reload
/etc/init.d/network reload
/etc/init.d/firewall reload 2>/dev/null
apk add --allow-untrusted /tmp/cluster/*.apk >/tmp/apk.log 2>&1 || { tail -n 5 /tmp/apk.log; exit 1; }
cat > /etc/config/ha-cluster <<B
config global 'config'
	option enabled '1'
	option node_priority '$priority'
	option encryption_key '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
	option lease_sync '0'
	option dhcp_backend 'kea'

config vrrp_instance 'main'
	option vrid '64'
	option interface 'pair'
	option priority '$priority'
	option nopreempt '1'
	option advert_int '1'

config vip
	option enabled '1'
	option vrrp_instance 'main'
	option interface 'pair'
	option address '10.77.0.5'
	option netmask '255.255.255.0'

config peer
	option name 'node$other'
	option address '10.77.0.$other'
	option source_address '10.77.0.$me'

config sync_group 'dhcp'
	list config_files 'dhcp'
B
/etc/init.d/ha-cluster enable
/etc/init.d/ha-cluster restart >/dev/null 2>&1
/usr/libexec/luci-app-kea/setup-from-dnsmasq > /tmp/setup.json || { cat /tmp/setup.json; exit 1; }
# The leases are Kea's from here on: dnsmasq keeps the port as long as it
# serves DHCP anywhere.
uci set dhcp.pair.dhcpv4=disabled
uci set dhcp.lan.dhcpv4=disabled
uci commit dhcp
/etc/init.d/dnsmasq restart
/etc/init.d/kea enable
uci set kea.dhcp4.disabled=0
uci commit kea
/etc/init.d/kea-pair start
# As the Services page does it: ha-cluster then switches dnsmasq's DHCP off
ubus call luci.kea setInitAction '{"action":"start"}'
E
}

prepare() {
	package="$1"
	cluster="$2"

	for node in one two; do
		(
			vm "$node" start
			vm "$node" setup "$package"
			library | vm "$node" ssh 'cat > /tmp/pair-lib.sh; mkdir -p /tmp/cluster'
			tar -C "$cluster" -cf - . | vm "$node" ssh 'tar xf - -C /tmp/cluster'
			if [ "$node" = one ]; then setup_node 1 2 110; else setup_node 2 1 100; fi | vm "$node" ssh 'sh -s'
		) > "$WORK/$node.log" 2>&1 &
	done

	wait

	for node in one two; do
		on "$node" 'until_true 60 "[ \"\$(status @.transport)\" = ok ] && serves"' || {
			echo "the machine \"$node\" is not ready:" >&2
			tail -n 20 "$WORK/$node.log" >&2
			exit 1
		}
	done
}

# ---- the tests ---------------------------------------------------------------

FAILED=0
COUNT=0

pass() { COUNT=$((COUNT + 1)); echo "ok $COUNT - $1"; }

fail() {
	COUNT=$((COUNT + 1))
	FAILED=$((FAILED + 1))
	echo "not ok $COUNT - $1"

	for node in one two; do
		echo "    $node: lifetime $(on "$node" lifetime) level $(on "$node" 'status @.level') problems $(on "$node" codes)"
		on "$node" 'logread | grep -E "kea-pair|owsync" | tail -n 6' | sed 's/^/      /'
	done
}

# check NAME COMMAND...
check() {
	name="$1"
	shift

	if "$@"; then pass "$name"; else fail "$name"; fi
}

# Both nodes have this lifetime in force and say that all is well.
same() {
	for node in one two; do
		on "$node" "until_true ${2:-40} '[ \"\$(lifetime)\" = $1 ] && [ \"\$(status @.level)\" = ok ]'" || return 1
	done
}

own_parts() {
	[ "$(on one 'grep -c -e "br-pair/10.77.0.1\"" -e "this-server-name\": \"ha-10-77-0-1" $CONF')" = 2 ] &&
		[ "$(on two 'grep -c -e "br-pair/10.77.0.2\"" -e "this-server-name\": \"ha-10-77-0-2" $CONF')" = 2 ]
}

says() {
	on "$1" "until_true ${3:-30} 'codes | grep -q \"$2\"'"
}

test_start() {
	on two 'edit 1234; apply'
	on one 'edit 3600; apply && $PAIR start'
	check "the node where the pair is started gives its configuration" same 3600
	check "each node keeps its own name and address" own_parts
	check "the file of the pair is readable for root only" on two '[ "$(ls -l /etc/config/kea-pair | cut -c1-10)" = "-rw-------" ]'
}

test_edits() {
	on one 'edit 3601; apply'
	check "an edit on the first node reaches the second" same 3601
	on two 'edit 3602; apply'
	check "an edit on the second node reaches the first" same 3602
}

test_pages() {
	base="$(on two "ubus call luci.kea getConfigRaw '{\"name\":\"dhcp4\"}' | jsonfilter -e @.revision")"
	on one 'edit 3603; apply'
	same 3603 || true
	check "a page that was open meanwhile does not undo the edit of the partner" \
		on two "ucode -e '
			import { connect } from \"ubus\"; import * as fs from \"fs\";
			let reply = connect().call(\"luci.kea\", \"saveConfig\", { name: \"dhcp4\", content: fs.readfile(\"/etc/kea/kea-dhcp4.conf\"), base: \"$base\" });
			exit(reply.result === false && reply.changed === true ? 0 : 1);'"
	on two "ubus call luci.kea reserveLease '{\"family\":\"dhcp4\",\"identifier\":\"00:11:22:33:44:55\",\"address\":\"10.77.0.40\",\"hostname\":\"printer\"}' >/dev/null; apply"
	check "a reservation made from a lease reaches the partner" \
		on one 'until_true 40 "grep -q 00:11:22:33:44:55 $CONF && [ \"\$(status @.level)\" = ok ]"'
}

test_unapplied() {
	on one 'edit 3610'
	check "a saved change that is not applied is told" says two 'ha-10-77-0-1:not-applied'
	check "and does not get to the partner" on two '[ "$(lifetime)" != 3610 ]'
	on one apply
	check "it does once it is applied" same 3610
	on one 'edit 3611; edit 3610; apply'
	check "a file changed back to what Kea runs with counts as applied" same 3610 60
}

test_refused() {
	# A node that lacks something the configuration needs
	on two 'mv /usr/lib/kea/hooks/libdhcp_lease_cmds.so /tmp/'
	on one 'edit 3620; apply'
	check "a node that cannot take the configuration says so" says one 'ha-10-77-0-2:invalid'
	check "and goes on with its own" on two '[ "$(lifetime)" = 3610 ] && serves'
	on two 'mv /tmp/libdhcp_lease_cmds.so /usr/lib/kea/hooks/; $PAIR retry'
	check "it takes it when asked again" same 3620
}

test_rollback() {
	# Kea accepts the file and does not start with it, on this node only
	on two 'mkdir -p /var/lib/kea/pair-test.csv'
	on one 'write "s/\"lfc-interval\": *3600/\"name\": \"pair-test.csv\", &/"; edit 3630; apply'
	check "a node whose Kea does not come up goes back" says one 'ha-10-77-0-2:does-not-run' 90
	check "and serves with its former file" \
		on two 'until_true 30 "[ \"\$(lifetime)\" = 3620 ] && serves"'
	on two 'rmdir /var/lib/kea/pair-test.csv'
	on one 'write "s/\"name\": \"pair-test.csv\", //"; edit 3631; apply'
	check "the next version is taken" same 3631 60
}

test_apart() {
	on two 'ip link set eth2 down'
	sleep 2
	# Exercise independent changes made outside LuCI. Its Apply action
	# now defers a reload while no HA partner is available.
	on one 'edit 3640; sleep 2; /etc/init.d/kea reload'
	sleep 3
	on two 'edit 3641; sleep 2; /etc/init.d/kea reload'
	sleep 3
	on two 'ip link set eth2 up'
	check "of two edits made apart the later one counts" same 3641 90
	check "and the node says which edit was replaced" on two '[ "$(status "@.lost[0].node")" = ha-10-77-0-1 ]'
	backup="$(on one 'status "@.lost[0].backup"')"
	check "the replaced edit is in the named backup" on one "grep -q '\"valid-lifetime\": 3640' /etc/kea/backups/kea-dhcp4.$backup.conf"
}

test_port() {
	# The servers lose each other as soon as one of them has the new port
	on one 'write "s/:800\([0-9]\)\//:801\1\//"; edit 3642; apply'
	check "another port for high availability gets to the partner" same 3642 120
	check "and the servers find each other again" on two 'until_true 60 serves'
	on one 'write "s/:801\([0-9]\)\//:800\1\//"; edit 3643; apply'
	check "also on the way back" same 3643 120
}

test_cold() {
	old="$(on one live_lifetime)"
	next=$((old + 1))
	on one "cold_save $next"
	check "a cold service reports a same-second save as pending" says two 'ha-10-77-0-1:not-applied'
	check "the source still serves its earlier configuration" on one \
		"[ \"\$(lifetime)\" = $next ] && [ \"\$(live_lifetime)\" = $old ]"
	check "the partner keeps its previous file and live settings" on two \
		"[ \"\$(lifetime)\" = $old ] && [ \"\$(live_lifetime)\" = $old ]"
	on one apply
	check "an explicit Apply clears the pending change" same "$next"
	check "Kea reports the new lifetime on the partner" on two "[ \"\$(live_lifetime)\" = $next ]"
}

test_cluster() {
	on two '/etc/init.d/ha-cluster stop; uci -q delete ha-cluster.kea; uci commit ha-cluster; $PAIR prepare; sleep 3'
	check "a cluster somebody stopped is not started" \
		on two '! ubus call service list "{\"name\":\"ha-cluster\"}" | grep -q "running\": true" &&
			[ "$(uci -q get ha-cluster.kea.config_files)" = kea-pair ]'
	on two '/etc/init.d/ha-cluster start >/dev/null 2>&1; until_true 30 "[ \"\$(status @.transport)\" = ok ]"'
}

# What a node does from its first moment on: whether Kea answers clients,
# and which file it has then.
watcher() {
	cat <<'E'
import * as fs from 'fs';
import * as config from 'luci.kea.config';
import * as runtime from 'luci.kea.runtime';

const ctx = config.context();
let last = null;

while (clock(true)[0] < 120) {
	let state = runtime.daemon_state(runtime.control(ctx, 'dhcp4', 'status-get'));
	let lifetime = match(fs.readfile(config.path(ctx, 'dhcp4')) ?? '', /"valid-lifetime": *([0-9]+)/)?.[1];
	let line = !state.reachable ? 'away' :
		(state.serving && state.ha[0].local.state in [ 'hot-standby', 'partner-down' ] ? 'serves ' : 'waits ') + lifetime;

	if (line != last) {
		let file = fs.open('/tmp/watched', 'a');

		file.write(line + '\n');
		file.close();
		last = line;
	}

	sleep(200);
}
E
}

test_return() {
	watcher | vm two ssh 'cat > /root/watch.uc
		printf "#!/bin/sh /etc/rc.common\nSTART=11\nstart() { ucode /root/watch.uc >/dev/null 2>&1 & }\n" > /etc/init.d/watch
		chmod 755 /etc/init.d/watch; /etc/init.d/watch enable'
	old="$(on two lifetime)"
	# The second node is switched off while the first one is changed.
	# In the background there: a connection to a machine that goes down
	# without a word would never end.
	on two 'sync; (sleep 1; reboot -f) >/dev/null 2>&1 &'
	sleep 3
	# This is an administrative change outside LuCI while the peer is away.
	on one 'edit 3650; sleep 2; /etc/init.d/kea reload'
	limit=60
	# A machine that is just starting may take a connection and drop it.
	until library | vm two ssh 'cat > /tmp/pair-lib.sh && [ -s /tmp/pair-lib.sh ]' 2>/dev/null; do
		limit=$((limit - 1))
		[ "$limit" -gt 0 ] || break
		sleep 1
	done
	check "a node that was away takes the present configuration" same 3650 90
	check "it answers with that one" on two 'until_true 30 "grep -qx \"serves 3650\" /tmp/watched"'
	check "it never did with its former one" on two "! grep -qx 'serves $old' /tmp/watched"
	on two '/etc/init.d/watch disable; rm -f /etc/init.d/watch /root/watch.uc'
}

test_leave() {
	on two 'apk del luci-app-kea >/dev/null 2>&1'
	check "the partner of a node without the application says so" says one 'ha-10-77-0-2:left'
	check "Kea goes on there" on two 'pidof kea-dhcp4 >/dev/null'
	check "and nothing of the pair is left there" on two \
		'[ ! -e /etc/config/kea-pair ] && [ ! -e /etc/kea/pair ] && ! uci -q get ha-cluster.kea'
}

run_tests() {
	for name in "$@"; do
		echo "# $name"
		"test_$name"
	done

	echo "# $((COUNT - FAILED)) of $COUNT passed"
	[ "$FAILED" = 0 ]
}

# "leave" is the last: it takes the application off one machine.
TESTS="start edits pages unapplied refused rollback apart port cold cluster return leave"

if [ "${1:-}" = "--running" ]; then
	shift
	for node in one two; do library | vm "$node" ssh 'cat > /tmp/pair-lib.sh'; done
	# shellcheck disable=SC2086  # a list of names
	[ $# -gt 0 ] || set -- $TESTS
	run_tests "$@"
	exit
fi

if [ $# -ne 2 ] || [ ! -f "$1" ] || [ ! -d "$2" ]; then
	sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
fi

mkdir -p "$WORK/one" "$WORK/two"

if [ "${KEEP:-0}" != 1 ]; then
	trap 'vm one stop; vm two stop' EXIT
fi

prepare "$1" "$2"
# shellcheck disable=SC2086  # a list of names
run_tests $TESTS
