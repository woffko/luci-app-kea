// SPDX-License-Identifier: Apache-2.0

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import { connect } from 'ubus';
import * as config from 'luci.kea.config';
import * as runtime from 'luci.kea.runtime';
import { interface_addresses } from 'luci.kea.net';
import { text, uci_bool, dhcp_services } from 'luci.kea.openwrt';
import * as cluster from 'luci.kea.cluster';
import * as setup from 'luci.kea.setup';

// Service state and control: the Kea init service and its components, the
// competing OpenWrt DHCP services, and the runtime files Kea needs.

const INIT_ACTIONS = [ 'enable', 'disable', 'start', 'stop', 'restart', 'reload' ];
const CONFLICT_SERVICES = [ 'dnsmasq', 'odhcpd' ];

// How long a daemon may take to end, in seconds: procd kills it after five.
const ENDS = 6;

function init_script(ctx, name) {
	return ctx.init_dir + '/' + name;
}

function init_installed(ctx, name) {
	return !!fs.access(init_script(ctx, name), 'x');
}

function run_init(ctx, name, action) {
	return system(config.shellquote(init_script(ctx, name)) + ' ' + action + ' >/dev/null 2>&1');
}

function init_enabled(ctx, name) {
	return init_installed(ctx, name) && run_init(ctx, name, 'enabled') == 0;
}

// Running state of the procd instances of a service: { instance: bool }.
// procd knows which instances it started and whether they are still alive,
// which a search of the process list cannot tell reliably.
function instances(ctx, name) {
	let reply = ctx.service_list ?
		ctx.service_list(name) :
		connect()?.call('service', 'list', { name });
	let result = {};

	for (let instance, state in reply?.[name]?.instances)
		result[instance] = state?.running == true;

	return result;
}

function any_running(states) {
	for (let instance, running in states)
		if (running)
			return true;

	return false;
}

// What dnsmasq and odhcpd are configured to serve, from /etc/config/dhcp.
function openwrt_dhcp(uci) {
	let sections = { dnsmasq: [], dhcp: [], odhcpd: [] };

	for (let kind in sections)
		uci.foreach('dhcp', kind, s => push(sections[kind], s));

	return dhcp_services(sections);
}

export function network_interfaces(ctx) {
	let uci = cursor(ctx.uci_dir, ctx.uci_savedir);
	let served = openwrt_dhcp(uci).interfaces;
	let items = [];

	uci.foreach('network', 'interface', s => {
		let device = text(s.device) || text(s.ifname);

		if (device == '')
			return;

		push(items, {
			name: s['.name'],
			device,
			proto: text(s.proto),
			ipaddr: interface_addresses(s.ipaddr, s.netmask),
			ip6addr: text(s.ip6addr),
			dhcp4_server: served[s['.name']]?.v4 == true,
			dhcp6_server: served[s['.name']]?.v6 == true
		});
	});

	return items;
};

// The components listed in /etc/config/kea. A section without the
// "disabled" option is enabled, as in /etc/init.d/kea.
export function services(ctx) {
	let states = instances(ctx, 'kea');
	let result = {};

	cursor(ctx.uci_dir, ctx.uci_savedir).foreach('kea', 'service', s => {
		let name = text(s.name) || s['.name'];

		result[name] = {
			section: s['.name'],
			enabled: !uci_bool(s.disabled, false),
			running: states[config.CONFIGS[name]?.instance] == true
		};
	});

	return result;
};

// What each running DHCP daemon says about itself on its control socket:
// { dhcp4: {...}, dhcp6: {...} }, see runtime.daemon_state(). A daemon that
// procd does not run is not asked and not listed. "Running" is what procd
// knows; whether a daemon listens is only known to the daemon.
export function daemon_states(ctx) {
	let states = instances(ctx, 'kea');
	let result = {};

	for (let name in [ 'dhcp4', 'dhcp6' ])
		if (states[config.CONFIGS[name].instance] == true)
			result[name] = runtime.daemon_state(runtime.control(ctx, name, 'status-get'));

	return result;
};

// Nothing here asks another package over ubus, apart from procd above.
// This code runs inside rpcd, and a call from rpcd to an object that rpcd
// serves itself, such as the one of luci-app-ha-cluster, is answered only
// when it has timed out, with every other call to rpcd waiting behind it.
// What the pages need from such an object, they ask for themselves.

