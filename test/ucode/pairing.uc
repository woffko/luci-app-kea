'use strict';

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, mode, done } from './lib.uc';
import * as config from 'luci.kea.config';
import * as jsonc from 'luci.kea.jsonc';
import * as pair from 'luci.kea.pair';
import * as pairing from 'luci.kea.pairing';

// Two nodes with files of their own, stand-ins for Kea and a transport that
// is worse than the real one: which of two different files it takes for the
// newer one is up to the test. test/run-pair-tests.sh repeats the main
// cases with two real systems.

const root = tmpdir();
const HA = '/usr/lib/kea/hooks/libdhcp_ha.so';

// The nodes share one clock, which moves only when somebody waits.
let now = 1900000000;
let count = 0;

// What a UCI file has in it, as the uci module gives it.
function uci_sections(path) {
	let content = fs.readfile(path);

	if (content == null)
		return null;

	let words = [];
	let parts = split(replace(replace(content, /(^|\n)#[^\n]*/g, ''), "'\\''", '\x01'), "'");

	// Every second part is inside quotes.
	for (let i = 0; i < length(parts); i++)
		if (i % 2)
			push(words, { quoted: replace(parts[i], '\x01', "'") });
		else
			push(words, ...filter(split(parts[i], /[ \t\n]+/), word => word != ''));

	let found = [];

	for (let i = 0; i < length(words); i++) {
		if (words[i] == 'config') {
			push(found, { '.type': words[++i], '.name': words[i + 1]?.quoted ?? `cfg${i}` });

			if (words[i + 1]?.quoted)
				i++;
		}
		else {
			let kind = words[i++];
			let section = found[length(found) - 1];
			let name = words[i++];

			if (kind == 'list')
				section[name] = [ ...(section[name] ?? []), words[i].quoted ];
			else
				section[name] = words[i].quoted;
		}
	}

	return found;
}

function kea_file(node, lease, extra) {
	return jsonc.stringify({
		Dhcp4: {
			'interfaces-config': { interfaces: [ 'br-lan/10.0.0.' + node.id ] },
			...(extra?.alone ? {} : { 'hooks-libraries': [ { library: HA, parameters: { 'high-availability': [ {
				'this-server-name': node.name,
				mode: 'hot-standby',
				peers: [
					{ name: 'one', url: 'http://10.0.0.1:8001/', role: 'primary' },
					{ name: 'two', url: 'http://10.0.0.2:8001/', role: 'standby' }
				]
			} ] } } ] }),
			'valid-lifetime': lease
		}
	});
}

function lease_of(node) {
	return json(fs.readfile(node.file)).Dhcp4['valid-lifetime'];
}

function make(id, name) {
	let base = `${root}/${++count}-${name}`;
	let node = { id, name, up: true, reloads: 0, pushes: 0, commands: [], logs: [], loaded: now, link: true,
		refuses: null, crashes: null, services: { dhcp6: false, dhcp_ddns: false, ctrl_agent: false } };

	config.mkdir_p(base + '/etc/config', 0o755);
	config.mkdir_p(base + '/etc/kea', 0o755);

	node.ctx = config.context({
		root: base,
		uci_dir: base + '/etc/config',
		run_dir: base + '/run',
		clock: () => now,
		validator: (item, file) => {
			let lease = json(fs.readfile(file)).Dhcp4?.['valid-lifetime'];

			return { valid: lease == null || lease != node.refuses, output: 'lifetime refused\nmore' };
		}
	});
	node.file = config.path(node.ctx, 'dhcp4');
	node.memory = pairing.load_memory(node.ctx);

	node.env = {
		ctx: node.ctx,
		now: () => now,
		sleep: ms => { now += int(ms / 1000); },
		random: () => sprintf('%04x', ++count),
		label: () => 'node' + id,
		log: line => push(node.logs, line),
		date: (file, stamp) => system(`touch -d @${stamp} ${file}`),
		own: () => ({ name: pair.own_name('dhcp4', jsonc.parse(fs.readfile(node.file) ?? '').config),
			addresses: [ { device: 'br-lan', address: '10.0.0.' + id, prefix: 24 } ] }),
		sections: () => uci_sections(pairing.shared_file(node.ctx)),
		services: () => node.services,
		services_time: () => 1000,
		set_service: (daemon, enabled) => { node.services = { ...node.services, [daemon]: enabled }; return true; },
		daemon: item => item == 'dhcp4' ?
			{ installed: true, enabled: true, running: node.up, died: node.died == true } :
			{ installed: item in (node.installed ?? []), enabled: node.services[item] == true, running: false, died: false },
		status: () => ({
			reachable: true,
			loaded_at: node.loaded,
			sockets: node.deaf ? { status: node.deaf, errors: [ 'port 67 is in use' ] } : { status: 'ready' },
			ha: [ {
				mode: 'hot-standby',
				local: { state: node.starting ? 'waiting' : (node.other?.up && node.link ? 'hot-standby' : 'partner-down') },
				remote: { in_touch: node.other?.up && node.link, interrupted: !(node.other?.up && node.link),
					state: node.other?.up && node.link ? 'hot-standby' : 'unavailable' }
			} ]
		}),
		command: (item, command) => {
			push(node.commands, command.command);

			if (command.command != 'config-reload')
				return { result: 0 };

			if (node.unloadable)
				return { result: 1, text: 'cannot open the lease file' };

			node.read();

			return { result: 0 };
		},
		reload: () => {
			node.reloads++;
			now++;
			node.asked = now;

			// As procd does: no signal for a file that is the same.
			if (fs.readfile(node.file) != node.seen)
				node.read();
		},
		asked_at: () => node.asked ?? 0,
		push: () => { node.pushes++; return node.link; },
		transport: () => 'ok',
		service_running: () => true
	};

	// What Kea ran with before the test
	node.read = () => {
		node.loaded = now;
		node.seen = fs.readfile(node.file);
		node.up = lease_of(node) != node.crashes;
		node.died = !node.up;
	};

	return node;
}

function two_nodes() {
	let one = make(1, 'one');
	let two = make(2, 'two');

	one.other = two;
	two.other = one;

	return [ one, two ];
}

// An edit made on a node, by whatever program, a second later.
function edit(node, content) {
	now++;
	fs.writefile(node.file + '.t', content);
	fs.rename(node.file + '.t', node.file);
	system(`touch -d @${now} ${node.file}`);
}

function apply(node) {
	node.env.reload();
}

function step(node) {
	return pairing.step(node.env, node.memory);
}

// One session of the transport: the file of "from" replaces that of "to".
function carry(from, to) {
	let content = fs.readfile(pairing.shared_file(from.ctx));

	if (content != null)
		fs.writefile(pairing.shared_file(to.ctx), content);
}

function rounds(one, two, times) {
	for (let i = 0; i < times; i++) {
		step(one);
		carry(one, two);
		step(two);
		carry(two, one);
	}
}

function verdict(node) {
	return pairing.report(node.env);
}

function codes(found) {
	return map(found.problems, problem => `${problem.node}:${problem.item}:${problem.code}:${problem.level}`);
}

// A pair in which both nodes run what "one" had.
function joined() {
	let pair_of = two_nodes(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 100));
	edit(two, kea_file(two, 777));
	apply(one);
	apply(two);
	pairing.request(one.ctx, 'start');
	rounds(one, two, 3);

	return [ one, two ];
}

test('nothing is written on nodes that were not made a pair', () => {
	let pair_of = two_nodes(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 100));
	rounds(one, two, 2);

	equal(fs.stat(pairing.shared_file(one.ctx)), null);
	equal(one.pushes + two.pushes, 0);

	let found = pairing.report(one.env);

	equal([ found.pair, found.enabled, found.me ], [ true, false, 'one' ]);
});

test('the node where the pair is started gives its configuration to the other', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	equal(lease_of(two), 100);
	equal(fs.readfile(two.file), kea_file(two, 100), 'with the name and the address of the other node');
	equal(length(config.list_backups(two.ctx, 'dhcp4').items), 1);
	equal(one.reloads, 1, 'the first node is not reloaded');
	equal(two.reloads, 2);
	equal([ verdict(one).level, verdict(two).level ], [ 'ok', 'ok' ]);
	equal(verdict(one).lost, []);
	equal(verdict(one).nodes, [ { name: 'one', label: 'node1', me: true }, { name: 'two', label: 'node2', me: false } ]);
	equal(mode(pairing.shared_file(one.ctx)), '600');
	equal(mode(pairing.memory_file(two.ctx)), '600');
});

