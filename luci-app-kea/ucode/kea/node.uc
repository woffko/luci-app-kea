// SPDX-License-Identifier: Apache-2.0

'use strict';

// This node of a high availability pair: the "env" of pairing.uc on a
// router. What the node knows of itself comes from UCI, netifd, procd and
// Kea's control sockets. The configuration of the pair travels with
// ha-cluster, whose owsync passes files of /etc/config between the nodes,
// encrypted.
//
// Nothing here asks an object that rpcd serves: report() runs inside rpcd,
// see service.uc.

import * as fs from 'fs';
import { cursor } from 'uci';
import { connect } from 'ubus';
import * as config from 'luci.kea.config';
import * as net from 'luci.kea.net';
import * as pair from 'luci.kea.pair';
import * as pairing from 'luci.kea.pairing';
import * as runtime from 'luci.kea.runtime';
import * as service from 'luci.kea.service';
import { text, uci_bool } from 'luci.kea.openwrt';

const OWSYNC = '/usr/bin/owsync';
const OWSYNC_CONF = '/var/run/ha-cluster/owsync.conf';
const SHARED_NAME = 'kea-pair';
const NO_DELTA = '/var/run/luci-app-kea/no-delta';

// How long one session with the partner may take, in milliseconds, and how
// often it is tried while another session keeps owsync busy.
const SESSION_LIMIT = 15000;
const SESSION_TRIES = 4;

// ---- addresses --------------------------------------------------------------------

function add_address(found, device, address, prefix) {
	if (text(device) == '' || device == 'lo' || text(address) == '')
		return;

	for (let entry in found)
		if (entry.device == device && entry.address == address)
			return;

	push(found, { device, address, prefix: +prefix });
}

// The addresses that are configured on this node: those of
// /etc/config/network, those netifd got from elsewhere, and the link-local
// ones. Not the virtual addresses, which keepalived adds behind the back of
// both and which move between the nodes.
function own_addresses(ctx) {
	let found = [];

	cursor(ctx.uci_dir, ctx.uci_savedir).foreach('network', 'interface', section => {
		let device = text(section.device) || text(section.ifname);

		if (index(device, '@') == 0 || text(section.proto) != 'static')
			return;

		for (let cidr in [ ...split(net.interface_addresses(section.ipaddr, section.netmask), ' '),
		                   ...split(text(section.ip6addr), /\s+/) ]) {
			let parts = split(cidr, '/');

			if (length(parts) == 2)
				add_address(found, device, parts[0], parts[1]);
		}
	});

	let dump = ctx.network_dump ? ctx.network_dump() : connect()?.call('network.interface', 'dump');

	for (let state in (dump?.interface ?? []))
		for (let key in [ 'ipv4-address', 'ipv6-address' ])
			for (let entry in (state[key] ?? []))
				add_address(found, state.l3_device ?? state.device, entry.address, entry.mask);

	// "fe80000000000000021122fffe334455 02 40 20 80   br-lan"
	for (let line in split(fs.readfile(ctx.root + '/proc/net/if_inet6') ?? '', '\n')) {
		let m = match(line, /^([0-9a-f]{32}) [0-9a-f]+ ([0-9a-f]+) 20 [0-9a-f]+ +(.+)$/);

		if (m)
			add_address(found, m[3], net.ipv6_canonical(join(':', map([ 0, 4, 8, 12, 16, 20, 24, 28 ],
				at => substr(m[1], at, 4)))), hex(m[2]));
	}

	return found;
}

// ---- the transport -------------------------------------------------------------------

function conf_values(ctx, key) {
	let values = [];

	for (let line in split(fs.readfile(ctx.root + OWSYNC_CONF) ?? '', '\n'))
		if (index(line, key + '=') == 0)
			push(values, substr(line, length(key) + 1));

	return values;
}

// A name with the patterns of the shell in it, as owsync takes them.
function covers(pattern, name) {
	return wildcard(name, pattern) == true;
}

// The committed configuration of ha-cluster. No delta directory: a change
// somebody has not committed yet is neither read nor committed here.
function cluster(ctx) {
	return cursor(ctx.uci_dir, NO_DELTA);
}