// Switch several daemons on or off at once: { NAME: whether it is on }
export function set_services(ctx, states) {
	let uci = cursor(ctx.uci_dir, ctx.uci_savedir);

	for (let name, enabled in states) {
		if (!config.CONFIGS[name])
			return { result: false, error: 'invalid service name' };

		let section = null;

		uci.foreach('kea', 'service', s => {
			if ((text(s.name) || s['.name']) == name)
				section = s['.name'];
		});

		if (section == null) {
			section = name;
			uci.set('kea', section, 'service');
		}

		uci.set('kea', section, 'disabled', enabled ? '0' : '1');
	}

	if (!uci.commit('kea'))
		return { result: false, error: 'failed to commit UCI config' };

	return { result: true };
};

export function set_service(ctx, name, enabled) {
	return set_services(ctx, { [name]: enabled });
};

// 24 random bytes as 48 hex digits, or null. There is deliberately no
// fallback: a guessable secret must never be written.
function random_secret() {
	let file = fs.open('/dev/urandom', 'r');

	if (!file)
		return null;

	let bytes = file.read(24);

	file.close();

	if (length(bytes) != 24)
		return null;

	let hex = '';

	for (let i = 0; i < 24; i++)
		hex += sprintf('%02x', ord(bytes, i));

	return hex;
}

// Create what the Kea daemons need to start: the runtime and lease
// directories and the control agent's API password file.
export function ensure_state(ctx) {
	config.ensure_run_dir(ctx);

	if (!config.mkdir_p(ctx.lease_dir, 0o750) || !config.mkdir_p(ctx.conf_dir, 0o755))
		return false;

	fs.chmod(ctx.lease_dir, 0o750);

	if ((fs.stat(ctx.api_password)?.size ?? 0) > 0)
		return true;

	let secret = random_secret();

	return secret != null && config.write_private(ctx.api_password, secret + '\n');
};

// Have ha-cluster bring its firewall rules up to date, when it follows the
// Kea files: see cluster.follows_kea. Its command for that touches the
// rules and no daemon, whether the cluster runs or was stopped, and reloads
// the firewall only when a rule changed.
//
// Returns null when there was nothing to call, otherwise whether the
// command succeeded.
//
// It is waited for. Calls that came at the same time would write the
// firewall config together, and rpcd runs one call after the other. The
// limit is for a command that hangs: rpcd answers nothing else meanwhile.
function cluster_firewall(ctx) {
	let script = init_script(ctx, 'ha-cluster');

	if (!init_installed(ctx, 'ha-cluster') || !cluster.declares_command(fs.readfile(script, 65536), 'firewall'))
		return null;

	if (!cluster.follows_kea(cursor(ctx.uci_dir, ctx.uci_savedir).get_all('ha-cluster', 'config')))
		return null;

	return system(config.shellquote(script) + ' firewall </dev/null >/dev/null 2>&1', ctx.cluster_timeout) == 0;
}

// The actions after which other packages are told, by kea_event().
const EVENT_ACTIONS = [ 'start', 'restart', 'reload', 'stop' ];

// Tell other packages that this application ran /etc/init.d/kea with one of
// EVENT_ACTIONS: a procd event of the type "kea.service" with the action.
// procd runs what a package has registered for it, such as ha-cluster with
//   procd_add_raw_trigger "kea.service" 1000 /etc/init.d/ha-cluster dhcp-backend
// on its own, later; nothing is waited for here. The event says only that
// the init script ran, not how it went: a listener looks at Kea itself.
function kea_event(ctx, action) {
	let event = { type: 'kea.service', data: { action } };

	if (ctx.service_event)
		return ctx.service_event(event);

	connect()?.call('service', 'event', event);
}

// Seconds since the start of the system
export function uptime() {
	let passed = clock(true);

	return passed[0] + passed[1] / 1000000000.0;
};

function read_asked(ctx) {
	let note = null;

	try {
		note = json(fs.readfile(fs.dirname(ctx.lock_file) + '/kea-asked') ?? '');
	}
	catch (e) {
	}

	return type(note) == 'object' && type(note.files) == 'object' ? note : null;
}

// Leave a note of when Kea was last told to read its files, and of what
// they were then. The service for the pair needs it: procd passes a reload
// on only when a file differs, and Kea tells when it last read a file but
// not which one. The time is that since the start of the system, which no
// setting of the clock moves; the note does not outlive the system either.
// "since" is when it was first told to read the file as it is, without another one
// in between: procd leaves a daemon alone that was started with that. "watched" has the
// names of those that whoever asked looks after.
function reading(ctx, watched) {
	let files = {}, since = {}, at = uptime(), last = read_asked(ctx);

	for (let name in config.CONFIG_ORDER) {
		files[name] = config.revision(config.path(ctx, name));
		since[name] = files[name] && last?.files?.[name] == files[name] ? last.since?.[name] ?? last.at : at;
	}

	return { at, files, since, watched: watched ?? [] };
}