test('an edit on either node reaches the other', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 3);
	equal(fs.readfile(one.file), kea_file(one, 200));
	equal(verdict(two).level, 'ok');

	edit(one, kea_file(one, 300));
	apply(one);
	rounds(one, two, 3);
	equal(lease_of(two), 300);
	equal(verdict(one).lost, []);
});

test('when all is told, nothing is written any more', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];
	let before = [ one.pushes, two.pushes, one.reloads, two.reloads, config.revision(pairing.memory_file(one.ctx)) ];

	rounds(one, two, 5);
	now += 1000;
	rounds(one, two, 5);
	equal([ one.pushes, two.pushes, one.reloads, two.reloads, config.revision(pairing.memory_file(one.ctx)) ], before);
});

test('a change that was saved and not applied stays on its node', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 200));
	rounds(one, two, 3);
	equal(lease_of(two), 100);
	equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ]);

	apply(one);
	rounds(one, two, 3);
	equal(lease_of(two), 200);
	equal(verdict(two).level, 'ok');
});

test('a node does not take a change while it is the only one that serves', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	carry(one, two);
	one.up = false;

	let before = two.reloads;

	step(two);
	equal([ lease_of(two), two.reloads ], [ 100, before ]);
	equal(codes(verdict(two)), [ 'two:dhcp4:partner-away:wait' ]);

	one.up = true;
	rounds(one, two, 3);
	equal(lease_of(two), 200);
});

