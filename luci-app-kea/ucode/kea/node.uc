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
const GROUP = 'kea';
const NO_DELTA = '/var/run/luci-app-kea/no-delta';

// How long one session with the partner may take, in milliseconds, and how
// often it is tried while another session keeps owsync busy.
const SESSION_LIMIT = 15000;
const SESSION_TRIES = 4;

// The committed files of /etc/config: a change somebody has not committed
// yet is neither read nor committed here. The directory has to be there, or
// a commit fails.
function committed(ctx) {
	config.mkdir_p(NO_DELTA, 0o700);

	return cursor(ctx.uci_dir, NO_DELTA);
}

// ---- addresses --------------------------------------------------------------------

function add_address(found, device, address, prefix) {
	if (text(device) == '' || device == 'lo' || text(address) == '')
		return;

	for (let entry in found)
		if (entry.device == device && entry.address == address)
			return;

	push(found, { device, address, prefix: +prefix });
}

// The virtual addresses of ha-cluster, which are of no node.
function virtual_addresses(ctx) {
	let found = [];

	committed(ctx).foreach('ha-cluster', 'vip', section => {
		if (!uci_bool(section.enabled, true))
			return;

		for (let key in [ 'address', 'address6' ])
			for (let address in split(text(section[key]), /[ \t]+/))
				if (address != '')
					push(found, net.ipv6_canonical(split(address, '/')[0]) ?? split(address, '/')[0]);
	});

	return found;
}