function note_reading(ctx, captured) {
	let note = fs.dirname(ctx.lock_file) + '/kea-asked';

	config.mkdir_p(fs.dirname(note), 0o700);

	if (!config.write_private(note + '.new', sprintf('%J\n', captured)) || !fs.rename(note + '.new', note))
		fs.unlink(note + '.new');
}

// That note as { at, files, since, watched }, or null.
export function asked(ctx) {
	return read_asked(ctx);
};

// Leave a note of what a user takes back that was never in force: the file, or the
// switches, as they were with the change ("from") and as they are without it ("to").
// The service for the pair needs it: that is no edit of now, which would undo what
// the partner changed meanwhile.
function back_file(ctx) {
	return fs.dirname(ctx.lock_file) + '/taken-back';
}

function read_back(ctx) {
	let notes = null;

	try {
		notes = json(fs.readfile(back_file(ctx)) ?? '');
	}
	catch (e) {
	}

	return type(notes) == 'object' ? notes : {};
}

// The service may read it at any moment.
function write_back(ctx, notes) {
	let file = back_file(ctx);

	config.mkdir_p(fs.dirname(file), 0o700);

	if (config.write_private(file + '.new', sprintf('%J\n', notes)) && fs.rename(file + '.new', file))
		return true;

	fs.unlink(file + '.new');

	return false;
}

export function note_taken_back(ctx, name, from, to) {
	let notes = read_back(ctx);

	notes[name] = { at: uptime(), from, to };

	return write_back(ctx, notes);
};

export function forget_taken_back(ctx, name) {
	let notes = name ? read_back(ctx) : {};

	delete notes[name];

	// An old note would count as one of now.
	if (!length(notes) || !write_back(ctx, notes))
		fs.unlink(back_file(ctx));
};

// That note as { from, to }, or null. The service looks every few seconds.
export function taken_back(ctx, name) {
	let note = read_back(ctx)[name];

	return type(note) == 'object' && uptime() - +note.at < 600 ? note : null;
};

// With "cluster_firewall" in the answer, ha-cluster was called as well,
// because Kea was made to read its files: true when its command succeeded.
// Its failure is not a failure of the action.

// With "running" it is for a Kea that runs, and is not done for one that was stopped
// meanwhile: the answer has "stopped" then. A page cannot find that out by itself, since
// somebody may stop Kea between its look and its call.

export function init_action(ctx, action, watched, running) {
	if (!init_installed(ctx, 'kea'))
		return { result: false, error: 'Kea init script is not installed' };

	if (!(action in INIT_ACTIONS))
		return { result: false, error: 'invalid init action' };

	let reads_files = action in [ 'start', 'restart', 'reload' ];

	if (reads_files && !ensure_state(ctx))
		return { result: false, error: 'failed to prepare Kea runtime state' };

	let captured = reads_files ? reading(ctx, watched) : null;

	if (running && !any_running(instances(ctx, 'kea')))
		return { result: false, stopped: true };

	let status = run_init(ctx, 'kea', action);

	// The script only has procd tell the daemons. Until they have ended they count as
	// running, and one that is started or reloaded then runs again: a page that looks
	// after this has to see that Kea is stopped.
	for (let i = 0; status == 0 && action == 'stop' && i < (ctx.ends ?? ENDS) * 20 && any_running(instances(ctx, 'kea')); i++)
		sleep(50);

	if (status == 0 && captured)
		note_reading(ctx, captured);

	if (action in EVENT_ACTIONS)
		kea_event(ctx, action);

	if (status != 0)
		return { result: false, error: 'init action failed' };

	let reply = { result: true };
	let followed = reads_files ? cluster_firewall(ctx) : null;

	if (followed != null)
		reply.cluster_firewall = followed;

	return reply;
};

// Control of the services that compete with Kea for DHCP clients. Nothing
// else can be controlled through this method.
// Not stopped and not taken out of the boot sequence: dnsmasq is the DNS
// server of most routers and odhcpd sends the IPv6 router advertisements.
// To make room for Kea, DHCP is switched off for an interface in
// /etc/config/dhcp, which is LuCI's own page and the ACL of "dhcp".
const CONFLICT_ACTIONS = [ 'start', 'restart', 'reload', 'enable' ];