test('a node that cannot take a version says why, and takes the next one', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	two.refuses = 200;
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);

	let found = verdict(one);

	equal(codes(found), [ 'two:dhcp4:invalid:bad' ]);
	equal(found.problems[0].detail, 'lifetime refused');
	equal(lease_of(two), 100);

	edit(one, kea_file(one, 300));
	apply(one);
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ]);
});

test('what was refused is tried again on request', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	two.refuses = 200;
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 2);
	two.refuses = null;
	rounds(one, two, 2);
	equal(lease_of(two), 100, 'not by itself');

	pairing.request(one.ctx, 'retry');
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);
});

test('a node whose Kea does not come up goes back to its former file', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	two.crashes = 200;
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);

	equal([ lease_of(two), two.up ], [ 100, true ]);
	equal(codes(verdict(one)), [ 'two:dhcp4:does-not-run:bad' ]);
	equal(lease_of(one), 200, 'the other node keeps its edit');
});

test('a configuration that breaks Kea on its own node does not get to the other', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	one.crashes = 200;
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);

	equal([ lease_of(two), two.up ], [ 100, true ]);
	ok('one:dhcp4:not-running:bad' in codes(verdict(two)), 'said: ' + join(' ', codes(verdict(two))));
});

test('a file Kea does not accept is not passed on', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	one.refuses = 200;
	edit(one, kea_file(one, 200));
	rounds(one, two, 3);
	equal(codes(verdict(two)), [ 'one:dhcp4:invalid-here:bad' ]);

	edit(one, '{ "Dhcp4": <?include "/etc/kea/x.json"?> }');
	rounds(one, two, 3);
	equal(codes(verdict(two)), [ 'one:dhcp4:include:bad' ]);
	equal(lease_of(two), 100);

	edit(two, kea_file(two, 300));
	apply(two);
	rounds(one, two, 3);
	equal([ lease_of(one), verdict(one).level ], [ 300, 'ok' ], 'a later edit of the other node replaces it');
});

test('high availability taken out on one node is not passed on', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 200, { alone: true }));
	rounds(one, two, 3);
	equal(codes(verdict(two)), [ 'one:dhcp4:ha-removed:bad' ]);
	equal(lease_of(two), 100);
});