// The addresses that are configured on this node: those of
// /etc/config/network, those netifd got from elsewhere or made from a
// delegated prefix, and the link-local ones. Not the virtual addresses,
// which keepalived adds behind the back of both and which move between the
// nodes: of the link-local ones only the configuration of ha-cluster tells.
function own_addresses(ctx) {
	let found = [];
	let virtual = virtual_addresses(ctx);

	committed(ctx).foreach('network', 'interface', section => {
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

	for (let state in (dump?.interface ?? [])) {
		let device = state.l3_device ?? state.device;

		for (let key in [ 'ipv4-address', 'ipv6-address' ])
			for (let entry in (state[key] ?? []))
				add_address(found, device, entry.address, entry.mask);

		for (let entry in (state['ipv6-prefix-assignment'] ?? []))
			add_address(found, device, entry['local-address']?.address, entry['local-address']?.mask);
	}

	// "fe80000000000000021122fffe334455 02 40 20 80   br-lan"
	for (let line in split(fs.readfile(ctx.root + '/proc/net/if_inet6') ?? '', '\n')) {
		let m = match(line, /^([0-9a-f]{32}) [0-9a-f]+ ([0-9a-f]+) 20 [0-9a-f]+ +(.+)$/);

		if (!m)
			continue;

		let address = net.ipv6_canonical(join(':', map([ 0, 4, 8, 12, 16, 20, 24, 28 ], at => substr(m[1], at, 4))));

		add_address(found, m[3], address, hex(m[2]));
	}

	return filter(found, entry => !((net.ipv6_canonical(entry.address) ?? entry.address) in virtual));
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

// Whether this node is joining a cluster that works. Until it has the files
// of its peer nothing of it may get there: ha-cluster gives its files an old
// date for that, and one written or passed on meanwhile would win over those
// of the cluster.
export function joining(ctx) {
	return uci_bool(committed(ctx).get('ha-cluster', 'config', 'sync_join'), false);
};

// Whether the owsync that runs has the shared file in its list
export function passed_on(ctx) {
	return length(filter(conf_values(ctx, 'include'), pattern => covers(pattern, SHARED_NAME))) > 0 &&
		!length(filter(conf_values(ctx, 'exclude'), pattern => covers(pattern, SHARED_NAME)));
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

	return passed_on(ctx) ? 'ok' : 'not-listed';
}

// Hold a session with every partner now. ha-cluster looks for changes every
// 30 seconds; a session of our own takes a fraction of one. True when every
// partner was reached. With "limit" there is one try for each, which may
// take that many milliseconds.
function push_now(ctx, limit) {
	if (joining(ctx))
		return false;

	let peers = conf_values(ctx, 'peer');
	let reached = length(peers) > 0;

	for (let peer in peers) {
		let done = false;

		for (let i = 0; i < (limit ? 1 : SESSION_TRIES) && !done; i++) {
			if (i > 0)
				sleep(1000);

			done = system(sprintf('%s connect %s -c %s </dev/null >/dev/null 2>&1',
				OWSYNC, config.shellquote(peer), OWSYNC_CONF), limit ?? SESSION_LIMIT) == 0;
		}

		reached = reached && done;
	}

	return reached;
}

// Whether ha-cluster knows another node it passes files to.
function has_partner(ctx) {
	let found = false;

	committed(ctx).foreach('ha-cluster', 'peer', section => {
		if (text(section.address) != '' && !uci_bool(section.vrrp_only, false))
			found = true;
	});

	return found;
}

// Whether Kea is what serves DHCP in the cluster, or is one of a pair here
// already.
function uses_kea(ctx) {
	return text(committed(ctx).get('ha-cluster', 'config', 'dhcp_backend')) in [ 'kea', 'auto' ] ||
		pairing.server_name(ctx) != '';
}

// Have ha-cluster pass on the shared file. Returns whether its
// configuration was changed. Every node needs that, and before a pair is
// started on one of them: a node does not take a file it does not list
// itself, and /etc/config/ha-cluster is each node's own. Until then there is
// no such file, and nothing is passed on by that.
export function enlist(ctx) {
	let uci = committed(ctx);

	// A cluster that is switched off is left alone altogether.
	if (!uci_bool(uci.get('ha-cluster', 'config', 'enabled'), false) || !uses_kea(ctx))
		return false;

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

	// A section of that name may be there for something else.
	let name = GROUP;

	for (let i = 2; uci.get('ha-cluster', name) != null; i++)
		name = GROUP + i;

	uci.set('ha-cluster', name, 'sync_group');
	uci.set('ha-cluster', name, 'enabled', '1');
	uci.set('ha-cluster', name, 'managed_by', 'luci-app-kea');
	uci.set('ha-cluster', name, 'config_files', [ SHARED_NAME ]);

	return uci.commit('ha-cluster') == true;
};

// Take the shared file out of every group: a node without this application
// would go on getting it from the partner, with the secrets in it. The
// group made for it goes as a whole, one of somebody else stays with what
// else it has. Releases before 0.17.1 did not mark theirs. Returns whether
// anything was changed.
export function delist(ctx) {
	let uci = committed(ctx);
	let ours = [];
	let others = {};

	uci.foreach('ha-cluster', 'sync_group', section => {
		let files = type(section.config_files) == 'array' ? section.config_files : split(text(section.config_files), /\s+/);

		if (!(SHARED_NAME in files))
			return;

		let extra = filter(keys(section), key => index(key, '.') != 0 &&
			!(key in [ 'enabled', 'managed_by', 'config_files' ]));
		let marked = section.managed_by == 'luci-app-kea' ||
			(section.managed_by == null && section['.name'] == GROUP);

		if (marked && section.enabled == '1' && !length(extra) && length(files) == 1)
			push(ours, section['.name']);
		else
			others[section['.name']] = filter(files, file => file != SHARED_NAME && file != '');
	});

	for (let name in ours)
		uci.delete('ha-cluster', name);

	for (let name, files in others)
		if (length(files))
			uci.set('ha-cluster', name, 'config_files', files);
		else
			uci.delete('ha-cluster', name, 'config_files');

	return length(ours) + length(others) > 0 && uci.commit('ha-cluster') == true;
};

// ---- the daemons ---------------------------------------------------------------------

function instances_of(ctx, name) {
	let reply = ctx.service_list ? ctx.service_list(name) : connect()?.call('service', 'list', { name });

	return reply?.[name]?.instances ?? {};
}

function has_running(instances) {
	for (let name, state in instances)
		if (state.running == true)
			return true;

	return false;
}

// Whether ha-cluster runs. Its files in /var/run stay when it is stopped,
// and a reload would start it then.
export function cluster_runs(ctx) {
	return has_running(instances_of(ctx, 'ha-cluster'));
};

// The processes that procd has for a service, or for one instance of it
export function processes(ctx, name, instance) {
	let pids = [];

	for (let key, state in instances_of(ctx, name))
		if ((instance == null || key == instance) && state?.running == true && state.pid != null)
			push(pids, state.pid);

	return pids;
};

// Wait until these have ended, some ten seconds at most: procd kills one that takes
// five. "words" stands in their command line. Returns whether they have.
export function ended(ctx, pids, words) {
	for (let i = 0; i < 100; i++) {
		if (!length(filter(pids, pid => index(fs.readfile(`${ctx.root}/proc/${pid}/cmdline`) ?? '', words) >= 0)))
			return true;

		sleep(100);
	}

	return false;
};

// When a process was started, in seconds since the start of the system. The
// kernel counts that in hundredths; it is the 20th word after the name, which
// is in brackets and may have blanks.
function started(pid) {
	let words = split(split(fs.readfile(`/proc/${pid}/stat`) ?? '', ') ')[-1] ?? '', ' ');

	return pid && length(words) > 19 ? +words[19] / 100.0 : null;
}

export function daemon(ctx, name) {
	let known = config.CONFIGS[name];
	let state = instances_of(ctx, 'kea')[known.instance];

	return {
		installed: !!fs.access(config.binary(ctx, name), 'x'),
		enabled: service.services(ctx)[name]?.enabled == true,
		running: state?.running == true,
		// procd keeps an instance that ended by itself, and drops one that
		// was stopped.
		died: state != null && state.running != true,
		pid: state?.pid,
		started: started(state?.pid)
	};
};

function daemon_status(ctx, name) {
	let reply = runtime.control(ctx, name, 'status-get');
	let found = runtime.daemon_state(reply);

	// Seconds since it last read its file, and the time it says so
	if (found.reachable) {
		found.now = time();
		found.reload = +reply.arguments.reload || 0;
		found.pid = +reply.arguments.pid || 0;

		let disabled = reply.arguments['dhcp-state'];

		found.pair_hold = !disabled?.['disabled-by-user'] &&
			!length(disabled?.['disabled-by-remote-command'] ?? []) &&
			!length(disabled?.['disabled-by-db-connection'] ?? []) &&
			sprintf('%J', disabled?.['disabled-by-local-command']) == sprintf('%J', [ pairing.HOLD_ORIGIN ]);
	}

	return found;
}

// Which of the daemons a pair has in common are switched on
export function switches(ctx) {
	let listed = service.services(ctx);
	let found = {};

	for (let name in sort(slice(pair.SERVICE_NAMES)))
		found[name] = listed[name]?.enabled == true;

	return found;
};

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
	// /etc/config/kea is read and written without the changes somebody has
	// not committed yet.
	let quiet = { ...ctx, uci_savedir: NO_DELTA };

	config.mkdir_p(NO_DELTA, 0o700);

	return {
		ctx,
		now: () => time(),
		mono: () => int(service.uptime()),
		// By how much the clock is ahead of that, which only changes when
		// somebody sets it. Null on a system so busy that the two cannot be
		// read at one time.
		offset: () => {
			for (let i = 0; i < 5; i++) {
				let before = service.uptime();
				let wall = clock();

				if (service.uptime() - before < 0.1)
					return wall[0] + wall[1] / 1000000000.0 - before;
			}

			return null;
		},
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

			let uci = committed(ctx);

			for (let kind in [ 'pair', 'item', 'node' ])
				uci.foreach(SHARED_NAME, kind, section => push(found, section));

			return found;
		},
		services: () => switches(quiet),
		// When the file of a daemon was last changed, by the clock of this system
		changed: name => fs.stat(config.path(ctx, name))?.ctime ?? 0,
		services_time: () => fs.stat((ctx.uci_dir ?? '/etc/config') + '/kea')?.ctime ?? 0,
		set_service: (name, enabled) => service.set_service(quiet, name, enabled).result,
		daemon: name => daemon(quiet, name),
		status: name => daemon_status(ctx, name),
		command: (name, command) => runtime.control(ctx, name, command),
		reload: () => service.init_action(ctx, 'reload'),
		// When Kea was last told to read this file: { at, ago, sig, since }, and since when
		// it was told so with the file as it was then
		asked: name => {
			let note = service.asked(ctx);

			if (!note)
				return null;

			return { at: note.at, ago: service.uptime() - note.at, sig: note.files[name],
				since: +(note.since?.[name] ?? note.at), watched: name in (note.watched ?? []) };
		},
		// What a user took back a moment ago: { from, to }
		taken_back: name => service.taken_back(ctx, name),
		// What tells one configuration Kea runs with from another
		hash: name => text(runtime.control(ctx, name, 'config-hash-get')?.arguments?.hash),
		push: limit => push_now(ctx, limit),
		transport: () => transport(ctx),
		service_running: () => has_running(instances_of(ctx, 'kea-pair'))
	};
};

// The daemons of this node that run with another file than the one that is there, as
// the pages of a pair say it. The service says that of the processes it has seen.
export function not_applied(ctx) {
	if (!config.is_file(pairing.shared_file(ctx)))
		return [];

	let here = env(ctx);
	let found = pairing.report(here);

	if (!found.enabled || !found.service)
		return [];

	let names = map(filter(found.problems, problem =>
		problem.node == found.me && problem.code == 'not-applied' && problem.item in config.CONFIG_ORDER),
		problem => problem.item);

	if (!length(names))
		return [];

	let memory = pairing.load_memory(ctx);

	return filter(names, name => pairing.has_seen(here, memory, name));
};

// Whether the service is to run: on every node of a cluster. The partner
// may start the pair at any time, and nothing tells of its first file:
// reload_config reports the files that changed, not those that are new.
export function wanted(ctx) {
	return has_partner(ctx) || config.is_file(pairing.shared_file(ctx));
};

// Pass a wish of the user on to the service, after a look at whether it can
// be done at all: { result } or { result, code, error }.
export function ask(ctx, action, seen) {
	let node = env(ctx);
	let found = pairing.report(node);

	if (found.file == 'newer')
		return { result: false, code: 'newer', error: 'the shared configuration is of a later version of luci-app-kea' };

	if (action == 'start') {
		if (!found.pair)
			return { result: false, code: 'no-pair', error: 'Kea on this node has no high availability with a partner' };

		if (found.transport == 'joining')
			return { result: false, code: 'joining', error: 'this node is still taking over the files of the cluster' };

		if (found.transport == 'no-cluster')
			return { result: false, code: 'no-cluster', error: 'ha-cluster is not set up to pass files to the partner' };

		// Said now and with its reason: the service would only write it to
		// the log.
		let against = pairing.start_objection(node);

		if (against)
			return { result: false, ...against, node: found.me,
				error: `the file of ${against.item} cannot be the one of the pair: ${against.code} ${against.detail}` };
	}

	let displayed = found.lost;

	if (action == 'seen' && seen) {
		try {
			let marks = json(seen);

			displayed = filter(found.lost, entry => entry.at <= marks[entry.node]);
		}
		catch (e) {
			return { result: false, error: 'invalid acknowledgement' };
		}
	}

	return pairing.request(ctx, action, displayed);
};