export function conflict_action(ctx, name, action) {
	if (!(name in CONFLICT_SERVICES))
		return { result: false, error: 'invalid service name' };

	if (action in [ 'stop', 'disable' ])
		return { result: false, error: name + ' is not stopped or disabled from here: switch off its DHCP for the interface instead' };

	if (!(action in CONFLICT_ACTIONS))
		return { result: false, error: 'invalid service action' };

	if (!init_installed(ctx, name))
		return { result: false, error: 'init script is not installed' };

	if (run_init(ctx, name, action) != 0)
		return { result: false, error: 'service action failed' };

	return { result: true };
};

// Which hook libraries of Kea, and which script for client names in DNS,
// are installed.
function hook_flags(ctx) {
	return {
		dir: ctx.hooks_dir,
		ha: !!fs.access(ctx.hooks_dir + '/libdhcp_ha.so'),
		lease_cmds: !!fs.access(ctx.hooks_dir + '/libdhcp_lease_cmds.so'),
		// What the switch for client names in DNS needs: the run_script
		// hook of Kea and the script of kea-dnsmasq-hosts
		run_script: !!fs.access(ctx.hooks_dir + '/libdhcp_run_script.so', 'r'),
		dns_hosts: !!fs.access(ctx.dns_hosts_script, 'x')
	};
}

export function status(ctx) {
	let binaries = {};
	let configs = {};
	let conflicts = {};
	let serves = openwrt_dhcp(cursor(ctx.uci_dir, ctx.uci_savedir));

	for (let name in config.CONFIG_ORDER) {
		let bin = config.binary(ctx, name);
		let file = config.path(ctx, name);

		binaries[name] = { installed: !!fs.access(bin, 'x'), path: bin };
		configs[name] = { exists: config.is_file(file), path: file };
	}

	for (let name in [ 'shell', 'lfc' ]) {
		let bin = ctx.sbin_dir + '/kea-' + name;

		binaries[name] = { installed: !!fs.access(bin, 'x'), path: bin };
	}

	for (let name in CONFLICT_SERVICES)
		conflicts[name] = {
			installed: init_installed(ctx, name),
			enabled: init_enabled(ctx, name),
			running: any_running(instances(ctx, name)),
			init: '/etc/init.d/' + name,
			// What the service is configured to serve, whether it runs or not.
			serves: serves[name]
		};

	return {
		version: runtime.version(ctx),
		init_installed: init_installed(ctx, 'kea'),
		init_enabled: init_enabled(ctx, 'kea'),
		runtime: {
			run_dir: config.is_dir(ctx.run_dir),
			run_dir_path: ctx.run_dir,
			lease_dir: config.is_dir(ctx.lease_dir),
			lease_dir_path: ctx.lease_dir,
			api_password: config.is_file(ctx.api_password),
			api_password_path: ctx.api_password
		},
		binaries,
		hooks: hook_flags(ctx),
		configs,
		conflicts,
		// Whether the DHCPv4 server is set up: see setup.unconfigured()
		setup: { state: setup.file_state(ctx), unconfigured: setup.unconfigured(ctx) },
		// Whether ha-cluster is installed: a page that asks it for its nodes
		// then knows that no answer is a failure, not the absence of a cluster
		ha_cluster: init_installed(ctx, 'ha-cluster')
	};
};

// What setup.plan() needs, from UCI and the files of the router. "cluster"
// is the reply of "ha-cluster nodes" if the caller has it: the backend
// does not ask for it, since it runs inside rpcd.
export function setup_input(ctx, cluster_reply) {
	let uci = cursor(ctx.uci_dir, ctx.uci_savedir);
	let input = {
		dhcp: [],
		dnsmasq: [],
		network: [],
		cluster: type(cluster_reply) == 'object' ? cluster_reply : null,
		hooks: hook_flags(ctx),
		scripts_dir: ctx.scripts_dir
	};

	uci.foreach('dhcp', 'dhcp', s => push(input.dhcp, s));
	uci.foreach('dhcp', 'dnsmasq', s => push(input.dnsmasq, s));
	uci.foreach('network', 'interface', s => push(input.network, s));

	return input;
};

// Where dnsmasq keeps its leases.
export function dnsmasq_lease_file(ctx) {
	let file = null;

	cursor(ctx.uci_dir, ctx.uci_savedir).foreach('dhcp', 'dnsmasq', s => {
		if (file == null)
			file = text(s.leasefile);
	});

	return (file != null && file != '') ? file : '/tmp/dhcp.leases';
};