test('of two edits made apart the later one counts, and the other is told of', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	one.link = two.link = false;
	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	one.link = two.link = true;
	rounds(one, two, 4);

	equal([ lease_of(one), lease_of(two) ], [ 300, 300 ]);

	for (let node in [ one, two ]) {
		let found = verdict(node);

		equal(found.level, 'ok');
		equal(map(found.lost, entry => [ entry.node, entry.item, entry.by ]), [ [ 'one', 'dhcp4', 'two' ] ]);

		let backup = config.path(one.ctx, 'dhcp4');

		equal(json(fs.readfile(one.ctx.backup_dir + '/kea-dhcp4.' + found.lost[0].backup + '.conf')).Dhcp4['valid-lifetime'], 200);
	}

	pairing.request(two.ctx, 'seen');
	rounds(one, two, 2);
	equal([ verdict(one).lost, verdict(two).lost ], [ [], [] ]);
});

test('the same edit made on both nodes is no conflict', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	edit(one, kea_file(one, 200));
	edit(two, kea_file(two, 200));
	apply(one);
	apply(two);
	step(one);
	step(two);

	let before = [ one.reloads, two.reloads ];

	rounds(one, two, 3);
	equal([ one.reloads, two.reloads ], before);
	equal([ verdict(one).level, verdict(one).lost ], [ 'ok', [] ]);
});

test('a node that was away asks its partner before it serves', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	two.up = false;
	edit(one, kea_file(one, 200));
	apply(one);
	step(one);

	two.memory = pairing.load_memory(two.ctx);
	two.up = two.starting = true;
	two.commands = [];
	two.env.push = () => {
		carry(one, two);
		return true;
	};

	let started = pairing.return_to_pair(two.env, two.memory);

	equal(two.commands[0], 'dhcp-disable');
	equal(two.commands[length(two.commands) - 1], 'dhcp-enable');
	equal(lease_of(two), 200);
	ok(started.enabled);
});

test('a partner that does not answer is not waited for for ever', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];
	let before = now;

	two.link = false;
	two.commands = [];
	pairing.return_to_pair(two.env, two.memory);
	ok(now - before <= 40, `waited ${now - before} seconds`);
	equal(two.commands, [ 'dhcp-disable', 'dhcp-enable' ]);
	equal(lease_of(two), 100);
});

test('a node with an old file from a backup gets the present one back', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];
	let old = {};

	for (let file in [ two.file, pairing.shared_file(two.ctx), pairing.memory_file(two.ctx) ])
		old[file] = fs.readfile(file);

	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);

	for (let file, content in old)
		fs.writefile(file, content);

	two.memory = pairing.load_memory(two.ctx);

	// The transport takes the old file for the newer one.
	carry(two, one);
	rounds(one, two, 4);
	equal([ lease_of(one), lease_of(two), verdict(two).level ], [ 200, 200, 'ok' ]);
	equal(verdict(one).lost, []);
});

test('a node that lost its memory or the shared file finds back', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	fs.unlink(pairing.memory_file(two.ctx));
	fs.unlink(pairing.shared_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	step(two);
	equal(fs.stat(pairing.shared_file(two.ctx)), null, 'it does not start a pair by itself');
	carry(one, two);
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(two), verdict(one).level ], [ 200, 'ok' ]);

	fs.writefile(pairing.shared_file(one.ctx), 'config pair');
	rounds(one, two, 3);
	equal(verdict(two).level, 'ok');
});

test('a file that disappeared is put back', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	fs.unlink(two.file);
	step(two);
	equal(fs.readfile(two.file), kea_file(two, 100));
});

test('switching a daemon on is part of the configuration of the pair', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	one.installed = two.installed = [ 'dhcp6' ];
	one.services = { ...one.services, dhcp6: true };
	rounds(one, two, 3);
	equal(two.services.dhcp6, true);

	pair_of = joined();

	let left = pair_of[0], right = pair_of[1];

	left.installed = [ 'dhcp6' ];
	left.services = { ...left.services, dhcp6: true };
	rounds(left, right, 3);
	equal(codes(verdict(left)), [ 'two:services:not-installed:bad' ]);
	equal(verdict(left).problems[0].detail, 'kea-dhcp6');
});

test('a pair that was ended leaves both files alone', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];

	pairing.request(two.ctx, 'stop');
	rounds(one, two, 2);
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);
	equal([ lease_of(one), lease_of(two), verdict(one).enabled ], [ 200, 100, false ]);

	pairing.request(two.ctx, 'start');
	rounds(one, two, 4);
	equal([ lease_of(one), lease_of(two), verdict(one).level ], [ 100, 100, 'ok' ]);
});

