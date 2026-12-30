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
# With KEEP=1 the machines stay up for "--running". PAIR_TESTS names the tests
# to run, "start" first; the default is all of them. With other machines
# (KEA_PAIR_DIR, KEA_PAIR_NET, KEA_PAIR_PORT_ONE and _TWO) several parts can
# run at the same time.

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

# What Kea runs with is the file it was started with, some seconds ago, and
# nobody had it read one since. A file that is saved in the moment before a
# new process opens it is read by that process, which nobody can prevent.
read_at_start_only() {
	ucode -e '
		import * as config from "luci.kea.config";
		import * as runtime from "luci.kea.runtime";
		let said = runtime.control(config.context(), "dhcp4", "status-get").arguments;
		exit(said.uptime >= 7 && said.uptime - said.reload <= 1 ? 0 : 1);'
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

# As the button of the pages: they ask first when the partner cannot stand
# in, and the user says yes. A daemon that the reload leaves alone is started
# again.
apply() {
	for action in reload restart; do
		reply="$(ubus call luci.kea setInitAction "{\"action\":\"$action\",\"anyway\":true}")" || return 1
		[ "$(echo "$reply" | jsonfilter -e '@.result')" = true ] || { echo "Apply failed: $reply" >&2; return 1; }
		[ -n "$(echo "$reply" | jsonfilter -e '@.left[0]' 2>/dev/null)" ] || return 0
	done
}

# What a page is told before it applies anything: a reason to ask, or "". Then
# it is done.
objection() { ubus call luci.kea setInitAction "{\"action\":\"${1:-reload}\"}" | jsonfilter -e '@.reason'; }

ha_says() { ubus call luci.kea getDaemonState | grep -q "$1"; }

# A command for Kea, as text of ucode: tell "{ command: 'dhcp-enable' }"
tell() {
	ucode -e "
		import * as config from 'luci.kea.config';
		import * as runtime from 'luci.kea.runtime';
		let given = $1;
		print(runtime.control(config.context(), 'dhcp4', given));"
}

# What Kea runs with and one member more, without a file, as from a program
# that knows nothing of files.
give() {
	ucode -e '
		import * as config from "luci.kea.config";
		import * as runtime from "luci.kea.runtime";
		let ctx = config.context();
		let runs = runtime.control(ctx, "dhcp4", "config-get").arguments;
		delete runs.hash;
		runs.Dhcp4["cache-threshold"] = 0.3;
		let reply = runtime.control(ctx, "dhcp4", { command: "config-set", arguments: runs });
		exit(reply.result === 0 ? 0 : 1);'
}

# Change the file as an editor does, behind the back of the application.
write() {
	sed "$1" "$CONF" > /etc/kea/edit.new
	chmod 600 /etc/kea/edit.new
	mv /etc/kea/edit.new "$CONF"
}

edit() { write "s/\"valid-lifetime\": *[0-9]*/\"valid-lifetime\": $1/"; }

# The same on a page, with "Save" and nothing more
page_save() {
	ucode -e "
		import { connect } from 'ubus'; import * as fs from 'fs';
		let text = replace(fs.readfile('$CONF'), /\"valid-lifetime\": *[0-9]+/, '\"valid-lifetime\": $1');
		exit(connect().call('luci.kea', 'saveConfig', { name: 'dhcp4', content: text, base: '' })?.result === true ? 0 : 1);"
}

# What the note at the top of the pages tells
waits() { ubus call luci.kea getWaiting | jsonfilter -e '@.waiting[*].name' | tr '\n' ' '; }

# "Revert" there
take_back() {
	ucode -e "
		import { connect } from 'ubus';
		let bus = connect();
		let seen = map(bus.call('luci.kea', 'getWaitingRaw', {}).waiting, item => ({ name: item.name, kind: item.kind, revision: item.revision }));
		exit(length(seen) && bus.call('luci.kea', 'revertWaiting', { seen })?.result === true ? 0 : 1);"
}

# Until a second has just begun
new_second() { ucode -e 'while (clock()[1] > 50000000) sleep(5);'; }

# set_clock SECONDS: by how much, back with a minus
set_clock() { date -s "@$(($(date +%s) + $1))" >/dev/null; }

terminated() { ubus call luci.kea getDaemonState | jsonfilter -e '@.daemons.dhcp4.ha[*].local.state' | grep -q terminated; }

serves() { ubus call luci.kea getDaemonState | grep -q hot-standby && ubus call luci.kea getDaemonState | grep -q '"status": "ready"'; }

status() { "$PAIR" status | jsonfilter -e "$1" 2>/dev/null; }

# The backup of what a version of the partner replaced last: replaced 1|2
replaced() { status "@.lost[@.node=\"ha-10-77-0-$1\"].backup" | head -n 1; }

codes() {
	paste_codes="$(status '@.problems[*].node')"
	set -- $(status '@.problems[*].code')
	for one_node in $paste_codes; do printf '%s:%s ' "$one_node" "$1"; shift; done
}

# Whether a session this node has begun with the other one waits at the pipe of
# test_leave: what the partner sent, the list of its files, is not read.
held() {
	ucode -e '
		import { readfile } from "fs";
		let unread = () => match(readfile("/proc/net/tcp"), / 01004D0A:10E1 01 [0-9A-F]+:([0-9A-F]+) /)?.[1] ?? "00000000";
		for (let i = 0; i < 300; i++) {
			let seen = unread();
			sleep(100);
			if (seen != "00000000" && seen == unread())
				exit(0);
		}
		exit(1);'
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
# rpcd answers for ha-cluster. Now and then it hangs when it starts while apk
# still writes one of its plugins, and only a restart helps then, no reload.
tries=15
until /usr/libexec/luci-app-kea/setup-from-dnsmasq > /tmp/setup.json; do
	tries=\$((tries - 1))
	[ "\$tries" -gt 0 ] || { cat /tmp/setup.json; exit 1; }
	[ \$((tries % 5)) -gt 0 ] || /etc/init.d/rpcd restart
	sleep 2
done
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
		on "$node" 'logread | grep -E "kea-pair|owsync" | tail -n 40' | sed 's/^/      /'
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

	# Saved before the service of the pair had a look at the one before
	lease=3612
	for pause in 0 700; do
		on one "until_true 60 serves; edit $lease; apply; ucode -e 'sleep($pause)'; edit $((lease + 1))"
		check "a change saved ${pause} ms after another was applied is not applied along" on one \
			"sleep 9; { [ \"\$(live_lifetime)\" = $lease ] || read_at_start_only; } && [ \"\$(status @.level)\" = wait ]"
		check "and does not get to the partner" on two "[ \"\$(lifetime)\" != $((lease + 1)) ]"
		on one apply
		check "it does once it is applied" same $((lease + 1)) 60
		lease=$((lease + 2))
	done
}

# The note at the top of the pages, and what its dialog does
test_waiting() {
	former="$(on one lifetime)"
	processes="$(on one 'pidof kea-dhcp4') $(on two 'pidof kea-dhcp4')"
	on one 'page_save 3691'
	check "a change that is saved on a page waits there" on one '[ "$(waits)" = "dhcp4 " ]'
	check "and the pair says so on both nodes" says two 'ha-10-77-0-1:not-applied'
	on one take_back
	check "taken back, it leaves the pair as it was" same "$former" 60
	check "with nothing waiting" on one '[ -z "$(waits)" ]'
	check "and no Kea started again" [ "$processes" = "$(on one 'pidof kea-dhcp4') $(on two 'pidof kea-dhcp4')" ]

	on one 'page_save 3692; page_save 3693; apply'
	check "one that is applied gets to the partner" same 3693 60
	check "and waits on neither node" eval '[ -z "$(on one waits)" ] && [ -z "$(on two waits)" ]'

	# Saved on one node and not applied, then changed and applied on the other: to
	# take the first one back must not undo the second one.
	on one 'page_save 3696'
	check "a change that waits on one node is known to the other" says two 'ha-10-77-0-1:not-applied'
	on two 'edit 3697; apply'
	on one take_back || true
	check "one that is taken back does not undo what the partner changed meanwhile" same 3697 90
	check "and waits nowhere" eval '[ -z "$(on one waits)" ] && [ -z "$(on two waits)" ]'

	# Kept back on one node, and replaced by a later one of the other
	on two 'page_save 3694; sleep 4'
	on one 'edit 3695; apply'
	on two 'sleep 6; apply'
	check "with a change on both nodes the pair settles" on two \
		'until_true 90 "[ \"\$(status @.level)\" = ok ]" && [ -z "$(waits)" ]'
	settled="$(on two lifetime)"
	check "on one of them" same "$settled" 60
}

# A slow router: the next change is saved before Kea gets to read its file.
test_slow() {
	on one 'until_true 60 serves; mv /usr/sbin/kea-dhcp4 /usr/sbin/kea-dhcp4.real
		printf "#!/bin/sh\nsleep 3\nexec /usr/sbin/kea-dhcp4.real \"\$@\"\n" > /usr/sbin/kea-dhcp4
		chmod 755 /usr/sbin/kea-dhcp4; edit 3660; apply; sleep 1; edit 3661'
	check "a later change that a slow Kea finds when it starts is not taken for applied" on one \
		'sleep 12; [ "$(live_lifetime)" = 3661 ] && [ "$(status @.level)" = wait ]'
	check "nor when the service of the pair is started again" on one \
		'/etc/init.d/kea-pair restart; sleep 8; [ "$(status @.level)" = wait ]'
	check "and it does not get to the partner" on two '[ "$(lifetime)" != 3661 ] && [ "$(live_lifetime)" != 3661 ]'
	on one 'apply'
	check "it does once it is applied" same 3661 60

	# Kea starts in the second of the change, and reads it some seconds later.
	# What is taken away goes on by default.
	on one 'write "s/\"valid-lifetime\"/\"match-client-id\": true, &/"; apply'
	check "a default that is written out gets to the partner" on two \
		'until_true 60 "grep -q match-client-id $CONF && [ \"\$(status @.level)\" = ok ]"'
	on one 'until_true 60 serves; sleep 12; new_second
		write "s/\"match-client-id\": true, //"; /etc/init.d/kea reload'
	check "and so does a script that takes it out and reloads the slow Kea in the same second" on two \
		'until_true 60 "! grep -q match-client-id $CONF && [ \"\$(status @.level)\" = ok ]"'
	on one 'mv /usr/sbin/kea-dhcp4.real /usr/sbin/kea-dhcp4'
}

# The clock is set while everything runs. More than half a minute between the
# nodes is too much for Kea, so one that stands alone has the large step.
test_clock() {
	for node in one two; do on "$node" '/etc/init.d/sysntpd stop; until_true 60 serves'; done

	on one 'edit 3670; tell "{ command: \"config-reload\" }" >/dev/null; until_true 20 "[ \"\$(status @.level)\" = ok ]"
		edit 3671; tell "{ command: \"config-reload\" }" >/dev/null; sleep 3; set_clock -4; edit 3672'
	check "a change saved after the clock was set back is not taken for applied" on one \
		'sleep 8; [ "$(live_lifetime)" = 3671 ] && [ "$(status @.level)" = wait ]'
	check "nor when it is right again and the service was started again" on one \
		'set_clock 4; /etc/init.d/kea-pair restart; sleep 8; [ "$(status @.level)" = wait ]'
	check "and it does not get to the partner" on two '[ "$(lifetime)" != 3672 ]'
	on one apply
	check "it does once it is applied" same 3672 60

	on two '/etc/init.d/kea stop'
	check "a file nobody changed is known as such with the clock set back and other rights" on one \
		'until_true 90 "ha_says partner-down"; pid="$(pidof kea-dhcp4)"; set_clock -15; chmod 640 "$CONF"; sleep 5
			said="$(objection)"; sleep 2; chmod 600 "$CONF"; [ -z "$said" ] && [ "$(pidof kea-dhcp4)" = "$pid" ]'
	check "a remark is not, with the clock set forward" on one \
		'write "1i // a remark"; set_clock 75; sleep 5; said="$(objection)"; set_clock -60; [ "$said" = partner-away ]'
	on two '/etc/init.d/kea start'
	on one 'write "/^\/\/ a remark/d"'
	check "both are the same afterwards" same 3672 120

	# Some time after the step, and with nothing but the time to tell it by
	on one 'until_true 60 serves; set_clock -10; sleep 12; edit 3673; sleep 3
		tell "{ command: \"config-reload\" }" >/dev/null'
	check "a change that Kea has read counts as applied with the clock set back before" same 3673 30
	on one 'set_clock 10'
	for node in one two; do on "$node" '/etc/init.d/sysntpd start'; done
}

test_refused() {
	# A node that lacks something the configuration needs
	on two 'mv /usr/lib/kea/hooks/libdhcp_lease_cmds.so /tmp/'
	former="$(on two lifetime)" process="$(on two 'pidof kea-dhcp4')"
	on one 'edit 3620; apply'
	check "a node that cannot take the configuration says so" says one 'ha-10-77-0-2:invalid'
	check "and goes on with its own" on two "[ \"\$(lifetime)\" = $former ] && [ \"\$(pidof kea-dhcp4)\" = \"$process\" ] && until_true 30 serves"
	on two 'mv /tmp/libdhcp_lease_cmds.so /usr/lib/kea/hooks/; $PAIR retry'
	check "it takes it when asked again" same 3620
}

test_rollback() {
	# Kea accepts the file and does not start with it, on this node only
	on two 'mkdir -p /var/lib/kea/pair-test.csv'
	former="$(on two lifetime)"
	on one 'write "s/\"lfc-interval\": *3600/\"name\": \"pair-test.csv\", &/"; edit 3630; apply'
	check "a node whose Kea does not come up goes back" says one 'ha-10-77-0-2:does-not-run' 90
	check "and serves with its former file" \
		on two "until_true 30 '[ \"\$(lifetime)\" = $former ] && serves'"

	# Now with a change on that node that nobody applied
	noted="$(on two 'replaced 2')"
	on two 'edit 3632; sleep 5'
	on one 'edit 3633; apply'
	check "a node with a change that waits goes back, too" \
		on two "until_true 90 '[ \"\$(replaced 2)\" != \"$noted\" ]' && until_true 30 serves"
	check "to what its Kea ran with, and not to the change" \
		on two "[ \"\$(lifetime)\" = $former ] && [ \"\$(live_lifetime)\" = $former ]"
	check "which does not get to the partner" on one '[ "$(lifetime)" = 3633 ] && [ "$(live_lifetime)" = 3633 ]'
	check "and is in the named backup" \
		on two 'grep -q "\"valid-lifetime\": 3632" "/etc/kea/backups/kea-dhcp4.$(replaced 2).conf"'
	on two 'rmdir /var/lib/kea/pair-test.csv'
	on one 'write "s/\"name\": \"pair-test.csv\", //"; edit 3631; apply'
	check "the next version is taken" same 3631 60
}

test_apart() {
	# Both make their change from a file that had the time of a system whose clock
	# is a day ahead.
	on one 'edit 3638; touch -d "@$(($(date +%s) + 86400))" "$CONF"; apply'
	check "a file with a time to come gets to the partner" same 3638 60
	on two 'ip link set eth2 down'
	sleep 2
	on one 'edit 3640; apply'
	sleep 3
	on two 'edit 3641; apply'
	sleep 3
	on two 'ip link set eth2 up'
	check "of two edits made apart the later one counts" same 3641 90
	check "and the node says which edit was replaced" on two '[ -n "$(replaced 1)" ]'
	backup="$(on one 'replaced 1')"
	check "the replaced edit is in the named backup" on one "grep -q '\"valid-lifetime\": 3640' /etc/kea/backups/kea-dhcp4.$backup.conf"
}

test_port() {
	# The servers lose each other as soon as one of them has the new port
	on one 'write "s/:800\([0-9]\)\//:801\1\//"; edit 3642; apply'
	check "another port for high availability gets to the partner" same 3642 120
	check "and the servers find each other again" on two 'until_true 60 serves'
	# On the way back the partner hears of it only when the servers have
	# lost each other over it.
	on two '/etc/init.d/kea-pair stop'
	on one 'write "s/:801\([0-9]\)\//:800\1\//"; edit 3643; apply'
	check "a port that only one of them has parts the servers" on two \
		'until_true 60 "ubus call luci.kea getDaemonState | grep -q \"\\\"interrupted\\\": true\""'
	on two '/etc/init.d/kea-pair start'
	check "and the change still gets to the partner" same 3643 120
	check "which brings them together again" on two 'until_true 60 serves'
}

# Kea 3.0.4 stays in touch with a partner that has another password, or none.
test_password() {
	on one 'write "s/\"url\": *\"/\"basic-auth-user\": \"ha\", \"basic-auth-password\": \"first\", &/"; edit 3644; apply'
	check "a password for high availability gets to the partner" same 3644 120
	on one 'write "s/\"first\"/\"second\"/"; edit 3645; apply'
	check "so does another one" same 3645 120
	check "the servers serve on with it" on two 'until_true 60 serves'
	check "and nobody without write access sees it" on two \
		'! ubus call luci.kea getConfig "{\"name\":\"dhcp4\"}" | grep -q second && ! "$PAIR" status | grep -q second'
	on one 'write "s/\"basic-auth-user\": \"ha\", \"basic-auth-password\": \"second\", //"; edit 3646; apply'
	check "and none again" same 3646 120
}

test_maintenance() {
	on one 'until_true 60 serves'
	on two 'until_true 60 serves; tell "{ command: \"ha-maintenance-start\" }" >/dev/null'
	check "a server in maintenance is no fault of the pair" on one \
		'until_true 15 "ubus call luci.kea getDaemonState | grep -q in-maintenance"; sleep 8
			"$PAIR" status > /tmp/said; [ "$(status @.level)" = ok ]'
	check "a reload with nothing to read leaves it alone" on one '[ -z "$(objection)" ] && sleep 2 && ha_says in-maintenance'
	check "a page asks before it ends the maintenance" on one '[ "$(objection restart)" = maintenance ] && ha_says in-maintenance'
	on two 'edit 3647; apply'
	sleep 5
	on two 'tell "{ command: \"ha-maintenance-cancel\" }" >/dev/null'
	check "a change made meanwhile gets there afterwards" same 3647 120
}

# The other router is off, perhaps for good: this one is still managed.
test_away() {
	on two '/etc/init.d/kea stop'
	check "what a page asked for while Kea ran does not start it again" on two \
		'until_true 20 "! pidof kea-dhcp4 >/dev/null"
			for action in reload start restart; do
				[ "$(ubus call luci.kea setInitAction "{\"action\":\"$action\",\"running\":true}" | jsonfilter -e @.stopped)" = true ] || exit 1
			done; sleep 2; ! pidof kea-dhcp4'
	check "a page asks before a reload that leaves the clients alone" on one \
		'until_true 60 "ha_says partner-down"; edit 3648; [ "$(objection)" = partner-away ] && [ "$(live_lifetime)" != 3648 ]'
	check "and before a start, which is the same for a Kea that runs" on one \
		'[ "$(objection start)" = partner-away ] && sleep 3 && [ "$(live_lifetime)" != 3648 ]'
	on one apply
	check "and does it when the user wants it" on one 'until_true 30 "[ \"\$(live_lifetime)\" = 3648 ]"'
	check "a reload that finds nothing new is not asked about, however often" on one \
		'until_true 90 "ha_says partner-down"; pid="$(pidof kea-dhcp4)"; [ -z "$(objection)" ] && sleep 11 && write "" && [ -z "$(objection)" ] && sleep 2 && [ "$(pidof kea-dhcp4)" = "$pid" ]'
	# procd goes by the bytes of the file, and not by its time
	check "it asks as well when only a remark was added, with an old date" on one \
		'until_true 90 "ha_says partner-down"; write "1i // a remark"; touch -d "@$(($(date +%s) - 9000))" "$CONF"; sleep 5; [ "$(objection)" = partner-away ]'
	on two '/etc/init.d/kea start'
	check "the partner has the change when it is back" same 3648 120
	# This Kea learns with its next heartbeat that the other one is ready again
	check "and nothing is asked any more" on one \
		'until_true 60 serves; edit 3649; until_true 15 "[ -z \"\$(objection)\" ]"'
	check "since the partner stands in" same 3649 60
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

# What Kea says of its last reading is not always about the file, and the time of
# a file not always about this system.
test_given() {
	on one 'until_true 60 serves; edit 3680; sleep 4; give'
	check "a change that waits is not applied when Kea is given another configuration" on one \
		'sleep 8; [ "$(live_lifetime)" != 3680 ] && [ "$(status @.level)" = wait ]'
	check "and does not get to the partner" on two '[ "$(lifetime)" != 3680 ]'
	on one 'tell "{ command: \"config-reload\" }" >/dev/null'
	check "it does once Kea has read it" same 3680 60

	# The other configuration has a part of the change in it.
	on one 'write "s/\"valid-lifetime\"/\"cache-threshold\": 0.3, &/"; edit 3683; sleep 4; give'
	check "nor when that one has a part of the change in it" on one \
		'sleep 8; [ "$(live_lifetime)" != 3683 ] && [ "$(status @.level)" = wait ]'
	check "which does not get to the partner either" on two '[ "$(lifetime)" = 3680 ] && ! grep -q cache-threshold "$CONF"'
	on one 'write "s/\"cache-threshold\": 0.3, //"; edit 3680; apply'
	check "and can be taken back" on one 'until_true 60 "[ \"\$(status @.level)\" = ok ]"'

	# Nobody saw the clock that the file has its time from.
	on one 'until_true 60 serves; sleep 15; set_clock -900; edit 3684; set_clock 900; sleep 4; give'
	check "a change of a moment in which the clock was another one waits, too" on one \
		'sleep 8; [ "$(live_lifetime)" != 3684 ] && [ "$(status @.level)" = wait ]'
	check "and stays on this node" on two '[ "$(lifetime)" = 3680 ]'
	on one 'edit 3680'
	# A heartbeat in that moment has Kea end high availability on both nodes, as their
	# clocks are too far apart, until both are started again.
	if on one terminated || on two terminated; then
		echo "# high availability has ended, and both are started again"
		on one '/etc/init.d/kea restart'
		on two '/etc/init.d/kea restart'
	fi
	on one 'apply'
	check "until it is taken back" on one 'until_true 60 "[ \"\$(status @.level)\" = ok ]"'

	for by in 86400 -86400; do
		on one "until_true 60 serves; edit $((3681 + (by < 0))); touch -d @\$((\$(date +%s) + $by)) \$CONF; sleep 6"
		check "a file with a time of another system waits as well ($by)" on two '[ "$(lifetime)" = '$((3680 + (by < 0)))' ]'
		on one 'tell "{ command: \"config-reload\" }" >/dev/null'
		check "and is known to be applied once Kea has read it" same $((3681 + (by < 0))) 60
	done
}

# What a change of the file does not tell by itself: a default written out is
# the same to Kea, which then has the same hash; and a script writes the file
# and reloads Kea within one second.
test_script() {
	on one 'write "s/\"valid-lifetime\"/\"match-client-id\": true, &/"; apply'
	check "an edit that is all the same to Kea reaches the partner" on two \
		'until_true 60 "grep -q match-client-id $CONF && [ \"\$(status @.level)\" = ok ]"'
	on one 'write "s/\"match-client-id\": true, //"; /etc/init.d/kea reload'
	check "the same from a script" on two \
		'until_true 60 "! grep -q match-client-id $CONF && [ \"\$(status @.level)\" = ok ]"'
	for next in 3660 3661 3662; do
		on one "edit $next; /etc/init.d/kea reload"
		check "a script writes the file and reloads Kea: $next" same "$next" 60
	done
}

six_file() {
	cat <<E
{ "Dhcp6": {
	"interfaces-config": { "interfaces": [ "br-pair/fd77::$1" ], "service-sockets-max-retries": 60, "service-sockets-retry-wait-time": 2000 },
	"control-socket": { "socket-type": "unix", "socket-name": "kea6-ctrl-socket" },
	"lease-database": { "type": "memfile", "persist": true, "lfc-interval": 3600 },
	"hooks-libraries": [
		{ "library": "/usr/lib/kea/hooks/libdhcp_lease_cmds.so" },
		{ "library": "/usr/lib/kea/hooks/libdhcp_ha.so", "parameters": { "high-availability": [ {
			"this-server-name": "six-$1", "mode": "hot-standby", "heartbeat-delay": 2000, "max-response-delay": 10000,
			"max-ack-delay": 5000, "max-unacked-clients": 0,
			"peers": [
				{ "name": "six-1", "url": "http://10.77.0.1:$2/", "role": "primary" },
				{ "name": "six-2", "url": "http://10.77.0.2:$2/", "role": "standby" }
			] } ] } }
	],
	"valid-lifetime": $3,
	"subnet6": [ { "id": 1, "subnet": "fd77::/64", "interface": "br-pair", "pools": [ { "pool": "fd77::1000-fd77::1fff" } ] } ]
} }
E
}

put_six() {
	six_file "$@" | vm one ssh 'cat > /etc/kea/six.new && chmod 600 /etc/kea/six.new && mv /etc/kea/six.new /etc/kea/kea-dhcp6.conf'
}

# Both servers do their part on both nodes, and that file is in force.
same_six() {
	for node in one two; do
		on "$node" "until_true ${2:-90} 'grep -q \"\\\"valid-lifetime\\\": $1\" /etc/kea/kea-dhcp6.conf &&
			[ \"\$(status @.level)\" = ok ] &&
			[ \"\$(ubus call luci.kea getDaemonState | grep -c \"\\\"state\\\": \\\"hot-standby\\\"\")\" = 4 ]'" || return 1
	done
}

test_dual() {
	for node in one two; do
		if [ "$node" = one ]; then id=1; else id=2; fi
		on "$node" "uci set network.pair.ip6addr=fd77::$id/64; uci commit network; /etc/init.d/network reload; sleep 3"
	done

	put_six 1 8005 4000
	on one 'uci set kea.dhcp6.disabled=0; uci commit kea; apply'
	check "a DHCPv6 server switched on one node runs on both" same_six 4000 120

	six="$(on two 'pidof kea-dhcp6')"
	on one 'edit 3670; apply'
	check "a change for DHCPv4 gets to the partner" same 3670 60
	check "and leaves its DHCPv6 server alone" on two "[ \"\$(pidof kea-dhcp6)\" = $six ]"

	# Neither pair of servers is in touch until both have the new ports
	put_six 1 8015 4001
	on one 'write "s/:800\([0-9]\)\//:801\1\//"; edit 3671; apply'
	check "other ports for both servers at once get to the partner" same_six 4001 180
	check "with the file for DHCPv4" same 3671 60

	on one 'uci set kea.dhcp6.disabled=1; uci commit kea'
	check "a server that was switched off and not stopped is told" says two 'ha-10-77-0-1:not-applied'
	check "and goes on, on both nodes" on two "sleep 5; [ -n \"\$(pidof kea-dhcp6)\" ]"
	on two 'edit 3672; apply; sleep 12'
	check "a change of the partner does not stop it either" on one \
		'pidof kea-dhcp6 >/dev/null && [ "$(lifetime)" = 3671 ] && [ "$(pidof kea-dhcp4 | wc -w)" = 1 ]'
	four="$(on two 'pidof kea-dhcp4')"
	on one apply
	check "a DHCPv6 server switched off on one node goes on the other" on two \
		'until_true 60 "! pidof kea-dhcp6 >/dev/null && [ \"\$(status @.level)\" = ok ]"'
	check "and the DHCPv4 server there goes on" on two "[ \"\$(pidof kea-dhcp4)\" = $four ]"
	check "and the change that waited gets through" same 3672 60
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

# How often the second node went down, by its console
downs() {
	grep -ac 'reboot: Restarting system' "$WORK/two/serial.log" || true
}

# The second node is switched off, and SECONDS later the first one changed.
one_return() {
	seconds="$1"
	next="$2"
	old="$(on two lifetime)"
	before="$(downs)"
	# In the background there: a connection to a machine that goes down
	# without a word would never end.
	on two 'sync; (sleep 1; reboot -f) >/dev/null 2>&1 &'
	limit=60
	# On a busy host that takes a while, and what is sent until then is lost.
	until [ "$(downs)" -gt "$before" ]; do
		limit=$((limit - 1))
		[ "$limit" -gt 0 ] || break
		sleep 1
	done
	sleep "$seconds"
	on one "edit $next; apply"
	limit=60
	# A machine that is just starting may take a connection and drop it.
	until library | vm two ssh 'cat > /tmp/pair-lib.sh && [ -s /tmp/pair-lib.sh ]' 2>/dev/null; do
		limit=$((limit - 1))
		[ "$limit" -gt 0 ] || break
		sleep 1
	done
	check "changed after $seconds seconds: a node that was away takes the present configuration" same "$next" 90
	check "it answers with that one" on two "until_true 30 'grep -qx \"serves $next\" /tmp/watched'"
	check "it never did with its former one" on two "! grep -qx 'serves $old' /tmp/watched"
}

test_return() {
	watcher | vm two ssh 'cat > /root/watch.uc
		printf "#!/bin/sh /etc/rc.common\nSTART=11\nstart() { ucode /root/watch.uc >/dev/null 2>&1 & }\n" > /etc/init.d/watch
		chmod 755 /etc/init.d/watch; /etc/init.d/watch enable'
	one_return 3 3650
	# The first node is still starting with it when the second one is back
	one_return 10 3651
	on two '/etc/init.d/watch disable; rm -f /etc/init.d/watch /root/watch.uc'
}

test_leave() {
	check "nobody else can read the copies of what Kea runs with" on two \
		'[ -s /var/run/luci-app-kea/running-dhcp4 ] && ! ls -l /var/run/luci-app-kea/running-* | grep -qv "^-rw-------"'
	# ha-cluster takes a moment to end the owsync that has the file in its list. Here it is
	# four seconds, and the nodes hold a session meanwhile, as they do every 30 seconds.
	on two 'cp -p /etc/init.d/ha-cluster /root/ha-cluster.init
		cat > /tmp/late.awk <<"END"
{ print }
/^reload_service\(\)/ {
	print "[ -n \"$LATE\" ] || { ( sleep 1"
	print "owsync connect $(sed -n s/^peer=//p /var/run/ha-cluster/owsync.conf) -c /var/run/ha-cluster/owsync.conf"
	print "sleep 3; LATE=1 /etc/init.d/ha-cluster reload ) </dev/null >/dev/null 2>&1 & return 0; }"
}
END
		awk -f /tmp/late.awk /root/ha-cluster.init > /etc/init.d/ha-cluster; grep -q LATE=1 /etc/init.d/ha-cluster'
	on two 'page_save 3680; [ -s /var/run/luci-app-kea/waiting/dhcp4.was ]'
	# The partner changes the shared file in the middle of the session with the last word.
	# It keeps its own then, and says so in its log only. A pipe in the list of files holds
	# this session: owsync reads it like a file, when both have greeted each other, and
	# waits until somebody writes. The service has ended, so this is the session of "leave".
	on two '/etc/init.d/kea-pair stop; sleep 2
		mkfifo /etc/config/gate && echo include=gate >> /var/run/ha-cluster/owsync.conf'
	on one 'logger "the last word"'
	on two 'apk del luci-app-kea >/dev/null 2>&1' &
	removal=$!
	on two held || true
	on one 'touch -d "@$(($(date +%s) + 2))" /etc/config/kea-pair'
	on two ': <> /etc/config/gate; rm -f /etc/config/gate'
	wait "$removal"
	check "the partner has kept its own file in the session with the last word" on one \
		'logread | sed "1,/the last word/d" | grep -q "Not replacing .kea-pair."'
	on two 'sleep 5; cp -p /root/ha-cluster.init /etc/init.d/ha-cluster'
	check "the partner of a node without the application says so" says one 'ha-10-77-0-2:left'
	check "Kea goes on there" on two 'pidof kea-dhcp4 >/dev/null'
	check "and nothing of the pair is left there" on two \
		'[ ! -e /etc/config/kea-pair ] && [ ! -e /etc/kea/pair ] && [ ! -e /var/run/luci-app-kea/kea-seen ] &&
			[ ! -e /var/run/luci-app-kea/waiting ] &&
			[ -z "$(ls /var/run/luci-app-kea/running-* 2>/dev/null)" ] && ! uci -q get ha-cluster.kea'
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
TESTS="${PAIR_TESTS:-start edits pages unapplied waiting slow clock given refused rollback apart port password maintenance away cold script dual cluster return leave}"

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