// Whether this node is joining a cluster that works. Until it has the files
// of its peer nothing of it may get there: ha-cluster gives its files an old
// date for that, and one written or passed on meanwhile would win over those
// of the cluster.
export function joining(ctx) {
	return uci_bool(cluster(ctx).get('ha-cluster', 'config', 'sync_join'), false);
};

// Whether the shared file gets to the partner: "ok", or what is missing.
//   joining      this node is taking over the files of the cluster
//   no-cluster   ha-cluster is not installed, or not set up for two nodes
//   not-listed   it does not pass on the file
function transport(ctx) {
	if (joining(ctx))
		return 'joining';

	if (!fs.access(ctx.root + OWSYNC, 'x') || !length(conf_values(ctx, 'peer')))
		return 'no-cluster';

	let listed = length(filter(conf_values(ctx, 'include'), pattern => covers(pattern, SHARED_NAME))) > 0 &&
		!length(filter(conf_values(ctx, 'exclude'), pattern => covers(pattern, SHARED_NAME)));

	return listed ? 'ok' : 'not-listed';
}

// Hold a session with every partner now. ha-cluster looks for changes every
// 30 seconds; a session of our own takes a fraction of one. True when every
// partner was reached.
function push_now(ctx) {
	if (joining(ctx))
		return false;

	let peers = conf_values(ctx, 'peer');
	let reached = length(peers) > 0;

	for (let peer in peers) {
		let done = false;

		for (let i = 0; i < SESSION_TRIES && !done; i++) {
			if (i > 0)
				sleep(1000);

			done = system(sprintf('%s connect %s -c %s </dev/null >/dev/null 2>&1',
				OWSYNC, config.shellquote(peer), OWSYNC_CONF), SESSION_LIMIT) == 0;
		}

		reached = reached && done;
	}

	return reached;
}

// Whether ha-cluster knows another node it passes files to.
function has_partner(ctx) {
	let found = false;

	cluster(ctx).foreach('ha-cluster', 'peer', section => {
		if (text(section.address) != '' && !uci_bool(section.vrrp_only, false))
			found = true;
	});

	return found;
}

// Have ha-cluster pass on the shared file. Returns whether its
// configuration was changed. Every node needs that: a node does not take a
// file it does not list itself, and /etc/config/ha-cluster is each node's own.
export function enlist(ctx) {
	let uci = cluster(ctx);
	let listed = false;
	let syncs = false;

	uci.foreach('ha-cluster', 'sync_group', section => {
		let files = type(section.config_files) == 'array' ? section.config_files : split(text(section.config_files), /\s+/);

		// A group that lists the file and is switched off was switched off
		// by somebody. That is left as it is, and the pages tell.
		if (length(filter(files, pattern => covers(pattern, SHARED_NAME))))
			listed = true;

		if (length(filter(files, name => name != '')) && uci_bool(section.enabled, true))
			syncs = true;
	});

	// The same for a file that is excluded.
	uci.foreach('ha-cluster', 'exclude', section => {
		let files = type(section.file) == 'array' ? section.file : split(text(section.file), /\s+/);

		if (length(filter(files, pattern => covers(pattern, SHARED_NAME))))
			listed = true;
	});

	// Where ha-cluster passes no files at all, a group of ours would start
	// that, and it needs a key. That is for the user to decide.
	if (listed || !syncs || !has_partner(ctx) || joining(ctx))
		return false;

	uci.set('ha-cluster', 'kea', 'sync_group');
	uci.set('ha-cluster', 'kea', 'enabled', '1');
	uci.set('ha-cluster', 'kea', 'config_files', [ SHARED_NAME ]);

	return uci.commit('ha-cluster') == true;
};

// ---- the daemons ---------------------------------------------------------------------

function kea_instances(ctx, name) {
	let reply = ctx.service_list ? ctx.service_list(name) : connect()?.call('service', 'list', { name });

	return reply?.[name]?.instances ?? {};
}