test('a file of a later release is left alone', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];
	let file = pairing.shared_file(one.ctx);

	fs.writefile(file, replace(fs.readfile(file), "format '1'", "format '2'"));

	let content = fs.readfile(file);

	edit(one, kea_file(one, 200));
	equal(step(one).code, 'newer');
	equal(fs.readfile(file), content);
	equal(verdict(one).file, 'newer');
});

// Any order of edits, sessions and looks ends with two identical nodes that
// have the last edit, whichever file the transport preferred on the way.
test('the nodes end up the same whatever happens in between', () => {
	let seed = 12345;
	let dice = sides => {
		seed = (seed * 1103515245 + 12345) % 2147483648;

		return int(seed / 65536) % sides;
	};

	for (let run = 0; run < 25; run++) {
		let nodes = joined();
		let last = 100;

		for (let i = 0; i < 30; i++) {
			let node = nodes[dice(2)];
			let kind = dice(10);

			if (kind < 3) {
				last = 1000 * (run + 1) + i;
				edit(node, kea_file(node, last));
				apply(node);
			}
			else if (kind < 6) {
				carry(node, node.other);
			}
			else {
				step(node);
			}
		}

		rounds(nodes[0], nodes[1], 6);
		equal([ lease_of(nodes[0]), lease_of(nodes[1]) ], [ last, last ], `run ${run}`);
		equal([ verdict(nodes[0]).level, verdict(nodes[1]).level ], [ 'ok', 'ok' ], `run ${run}: ` +
			join(' ', codes(verdict(nodes[0]))));
	}
});

rm_rf(root);
test('a file that is again what Kea runs with counts as applied after a reload', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	rounds(one, two, 1);
	edit(one, kea_file(one, 100));
	rounds(one, two, 1);
	equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ]);

	// procd sees the file Kea has and sends no signal.
	apply(one);
	rounds(one, two, 1);
	equal(length(filter(one.commands, name => name == 'config-reload')), 0, 'Kea gets time to follow a signal');
	now += 10;
	rounds(one, two, 2);
	equal(filter(one.commands, name => name == 'config-reload'), [ 'config-reload' ]);
	equal([ lease_of(two), verdict(one).level, verdict(two).level ], [ 100, 'ok', 'ok' ]);
});

test('without a wish of the user Kea is not told to read a file', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	now += 100;
	rounds(one, two, 3);
	ok(!('config-reload' in one.commands));
	equal(lease_of(two), 100);
});

test('a file Kea does not load is told with its reason, once for each try', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	one.unloadable = true;
	one.seen = fs.readfile(one.file);
	apply(one);
	now += 10;
	rounds(one, two, 3);
	equal(length(filter(one.commands, name => name == 'config-reload')), 1);

	let found = verdict(two);

	equal(codes(found), [ 'one:dhcp4:not-loaded:bad', 'two:dhcp4:author:wait' ]);
	equal(found.problems[0].detail, 'cannot open the lease file');

	one.unloadable = false;
	apply(one);
	now += 10;
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);
});

test('a socket that does not open is told, and the configuration still reaches the other node', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.deaf = 'failed';
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(two)) ], [ 200, [ 'one:dhcp4:sockets:bad' ] ]);
	equal(verdict(two).problems[0].detail, 'port 67 is in use');
});

test('a node that loses a socket by a new version goes back, one that had lost it before does not', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// Deaf before and after
	two.deaf = 'retrying';
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(one)) ], [ 200, [ 'two:dhcp4:sockets:wait' ] ]);

	// Deaf only with the new version
	two.deaf = null;
	rounds(one, two, 1);

	let status = two.env.status;

	two.env.status = name => ({ ...status(name),
		...(json(two.seen).Dhcp4['valid-lifetime'] == 300 ? { sockets: { status: 'failed', errors: [ 'port 67 is in use' ] } } : {}) });
	edit(one, kea_file(one, 300));
	apply(one);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(one)) ], [ 200, [ 'two:dhcp4:does-not-run:bad' ] ]);
	equal(verdict(one).problems[0].detail, 'port 67 is in use');
});

done();