function daemon(ctx, name) {
	let known = config.CONFIGS[name];
	let state = kea_instances(ctx, 'kea')[known.instance];

	return {
		installed: !!fs.access(config.binary(ctx, name), 'x'),
		enabled: service.services(ctx)[name]?.enabled == true,
		running: state?.running == true,
		// procd keeps an instance that ended by itself, and drops one that
		// was stopped.
		died: state != null && state.running != true
	};
}

function daemon_status(ctx, name) {
	let reply = runtime.control(ctx, name, 'status-get');
	let found = runtime.daemon_state(reply);

	if (found.reachable)
		found.loaded_at = time() - (+reply.arguments.reload || 0);

	return found;
}

function switches(ctx) {
	let listed = service.services(ctx);
	let found = {};

	for (let name in sort(slice(pair.SERVICE_NAMES)))
		found[name] = listed[name]?.enabled == true;

	return found;
}

function hostname() {
	return trim(fs.readfile('/proc/sys/kernel/hostname') ?? '') || 'openwrt';
}

function random() {
	let file = fs.open('/dev/urandom', 'r');
	let bytes = file?.read(4) ?? '';
	let digits = '';

	file?.close();

	for (let i = 0; i < length(bytes); i++)
		digits += sprintf('%02x', ord(bytes, i));

	return digits;
}

// Wait. A call over ubus leaves a handler for SIGTERM behind that only sets
// a flag nobody looks at here, and procd would have to kill the service.
export function pause(ms) {
	signal('SIGTERM', 'default');
	sleep(ms);
};

// ---- the node --------------------------------------------------------------------------

export function env(ctx) {
	return {
		ctx,
		now: () => time(),
		sleep: pause,
		random,
		label: hostname,
		log: line => system('logger -t kea-pair -p daemon.info ' + config.shellquote(line)),
		date: (file, stamp) => system(sprintf('touch -d @%d %s', stamp, config.shellquote(file))),
		own: () => ({ name: pairing.server_name(ctx), addresses: own_addresses(ctx) }),
		sections: () => {
			if (!config.is_file(pairing.shared_file(ctx)))
				return null;

			let found = [];

			// No delta directory: what somebody left uncommitted there is
			// not the state of the pair.
			let uci = cursor(ctx.uci_dir, NO_DELTA);

			for (let kind in [ 'pair', 'item', 'node' ])
				uci.foreach(SHARED_NAME, kind, section => push(found, section));

			return found;
		},
		services: () => switches(ctx),
		services_time: () => fs.stat((ctx.uci_dir ?? '/etc/config') + '/kea')?.mtime ?? 0,
		set_service: (name, enabled) => service.set_service(ctx, name, enabled).result,
		daemon: name => daemon(ctx, name),
		status: name => daemon_status(ctx, name),
		command: (name, command) => runtime.control(ctx, name, command),
		reload: () => service.init_action(ctx, 'reload'),
		asked_at: () => service.asked_at(ctx),
		push: () => push_now(ctx),
		transport: () => transport(ctx),
		service_running: () => {
			for (let name, state in kea_instances(ctx, 'kea-pair'))
				if (state.running == true)
					return true;

			return false;
		}
	};
};

// Whether the service is to run: on every node of a cluster. The partner
// may start the pair at any time, and nothing tells of its first file:
// reload_config reports the files that changed, not those that are new.
export function wanted(ctx) {
	return has_partner(ctx) || config.is_file(pairing.shared_file(ctx));
};

// Pass a wish of the user on to the service, after a look at whether it can
// be done at all: { result } or { result, code, error }.
export function ask(ctx, action) {
	if (action == 'start') {
		let node = env(ctx);
		let found = pairing.report(node);

		if (!found.pair)
			return { result: false, code: 'no-pair', error: 'Kea on this node has no high availability with a partner' };

		if (found.transport == 'joining')
			return { result: false, code: 'joining', error: 'this node is still taking over the files of the cluster' };

		if (found.transport == 'no-cluster')
			return { result: false, code: 'no-cluster', error: 'ha-cluster is not set up to pass files to the partner' };
	}

	return pairing.request(ctx, action);
};
