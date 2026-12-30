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

// The nodes share one time, which moves only when somebody waits. What the
// clock of a node says of it is up to the test: node.clock is added.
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
				'this-server-name': extra?.name ?? node.name,
				mode: 'hot-standby',
				peers: [
					{ name: 'one', url: `http://10.0.0.1:${extra?.port ?? 8001}/`, role: 'primary' },
					{ name: 'two', url: `http://10.0.0.2:${extra?.port ?? 8001}/`, role: 'standby' }
				]
			} ] } } ] }),
			'valid-lifetime': lease
		}
	});
}

function lease_of(node) {
	return jsonc.parse(fs.readfile(node.file)).config.Dhcp4['valid-lifetime'];
}

// Whether the servers of high availability reach each other. The port is
// part of the configuration, so both have to run with the same one.
function talks(node) {
	let port = of => match(of.seen ?? '', /:(80[0-9]+)\//)?.[1];

	return node.other?.up == true && node.link && (!node.seen || !node.other.seen || port(node) == port(node.other));
}

function make(id, name) {
	let base = `${root}/${++count}-${name}`;
	let node = { id, name, up: true, reloads: 0, pushes: 0, commands: [], orders: [], logs: [], loaded: now, link: true, clock: 0, asked: null, hashes: true,
		pid: ++count, started: now,
		refuses: null, crashes: null, services: { dhcp6: false, dhcp_ddns: false, ctrl_agent: false } };

	config.mkdir_p(base + '/etc/config', 0o755);
	config.mkdir_p(base + '/etc/kea', 0o755);

	node.ctx = config.context({
		root: base,
		uci_dir: base + '/etc/config',
		run_dir: base + '/run',
		clock: () => now + node.clock,
		validator: (item, file) => {
			let lease = jsonc.parse(fs.readfile(file)).config.Dhcp4?.['valid-lifetime'];

			return { valid: lease == null || lease != node.refuses, output: node.says ?? 'lifetime refused\nmore' };
		}
	});
	node.file = config.path(node.ctx, 'dhcp4');
	node.memory = pairing.load_memory(node.ctx);

	node.env = {
		ctx: node.ctx,
		now: () => now + node.clock,
		mono: () => now,
		offset: () => node.clock,
		sleep: ms => {
			now += int(ms / 1000);

			if (node.passes)
				node.passes();
		},
		random: () => sprintf('%04x', ++count),
		label: () => 'node' + id,
		log: line => push(node.logs, line),
		date: (file, stamp) => system(`touch -d @${stamp} ${file}`),
		own: () => ({ name: pair.own_name('dhcp4', jsonc.parse(fs.readfile(node.file) ?? '').config),
			addresses: [ { device: 'br-lan', address: '10.0.0.' + id, prefix: node.prefix ?? 24 } ] }),
		sections: () => uci_sections(pairing.shared_file(node.ctx)),
		services: () => node.services,
		// The files have the time of the simulation as that of their contents.
		changed: item => {
			let stat = fs.stat(config.path(node.ctx, item));

			return max(stat?.mtime ?? 0, stat?.ctime ?? 0);
		},
		services_time: () => 1000,
		set_service: (daemon, enabled) => { node.services = { ...node.services, [daemon]: enabled }; return true; },
		daemon: item => item == 'dhcp4' ?
			{ installed: true, enabled: true, running: node.up, died: node.died == true, pid: node.pid, started: node.started } :
			{ installed: item in (node.installed ?? []), enabled: node.services[item] == true,
				running: item in (node.running ?? []), died: false },
		status: item => item != 'dhcp4' ? { reachable: true, reload: 0, ha: [] } : ({
			reachable: !node.mute,
			reason: node.mute ? 'connect-failed' : null,
			serving: true,
			// By the clock of the system, which may have been set since
			reload: now - node.loaded + node.clock - (node.read_at ?? node.clock),
			uptime: now - node.started + node.clock - (node.started_by ?? 0),
			pid: node.pid,
			// What the first version of the code went by
			loaded_at: node.loaded + node.clock,
			sockets: node.deaf ? { status: node.deaf, errors: node.errors ?? [ 'port 67 is in use' ] } :
				{ status: 'ready', errors: [] },
			ha: [ {
				mode: 'hot-standby',
				local: { state: node.starting ? 'waiting' : (node.local ?? (talks(node) ? 'hot-standby' : 'partner-down')) },
				remote: { in_touch: talks(node), interrupted: !talks(node),
					state: talks(node) ? (node.other.local ?? 'hot-standby') : 'unavailable' }
			} ]
		}),
		hash: item => item == 'dhcp4' && node.hashes ? (node.digest ? node.digest(node.seen) : node.seen) : '',
		command: (item, command) => {
			push(node.commands, command.command);
			push(node.orders, command);

			if (command.command == 'config-get')
				return { result: 0, arguments: jsonc.parse(node.seen).config };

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

			let sig = config.revision(node.file);

			node.asked = { at: now, sig, since: node.asked?.sig == sig ? node.asked.since : now };
			node.running = filter(node.installed ?? [], item => node.services[item]);

			// As procd does: a new process, and none for a file that is the same
			if (fs.readfile(node.file) != node.seen)
				node.start();
		},
		asked_at: () => node.asked?.at ?? 0,
		asked: item => node.asked && item == 'dhcp4' ?
			{ at: node.asked.at, sig: node.asked.sig, ago: now - node.asked.at, since: node.asked.since,
				watched: node.asked.watched == true } : null,
		taken_back: item => node.back?.[item],
		push: () => { node.pushes++; return node.link; },
		transport: () => 'ok',
		service_running: () => true
	};

	// What Kea ran with before the test
	node.read = () => {
		node.loaded = now;
		node.read_at = node.clock;
		node.seen = fs.readfile(node.file);
		node.up = lease_of(node) != node.crashes;
		node.died = !node.up;
	};

	node.start = () => {
		node.pid = ++count;
		node.started = now;
		node.started_by = node.clock;
		node.read();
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

// A file put in place in the present second, as by a page
function save(node, content) {
	fs.writefile(node.file + '.t', content);
	fs.rename(node.file + '.t', node.file);
	system(`touch -d @${now + node.clock} ${node.file}`);
}

// An edit made on a node, by whatever program, a second later.
function edit(node, content) {
	now++;
	save(node, content);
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
	return pairing.report(node.env, true);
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

// The former file ran here, whatever a page would say of it now.
test('a node goes back also to a file that no page would save', () => {
	for (let remark in [ '// [hidden]\n', '# "password": "********"\n', '/* "secret": 1 ******** */\n' ]) {
		let pair_of = joined(), one = pair_of[0], two = pair_of[1];

		edit(two, remark + kea_file(two, 150));
		apply(two);
		rounds(one, two, 3);
		equal([ lease_of(one), verdict(two).level ], [ 150, 'ok' ], remark);

		two.crashes = 200;
		edit(one, kea_file(one, 200));
		apply(one);
		rounds(one, two, 3);
		equal([ lease_of(two), two.up ], [ 150, true ], remark);
		equal(index(fs.readfile(config.path(two.ctx, 'dhcp4')), remark), 0, 'the very file');
		equal(codes(verdict(one)), [ 'two:dhcp4:does-not-run:bad' ], remark);
	}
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

test('of two edits made apart the later one counts, whatever time a file or a clock had before', () => {
	// What came before: a file with a time it had elsewhere, a file edited while the
	// clock was ahead and first seen when it was set right, and a version made then
	for (let before in [ 'none', 'foreign', 'foreign-past', 'ahead', 'version-ahead' ])
		for (let first in [ 'one', 'two' ]) {
			let pair_of = joined(), one = pair_of[0], two = pair_of[1], label = `${before}, first ${first}`;
			let usual = one.env.changed;

			if (before == 'version-ahead')
				one.clock = 86400;

			edit(one, kea_file(one, 150));

			let placed = now;

			if (before in [ 'foreign', 'foreign-past' ]) {
				system(`touch -d @${now + (before == 'foreign' ? 86400 : -86400)} ${one.file}`);
				one.env.changed = () => placed;
			}

			if (before == 'ahead')
				one.env.changed = () => placed + 86400;

			apply(one);
			rounds(one, two, 4);
			one.clock = 0;
			equal([ lease_of(one), lease_of(two), verdict(one).level ], [ 150, 150, 'ok' ], label);

			if (before != 'version-ahead')
				equal(verdict(two).items.dhcp4.time <= now, true, label);

			one.env.changed = usual;

			// The last digits of a version are by chance, here the worst ones.
			let order = first == 'one' ? [ one, two ] : [ two, one ];
			let chance = [ one.env.random, two.env.random ];

			order[0].env.random = () => 'ffffffff';
			order[1].env.random = () => '00000000';
			one.link = two.link = false;

			for (let i, node in order) {
				now += 9;
				edit(node, kea_file(node, 200 + i));
				apply(node);
				step(node);
			}

			one.env.random = chance[0];
			two.env.random = chance[1];
			now += 9;
			one.link = two.link = true;
			rounds(one, two, 4);
			equal([ lease_of(one), lease_of(two) ], [ 201, 201 ], label);

			for (let node in [ one, two ]) {
				let found = verdict(node);

				equal([ found.level, map(found.lost, entry => [ entry.node, entry.by, now - entry.time ]) ],
					[ 'ok', [ [ order[0].name, order[1].name, now - found.items.dhcp4.time + 11 ] ] ], label);
				ok(found.items.dhcp4.time <= now, label);
			}

			pairing.request(two.ctx, 'seen');
			rounds(one, two, 2);
			equal([ verdict(one).lost, verdict(two).lost ], [ [], [] ], label);
		}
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
	two.passes = () => { two.starting = lease_of(two) != 200; };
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

test('a node that was away does not serve its former file while the partner is still starting with the present one', () => {
	for (let seconds in [ 8, 100 ]) {
		let pair_of = joined(), one = pair_of[0], two = pair_of[1];

		two.up = false;
		edit(one, kea_file(one, 200));
		apply(one);
		one.starting = true;
		step(one);

		let begin = now;
		let served = [];
		let command = two.env.command;

		two.memory = pairing.load_memory(two.ctx);
		two.up = true;
		two.env.push = () => {
			one.starting = now - begin < seconds;
			step(one);
			carry(one, two);
			carry(two, one);
			return true;
		};
		two.env.command = (name, order) => {
			if (order.command == 'dhcp-enable')
				push(served, lease_of(two));

			return command(name, order);
		};
		pairing.return_to_pair(two.env, two.memory);
		ok(now - begin <= 40, `waited ${now - begin} seconds`);
		// Not for longer than for a partner that does not answer
		equal(served[0], seconds == 8 ? 200 : 100);
	}
});

test('nor when something that passes keeps it from taking the present one', () => {
	// The user of the partner applies the change after six seconds, or never;
	// Kea does not see its partner for six seconds, or never does.
	for (let kind in [ 'written', 'partner-away' ])
		for (let seconds in [ 6, 1000 ]) {
			let pair_of = joined(), one = pair_of[0], two = pair_of[1];

			two.up = false;
			edit(one, kea_file(one, 200));

			if (kind == 'partner-away')
				apply(one);

			step(one);

			let begin = now, done = false;
			let served = [];
			let command = two.env.command, status = two.env.status;

			two.memory = pairing.load_memory(two.ctx);
			two.up = true;
			two.env.push = () => {
				if (kind == 'written' && !done && now - begin >= seconds) {
					apply(one);
					done = true;
				}

				step(one);
				carry(one, two);
				carry(two, one);
				return true;
			};
			two.env.status = name => {
				let found = status(name);

				if (kind == 'partner-away' && found.reachable && now - begin < seconds)
					found.ha[0].remote = { ...found.ha[0].remote, in_touch: false, state: 'unavailable' };

				return found;
			};
			two.env.command = (name, order) => {
				if (order.command == 'dhcp-enable')
					push(served, lease_of(two));

				return command(name, order);
			};
			pairing.return_to_pair(two.env, two.memory);
			equal([ kind, seconds, served[0] ], [ kind, seconds, seconds == 6 ? 200 : 100 ]);
			ok(now - begin <= 20, `${kind}: waited ${now - begin} seconds`);
		}
});

test('a partner that does not answer is not waited for for ever', () => {
	let pair_of = joined(), one = pair_of[0], two = pair_of[1];
	let before = now;

	two.link = false;
	two.commands = [];
	pairing.return_to_pair(two.env, two.memory);
	ok(now - before <= 40, `waited ${now - before} seconds`);
	equal(uniq(two.commands), [ 'dhcp-disable', 'dhcp-enable' ]);
	equal(two.commands[length(two.commands) - 1], 'dhcp-enable');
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
	apply(one);
	rounds(one, two, 3);
	equal(two.services.dhcp6, true);

	pair_of = joined();

	let left = pair_of[0], right = pair_of[1];

	left.installed = [ 'dhcp6' ];
	left.services = { ...left.services, dhcp6: true };
	apply(left);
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

test('a file that is again what Kea runs with counts as applied after a reload', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	rounds(one, two, 1);
	edit(one, kea_file(one, 100));

	// The service was started again and does not know what Kea had.
	one.memory = pairing.load_memory(one.ctx);
	one.memory.loaded = {};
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

test('a file that was changed and changed back needs no reload', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	rounds(one, two, 1);
	edit(one, kea_file(one, 200));
	rounds(one, two, 1);
	equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ]);
	edit(one, kea_file(one, 100));
	rounds(one, two, 2);
	equal([ one.reloads, codes(verdict(two)), lease_of(two) ], [ 1, [], 100 ]);

	// The same with a file that could not be shared in between
	edit(one, '{ "Dhcp4": <?include "/etc/kea/x.json"?> }');
	rounds(one, two, 1);
	edit(one, kea_file(one, 100));
	rounds(one, two, 2);
	equal([ one.reloads, codes(verdict(two)) ], [ 1, [] ]);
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
	step(one);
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

// ---- cases of the external review of 0.17.0 ------------------------------------------

function send(from, to, lease, extra) {
	edit(from, kea_file(from, lease, extra));
	apply(from);
	step(from);
	carry(from, to);
}

test('what Kea says about a file is passed on without its secrets', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// The node's own file
	one.refuses = 200;
	edit(one, replace(kea_file(one, 200), '"valid-lifetime"', '"password": "TopSecret", "valid-lifetime"'));
	one.says = 'cannot use TopSecret here';
	rounds(one, two, 2);
	equal(codes(verdict(two)), [ 'one:dhcp4:invalid-here:bad' ]);

	for (let node in [ one, two ]) {
		equal(index(sprintf('%J', verdict(node)), 'TopSecret'), -1, node.name);
		equal(index(fs.readfile(pairing.shared_file(node.ctx)), 'TopSecret'), -1, node.name);
	}

	// A version the other node refuses: its secret is in no file there
	one.refuses = null;
	two.refuses = 200;
	two.says = 'cannot use TopSecret here';
	now += 60;
	apply(one);
	rounds(one, two, 3);
	equal(codes(verdict(one)), [ 'two:dhcp4:invalid:bad' ]);
	equal(verdict(one).problems[0].detail, 'cannot use ******** here');
});

test('a pair is not started from a node whose file cannot be shared', () => {
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];

	edit(one, '{ "Dhcp4": <?include "/etc/kea/x.json"?> }');
	edit(two, kea_file(two, 777));
	one.seen = 'x';
	apply(two);
	equal(pairing.start_objection(one.env), { item: 'dhcp4', code: 'include', detail: '' });
	pairing.request(one.ctx, 'start');
	rounds(one, two, 3);
	equal([ verdict(one).enabled, verdict(two).enabled ], [ false, false ]);
	equal(fs.readfile(one.file), '{ "Dhcp4": <?include "/etc/kea/x.json"?> }');
	equal(pairing.start_objection(two.env), null);
});

test('a file saved within the second of a reload does not count as read', () => {
	for (let later in [ 0, 1 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, kea_file(one, 200));
		apply(one);
		rounds(one, two, 3);
		equal(lease_of(two), 200);

		// Saved, not applied, and with the date of the reload
		fs.writefile(one.file + '.t', kea_file(one, 300));
		fs.rename(one.file + '.t', one.file);
		system(`touch -d @${one.loaded + later} ${one.file}`);
		rounds(one, two, 3);
		equal([ lease_of(two), codes(verdict(two)) ], [ 200, [ 'one:dhcp4:not-applied:wait' ] ]);

		apply(one);
		rounds(one, two, 3);
		equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ]);
	}
});

test('a reload nobody asked this application for counts, also within the same second', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	rounds(one, two, 1);
	edit(one, kea_file(one, 200));
	one.read();
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);
});

test('a node whose Kea ended or was stopped is not called identical', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	two.up = false;
	two.died = true;
	rounds(one, two, 1);
	equal(verdict(one).level, 'ok', 'a restart takes a moment');
	now += 40;
	rounds(one, two, 2);
	equal([ codes(verdict(one)), codes(verdict(two)) ],
		[ [ 'two:dhcp4:not-running:bad' ], [ 'two:dhcp4:not-running:bad' ] ]);

	two.died = false;
	rounds(one, two, 2);
	equal(codes(verdict(one)), [ 'two:dhcp4:stopped:bad' ]);

	two.up = true;
	rounds(one, two, 2);
	equal(verdict(one).level, 'ok');

	// Stopped on both: nothing is different.
	one.up = two.up = false;
	rounds(one, two, 1);
	now += 40;
	rounds(one, two, 2);
	equal(verdict(one).level, 'ok');
});

test('a node does not reload while its partner cannot stand in for it', () => {
	for (let state in [ 'in-maintenance', 'terminated', 'waiting', 'syncing', 'ready' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		send(one, two, 200);
		one.local = state;

		let before = two.reloads;

		step(two);
		equal([ two.reloads, codes(verdict(two)) ], [ before, [ 'two:dhcp4:partner-away:wait' ] ], state);

		one.local = null;
		rounds(one, two, 2);
		equal(lease_of(two), 200);
	}
});

test('an edit that costs its node a socket is not passed on, a fault from before does not matter', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// The second node had a fault of its own all the while.
	two.deaf = 'failed';
	two.errors = [ 'no address on br-guest' ];
	step(two);
	one.deaf = 'failed';
	one.errors = [ 'no address on br-lan' ];
	send(one, two, 200);
	rounds(one, two, 2);
	equal([ lease_of(two), two.reloads ], [ 100, 2 ]);
	ok('one:dhcp4:sockets:bad' in codes(verdict(two)), join(' ', codes(verdict(two))));

	one.deaf = null;
	rounds(one, two, 3);
	equal(lease_of(two), 200, 'it is once the socket is there');
});

test('a node that had one fault goes back when a new version brings another', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = two.env.status;

	two.env.status = name => ({ ...status(name), sockets: { status: 'failed', errors: [ 'no address on br-guest',
		...(match(two.seen, /"valid-lifetime": 300/) ? [ 'no address on br-lan' ] : []) ] } });
	send(one, two, 200);
	rounds(one, two, 2);
	equal(lease_of(two), 200, 'the same fault as before');

	send(one, two, 300);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(one)) ], [ 200, [ 'two:dhcp4:does-not-run:bad' ] ]);
	equal(verdict(one).problems[0].detail, 'no address on br-lan');
});

test('waiting for the partner at the start goes by time and not by the clock', () => {
	for (let jump in [ -3600, 3600 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let before = now, limits = [];

		two.link = false;
		two.orders = [];
		two.passes = () => { two.clock = jump; };
		two.env.push = limit => { push(limits, limit); now += 2; return false; };
		pairing.return_to_pair(two.env, two.memory);
		ok(now - before >= 28 && now - before <= 40, `clock ${jump}: waited ${now - before} seconds`);

		let holds = filter(two.orders, order => order.command == 'dhcp-disable');

		ok(length(holds) > 5, 'a reload in between gives the server free again: it is told more than once');

		for (let hold in holds)
			ok(hold.arguments['max-period'] <= 30 && hold.arguments['max-period'] > 0, sprintf('%J', hold));

		for (let limit in limits)
			ok(limit > 0 && limit <= 5000, `one try may take ${limit} ms`);
	}
});

test('a server that was told to wait is let go, also when the service ends meanwhile', () => {
	let nodes = joined(), two = nodes[1];
	let held = fs.dirname(two.ctx.lock_file) + '/pair-held-dhcp4';
	let sections = two.env.sections;

	two.commands = [];
	two.env.sections = () => die('killed');

	try {
		pairing.return_to_pair(two.env, two.memory);
	}
	catch (e) {
	}

	ok(fs.access(held), 'noted');
	ok(!('dhcp-enable' in two.commands));

	// Kea reads its files at the moment and does not take the command.
	let command = two.env.command;

	two.env.sections = sections;
	two.env.command = () => ({ error: 'connect-failed' });
	equal([ pairing.release(two.env), !!fs.access(held) ], [ false, true ]);
	two.env.command = command;
	equal([ pairing.release(two.env), !!fs.access(held) ], [ true, false ]);
	equal(two.commands[length(two.commands) - 1], 'dhcp-enable');

	two.commands = [];
	equal([ pairing.release(two.env), two.commands ], [ true, [] ]);
});

test('nodes with different masks do not hand a file back and forth', () => {
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];

	two.prefix = 23;
	edit(one, kea_file(one, 100));
	edit(two, kea_file(two, 777));
	apply(one);
	apply(two);
	pairing.request(one.ctx, 'start');
	rounds(one, two, 4);

	let before = [ one.reloads, two.reloads, one.pushes, two.pushes ];

	rounds(one, two, 5);
	equal([ one.reloads, two.reloads, one.pushes, two.pushes ], before);
	equal(codes(verdict(one)), [ 'two:dhcp4:other-mask:bad' ]);
});

test('daemons switched on and off on both nodes apart: the replaced choice is told', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.installed = two.installed = [ 'dhcp6', 'ctrl_agent' ];
	rounds(one, two, 1);
	one.services = { ...one.services, dhcp6: true };
	one.env.services_time = () => now;
	apply(one);
	step(one);
	now += 5;
	two.services = { ...two.services, ctrl_agent: true };
	two.env.services_time = () => now;
	apply(two);
	step(two);
	rounds(one, two, 4);
	equal(one.services, two.services);
	equal(one.services.dhcp6, false);
	equal(verdict(two).lost[0].services, { dhcp6: true, ctrl_agent: false, dhcp_ddns: false });
	equal(map(verdict(two).lost, entry => [ entry.node, entry.item, entry.backup ]), [ [ 'one', 'services', '' ] ]);
});

test('of two switches made apart the later one counts, also after a file with a time to come', () => {
	for (let first in [ 'one', 'two' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1], order = first == 'one' ? [ one, two ] : [ two, one ];
		let at = now + 86400;
		let flip = (node, name) => {
			now += 9;
			node.services = { ...node.services, [name]: !node.services[name] };
			node.env.services_time = () => at;
			apply(node);
		};

		one.installed = two.installed = [ 'dhcp6', 'ctrl_agent' ];
		rounds(one, two, 1);
		flip(one, 'dhcp6');
		rounds(one, two, 4);
		equal([ two.services.dhcp6, verdict(two).items.services.time <= now ], [ true, true ], first);

		// The last digits of a version are by chance, here the worst ones.
		order[0].env.random = () => 'ffffffff';
		order[1].env.random = () => '00000000';
		one.link = two.link = false;
		at = now + 9;
		flip(order[0], 'dhcp6');
		step(order[0]);
		at = now + 9;
		flip(order[1], 'ctrl_agent');
		step(order[1]);
		one.link = two.link = true;
		rounds(one, two, 4);
		equal([ one.services, two.services ], [ order[1].services, order[1].services ], first);
		equal([ one.services.dhcp6, one.services.ctrl_agent, verdict(one).lost[0]?.node ], [ true, true, first ], first);
	}
});

test('a node that lost its memory in an upgrade still knows its own edit', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(two, kea_file(two, 200));
	apply(two);
	fs.unlink(pairing.memory_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	rounds(two, one, 3);
	equal([ lease_of(one), lease_of(two), verdict(one).level ], [ 200, 200, 'ok' ]);
});

test('taking one file does not apply a saved change of another daemon', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let dhcp6 = lease => jsonc.stringify({ Dhcp6: { 'valid-lifetime': lease } });

	let runs_dhcp6 = node => {
		let asked = node.env.asked;

		node.installed = node.running = [ 'dhcp6' ];
		node.services = { ...node.services, dhcp6: true };
		fs.writefile(config.path(node.ctx, 'dhcp6'), dhcp6(1));
		node.env.asked = item => item == 'dhcp4' ? asked(item) :
			{ at: now - 1, sig: config.revision(config.path(node.ctx, item)), ago: 1 };
	};

	map(nodes, runs_dhcp6);
	rounds(one, two, 3);
	equal(verdict(one).level, 'ok');
	edit(two, kea_file(two, 200));
	now += 100;
	fs.writefile(config.path(one.ctx, 'dhcp6'), dhcp6(2) + ' ');
	system(`touch -d @${now} ${config.path(one.ctx, 'dhcp6')}`);

	let before = two.reloads;

	rounds(one, two, 3);
	equal([ two.reloads, lease_of(one) ], [ before, 100 ]);
	ok('two:dhcp6:unapplied:wait' in codes(verdict(one)), join(' ', codes(verdict(one))));

	two.mute = true;
	rounds(one, two, 2);
	equal(two.reloads, before, 'a silent control socket cannot release another pending file');
	two.mute = false;
	apply(two);
	rounds(one, two, 4);
	equal(json(fs.readfile(config.path(two.ctx, 'dhcp6'))).Dhcp6['valid-lifetime'], 2);
	equal(lease_of(one), 200);
});

test('two words of a node with one number settle in one exchange', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// As after a loss of memory and of the shared file
	one.memory.state.nodes.one.seq = 1;
	two.memory.state.nodes.one = { ...two.memory.state.nodes.one, seq: 1,
		items: { ...two.memory.state.nodes.one.items, dhcp4: { state: 'written', version: 'x' } } };
	fs.writefile(pairing.shared_file(one.ctx), pair.encode(one.memory.state));
	fs.writefile(pairing.shared_file(two.ctx), pair.encode(two.memory.state));
	rounds(one, two, 3);

	let before = [ one.pushes, two.pushes ];

	rounds(one, two, 5);
	equal([ one.pushes, two.pushes ], before);
	equal(verdict(two).level, 'ok');
});

test('a file changed in place, with the same size and in the same second, is checked again', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	step(one);

	let stamp = fs.stat(one.file).mtime;
	let file = fs.open(one.file, 'w');

	one.refuses = 300;
	file.write(kea_file(one, 300));
	file.close();
	system(`touch -d @${stamp} ${one.file}`);
	one.read();
	one.asked = null;
	now += 100;
	rounds(one, two, 3);
	equal(lease_of(two), 100);
	ok('one:dhcp4:invalid-here:bad' in codes(verdict(two)), join(' ', codes(verdict(two))));
});

test('a change that does not arrive is a fault, also after a clock was ahead', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.clock = 30 * 86400;
	send(one, two, 200);
	rounds(one, two, 3);
	equal(verdict(one).level, 'ok');
	one.clock = 0;
	send(one, two, 300);
	equal(verdict(one).level, 'wait');
	now += 300;
	step(one);
	equal(codes(verdict(one)), [ 'two:dhcp4:behind:bad' ]);
});

test('a service that ended while it tried a version finishes the trial', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let sleep = two.env.sleep;

	two.crashes = 200;
	send(one, two, 200);
	two.env.sleep = () => die('killed');

	try {
		step(two);
	}
	catch (e) {
	}

	equal([ lease_of(two), two.died ], [ 200, true ]);
	two.env.sleep = sleep;
	two.memory = pairing.load_memory(two.ctx);
	rounds(one, two, 2);
	equal([ lease_of(two), two.up, codes(verdict(one)) ], [ 100, true, [ 'two:dhcp4:does-not-run:bad' ] ]);
});

test('a file copied from the partner with its name is put right, and is no source', () => {
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 100));
	edit(two, kea_file(two, 100, { name: 'one' }));
	apply(one);
	apply(two);
	equal(pairing.report(two.env).me, 'two');
	equal(pairing.start_objection(two.env), { item: 'dhcp4', code: 'wrong-name', detail: 'two' });
	pairing.request(one.ctx, 'start');
	rounds(one, two, 3);
	equal(fs.readfile(two.file), kea_file(two, 100));
	equal([ verdict(one).level, verdict(two).level ], [ 'ok', 'ok' ]);
});

test('the backup of a replaced edit stays as long as the note on it', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.link = two.link = false;
	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	one.link = two.link = true;
	rounds(one, two, 4);

	let backup = verdict(one).lost[0].backup;

	for (let i = 0; i < 14; i++) {
		now++;
		config.save(one.ctx, 'dhcp4', kea_file(one, 400 + i));
	}

	let ids = map(config.list_backups(one.ctx, 'dhcp4').items, item => item.id);

	ok(backup in ids, 'kept');
	equal(length(ids), one.ctx.backup_keep + 1);

	pairing.request(one.ctx, 'seen');
	apply(one);
	rounds(one, two, 2);
	config.save(one.ctx, 'dhcp4', kea_file(one, 500));
	ok(!(backup in map(config.list_backups(one.ctx, 'dhcp4').items, item => item.id)), 'and goes afterwards');
});

test('an edit a node went back to is not told as replaced', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.link = two.link = false;
	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	one.crashes = 300;
	one.link = two.link = true;
	rounds(one, two, 4);
	equal([ lease_of(one), one.up ], [ 200, true ]);
	equal([ codes(verdict(two)), verdict(two).lost ], [ [ 'one:dhcp4:does-not-run:bad' ], [] ]);
});

test('a silent DHCP socket cannot confirm the availability of the partner', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	two.mute = true;
	send(one, two, 200);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(one)) ], [ 100, [ 'two:dhcp4:no-status:wait' ] ]);
	two.mute = false;
	rounds(one, two, 2);
	equal(verdict(one).level, 'ok');
});

test('another port for high availability gets to the partner, although the servers lose each other', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	send(one, two, 200, { port: 8005 });
	equal(two.env.status('dhcp4').ha[0].local.state, 'partner-down');
	rounds(one, two, 3);
	equal(fs.readfile(two.file), kea_file(two, 200, { port: 8005 }));
	equal(verdict(one).level, 'ok');
});

test('a version with which the servers lose each other is not kept', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = two.env.status;

	two.env.status = name => {
		let found = status(name);

		if (match(two.seen, /"valid-lifetime": 200/)) {
			found.ha[0].local.state = 'partner-down';
			found.ha[0].remote = { in_touch: false, interrupted: true, state: 'unavailable' };
		}

		return found;
	};
	send(one, two, 200);
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(one)) ], [ 100, [ 'two:dhcp4:no-contact:bad' ] ]);
});

test('a request to a file of a later release does not wait there', () => {
	let nodes = two_nodes(), one = nodes[0];

	edit(one, kea_file(one, 100));
	fs.writefile(pairing.shared_file(one.ctx), "config pair 'pair'\n\toption format '2'\n\toption enabled '1'\n");
	pairing.request(one.ctx, 'start');
	equal(step(one).code, 'newer');
	equal(pairing.requested(one.ctx), []);
});

test('a node that is taken out of the pair says so', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	pairing.leave(two.env, two.memory);
	carry(two, one);
	step(one);
	equal(codes(verdict(one)), [ 'two:dhcp4:left:bad' ]);

	// Installed again, it is back.
	fs.unlink(pairing.memory_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	rounds(one, two, 3);
	equal(verdict(one).level, 'ok');
});

test('a trial requires a writable journal before replacing the file', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let before = two.reloads;

	send(one, two, 222);
	fs.mkdir(pairing.memory_file(two.ctx) + '.new');
	step(two);
	equal([ lease_of(two), two.reloads, two.memory.trial ], [ 100, before, null ]);
});

test('a server stuck in waiting after a reload rolls back', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let reload = two.env.reload;

	two.env.reload = () => {
		reload();
		two.starting = lease_of(two) == 222;
	};
	send(one, two, 222);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 100, 'does-not-run' ]);
});

test('a same-size in-place repair supersedes an interrupted trial', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let sleep = two.env.sleep;

	two.crashes = 222;
	send(one, two, 222);
	two.env.sleep = () => die('killed');

	try {
		step(two);
	}
	catch (e) {
	}

	two.env.sleep = sleep;
	two.memory = pairing.load_memory(two.ctx);
	ok(two.memory.trial?.backup);

	let stamp = fs.stat(two.file).mtime;
	let sig = config.stat_revision(two.file);

	fs.writefile(two.file, replace(fs.readfile(two.file), '222', '333'));
	system(`touch -d @${stamp} ${two.file}`);
	equal(config.stat_revision(two.file), sig);
	step(two);
	equal(lease_of(two), 333);
});

test('a failed restore is visible and retried after a restart', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	two.crashes = 222;
	send(one, two, 222);
	two.passes = () => { two.refuses = 100; };
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 222, 'rollback-failed' ]);
	two.memory = pairing.load_memory(two.ctx);
	ok(two.memory.trial?.failure);
	two.refuses = null;
	two.passes = null;
	step(two);
	equal([ lease_of(two), two.memory.trial, two.up ], [ 100, null, true ]);
});

test('a same-second save requires proof after a restart or loss of the live hash', () => {
	for (let cold in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		one.asked = null;
		one.read();
		fs.writefile(one.file, kea_file(one, 222));
		system('touch -d @' + now + ' ' + one.file);

		if (cold)
			one.memory = pairing.load_memory(one.ctx);
		else
			one.hashes = false;

		rounds(one, two, 3);
		equal([ lease_of(two), codes(verdict(two)) ], [ 100, [ 'one:dhcp4:not-applied:wait' ] ]);
		apply(one);
		rounds(one, two, 3);
		equal(lease_of(two), 222);
	}
});

test('a save about the second of a reload from elsewhere has Kea read the file once more', () => {
	for (let cold in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, kea_file(one, 111));
		one.read();
		one.asked = null;
		fs.writefile(one.file, kea_file(one, 222));
		system('touch -d @' + now + ' ' + one.file);

		if (cold)
			one.memory = pairing.load_memory(one.ctx);

		// The other node cannot stand in while Kea reads it.
		two.up = false;
		step(one);
		equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands ], [ 'written', false ]);

		two.up = true;
		rounds(one, two, 3);
		equal(filter(one.commands, name => name == 'config-reload'), [ 'config-reload' ]);
		equal([ one.seen == fs.readfile(one.file), lease_of(two), verdict(two).level ], [ true, 222, 'ok' ]);
	}
});

test('readiness follows a running daemon even when its file is unchanged', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;

	one.deaf = 'failed';
	rounds(one, two, 2);
	equal(codes(verdict(two)), [ 'one:dhcp4:sockets:bad' ]);
	one.deaf = null;
	one.env.status = name => ({ ...status(name), serving: false });
	rounds(one, two, 2);
	// The partner has it held for a moment while it fetches the leases
	equal(codes(verdict(two)), [ 'one:dhcp4:disabled:wait' ]);
	now += pair.GRACE + 1;
	rounds(one, two, 2);
	equal(codes(verdict(two)), [ 'one:dhcp4:disabled:bad' ]);
	// Also by a clock that is behind that of the other node by more
	two.clock = -1000;
	equal(codes(verdict(two)), [ 'one:dhcp4:disabled:bad' ]);
	two.clock = 0;
	one.env.status = status;
	rounds(one, two, 2);
	equal(verdict(two).level, 'ok');
	one.mute = true;
	step(one);
	now += 31;
	rounds(one, two, 2);
	equal(codes(verdict(two)), [ 'one:dhcp4:no-answer:bad' ]);
});

test('unknown socket history cannot authorize a new version', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.memory = pairing.load_memory(one.ctx);
	one.deaf = 'failed';
	send(one, two, 222);
	rounds(one, two, 2);
	equal(lease_of(two), 100);
});

test('release is scoped to the held families and a failure does not starve IPv6', () => {
	let nodes = joined(), two = nodes[1];
	let called = [];

	two.installed = two.running = [ 'dhcp6' ];
	two.env.command = (name, order) => {
		push(called, [ name, order.command, order.arguments?.['origin-id'] ]);
		return { result: name == 'dhcp4' && order.command == 'dhcp-enable' ? 1 : 0 };
	};
	pairing.return_to_pair(two.env, two.memory);
	equal(slice(called, -2), [ [ 'dhcp4', 'dhcp-enable', pairing.HOLD_ORIGIN ],
		[ 'dhcp6', 'dhcp-enable', pairing.HOLD_ORIGIN ] ]);
	equal(called[0], [ 'dhcp4', 'dhcp-disable', pairing.HOLD_ORIGIN ]);
	called = [];
	ok(!pairing.release(two.env));
	equal(called, [ [ 'dhcp4', 'dhcp-enable', pairing.HOLD_ORIGIN ] ]);
});

test('a heartbeat change cannot bypass maintenance and service switches wait too', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let file = json(kea_file(one, 222));
	let before = two.reloads;

	file.Dhcp4['hooks-libraries'][0].parameters['high-availability'][0]['heartbeat-delay'] = 9999;
	edit(one, jsonc.stringify(file));
	apply(one);
	step(one);
	carry(one, two);
	one.local = 'in-maintenance';
	two.local = 'partner-in-maintenance';
	step(two);
	equal([ two.reloads, lease_of(two), two.memory.words.dhcp4.code ], [ before, 100, 'partner-away' ]);
	two.local = 'in-maintenance';
	// Another file than at its start, if only by a remark: a reload starts it
	// again, also when it was told over its socket to read the file.
	edit(two, fs.readfile(two.file) + '// a remark\n');
	two.read();
	now += 5;
	one.installed = two.installed = [ 'dhcp6' ];
	one.services = { ...one.services, dhcp6: true };
	apply(one);
	rounds(one, two, 2);
	equal([ two.reloads, two.services.dhcp6, pairing.apply_objection(two.env) ], [ before, false, 'maintenance' ]);
});

test('a lost baseline with a newer version on each side requires a deliberate choice', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	send(one, two, 222);
	edit(two, kea_file(two, 333));
	apply(two);
	fs.unlink(pairing.memory_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	rounds(one, two, 3);
	equal([ lease_of(one), lease_of(two), codes(verdict(one)) ], [ 222, 333, [ 'two:dhcp4:base-lost:bad' ] ]);
	two.memory = pairing.load_memory(two.ctx);
	step(two);
	equal(lease_of(two), 333);
	pairing.request(two.ctx, 'stop');
	rounds(two, one, 2);
	pairing.request(two.ctx, 'start');
	rounds(two, one, 3);
	equal([ lease_of(one), lease_of(two) ], [ 333, 333 ]);
});

test('six unread conflicts keep their backups and an earlier acknowledgement has a limit', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	for (let i = 0; i < 6; i++) {
		edit(one, kea_file(one, 210 + i));
		apply(one);
		step(one);
		edit(two, kea_file(two, 310 + i));
		apply(two);
		step(two);
		rounds(one, two, 3);
	}

	let lost = verdict(two).lost;

	equal(length(lost), 6);

	for (let entry in lost)
		ok(fs.access(one.ctx.backup_dir + '/kea-dhcp4.' + entry.backup + '.conf'));

	pairing.request(two.ctx, 'seen', slice(lost, 1));
	rounds(two, one, 3);
	equal(verdict(one).lost, [ lost[0] ]);
});

test('a disappearing address is not a new edit to distribute', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let current = one.memory.state.items.dhcp4.version;
	let own = one.env.own;

	one.env.own = () => ({ name: 'one', addresses: [] });
	rounds(one, two, 2);
	equal([ one.memory.state.items.dhcp4.version, codes(verdict(two)) ],
		[ current, [ 'one:dhcp4:address-changed:bad' ] ]);
	one.env.own = own;
	rounds(one, two, 2);
	equal(verdict(two).level, 'ok');
});

test('a delivery while dating the shared file survives the local write', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let date = two.env.date;
	let arrived = false;

	edit(one, kea_file(one, 207));
	apply(one);
	step(one);
	two.clock = -1000;
	two.env.date = (file, stamp) => {
		carry(one, two);
		arrived = true;
		return date(file, stamp);
	};
	system('touch -d @' + now + ' ' + pairing.shared_file(two.ctx));
	pairing.request(two.ctx, 'retry');
	ok(!step(two).settled);
	ok(arrived);
	equal(pair.decode(two.env.sections()).state.items.dhcp4.version, one.memory.state.items.dhcp4.version);
});

test('read-only reports omit diagnostic text from older peers', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let state = one.memory.state;

	state.nodes.two.seq++;
	state.nodes.two.items.dhcp4 = { version: state.items.dhcp4.version, state: 'failed',
		code: 'not-loaded', detail: 'previous credential' };
	fs.writefile(pairing.shared_file(one.ctx), pair.encode(state));
	equal(verdict(one).problems[0].detail, 'previous credential');
	equal(index(sprintf('%J', pairing.report(one.env)), 'previous credential'), -1);
});

test('release still enables dhcp6 when dhcp4 fails without a control socket', () => {
	let nodes = joined(), two = nodes[1];
	let d6_dis = 0, d6_en = 0;

	let status = two.env.status;

	two.installed = two.running = [ 'dhcp6' ];
	two.env.status = item => item == 'dhcp4' ? { reachable: false, reason: 'no-control-socket' } : status(item);
	two.env.command = (item, cmd) => {
		if (item == 'dhcp4')
			return { result: 1, text: 'no-control-socket' };

		if (cmd.command == 'dhcp-disable')
			d6_dis++;

		if (cmd.command == 'dhcp-enable')
			d6_en++;

		return { result: 0 };
	};

	pairing.return_to_pair(two.env, two.memory);
	ok(d6_dis > 0);
	equal(d6_en, 1);
	equal(pairing.release(two.env), true);
});

test('local maintenance and partner maintenance with reordered peers block reload', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// Local node in maintenance waits with maintenance code
	send(one, two, 200);
	two.local = 'in-maintenance';
	let before = two.reloads;
	step(two);
	equal([ two.reloads, two.memory.words.dhcp4.code ], [ before, 'maintenance' ]);

	// Partner in maintenance with reversed peer order on node2 still waits
	two.local = 'partner-in-maintenance';
	one.local = 'in-maintenance';
	let parsed = jsonc.parse(fs.readfile(two.file)).config;
	let peers = parsed.Dhcp4['hooks-libraries'][0].parameters['high-availability'][0].peers;
	parsed.Dhcp4['hooks-libraries'][0].parameters['high-availability'][0].peers = [ peers[1], peers[0] ];
	fs.writefile(two.file, jsonc.stringify(parsed));
	two.memory.known.dhcp4.text = pair.comparable('dhcp4', pair.share('dhcp4', fs.readfile(two.file), two.env.own()).config);
	two.read();
	step(two);
	equal([ two.reloads, two.memory.words.dhcp4.code ], [ before, 'partner-away' ]);
});

test('negative status.reload and same-second stale hash do not count as read', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// Negative reload (backward NTP step on Kea 3.0.4)
	let orig_status = one.env.status;
	edit(one, kea_file(one, 200));
	one.env.status = name => ({ ...orig_status(name), reload: -57 });
	step(one);
	equal(one.memory.words.dhcp4.state, 'written');

	// Same-second asked reload that failed to change config hash
	one.env.status = orig_status;
	one.env.asked = () => ({ at: now, ago: 0, sig: config.revision(one.file) });
	one.env.status = name => ({ ...orig_status(name), reload: 0 });
	step(one);
	equal(one.memory.words.dhcp4.state, 'written');
});

test('report masks pre-existing unmasked detail in kea-pair', () => {
	let nodes = joined(), one = nodes[0];
	let st = { ...one.memory.state };

	st.nodes.one.seq += 5;
	st.nodes.one.items.dhcp4 = { version: st.items.dhcp4.version, state: 'failed', code: 'invalid-here', detail: 'bad "OldSecret42"' };
	fs.writefile(pairing.shared_file(one.ctx), pair.encode(st));
	edit(one, replace(kea_file(one, 100), '"valid-lifetime"', '"password": "OldSecret42", "valid-lifetime"'));

	let rep = pairing.report(one.env);

	equal(index(rep.problems[0]?.detail ?? '', 'OldSecret42'), -1);
});

test('start_objection rejects a disabled stopped dhcp4 with a blocked file', () => {
	let nodes = two_nodes(), one = nodes[0];

	one.up = false;
	one.env.daemon = item => ({ installed: item == 'dhcp4', enabled: false, running: false, died: false });
	edit(one, '{ "Dhcp4": { <?include "/etc/other.json"?> } }');

	let against = pairing.start_objection(one.env, one.memory);

	equal([ against?.item, against?.code ], [ 'dhcp4', 'include' ]);
});

test('power loss after restore during rollback does not overwrite partner and stuck starting rolls back', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	send(one, two, 200);
	// Simulate trial already in restoring phase with file already restored to 100
	two.memory.trial = {
		name: 'dhcp4', version: one.memory.state.items.dhcp4.version, author: 'one',
		backup: '', written: 'stale-rev', former: two.memory.known.dhcp4,
		errors: [], silent: false, dead: false, settled: true, contact: false, lost: null,
		restoring: true
	};
	two.memory.refused.dhcp4 = { version: one.memory.state.items.dhcp4.version, state: 'refused', code: 'does-not-run', detail: '' };
	step(two);
	carry(two, one);
	step(one);
	equal(lease_of(one), 200);

	// Settled node stuck in starting for 60s rolls back to former version
	let nodes2 = joined(), a = nodes2[0], b = nodes2[1];

	send(a, b, 200);
	let orig_read = b.read;
	b.read = () => { orig_read(); b.local = 'syncing'; };
	step(b);
	equal([ lease_of(b), b.memory.words.dhcp4.code ], [ 100, 'does-not-run' ]);
});

test('new socket failure after kea-pair restart is not treated as old', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.memory = pairing.load_memory(one.ctx);
	one.deaf = 'failed';
	one.errors = [ 'failed to open socket on br-lan' ];
	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	equal(one.memory.words.dhcp4.old, false);

	let before = two.reloads;
	carry(one, two);
	step(two);
	equal(two.reloads, before);
});

test('held_back holds on unreachable daemon and flags invalid file with unapplied-invalid', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let dhcp6 = lease => jsonc.stringify({ Dhcp6: { 'valid-lifetime': lease } });

	for (let n in nodes) {
		n.installed = n.running = [ 'dhcp6' ];
		n.services = { ...n.services, dhcp6: true };
		fs.writefile(config.path(n.ctx, 'dhcp6'), dhcp6(1));
	}

	rounds(one, two, 3);
	// Make dhcp6 unreachable with an unapplied edit on two
	let orig_status = two.env.status;
	two.env.status = item => item == 'dhcp6' ? { reachable: false, reason: 'no-control-socket' } : orig_status(item);
	fs.writefile(config.path(two.ctx, 'dhcp6'), dhcp6(99));
	send(one, two, 200);
	let before = two.reloads;
	step(two);
	equal([ two.reloads, two.memory.words.dhcp4.code ], [ before, 'unapplied' ]);

	// Syntax error in dhcp6 gives unapplied-invalid
	fs.writefile(config.path(two.ctx, 'dhcp6'), '{ bad');
	step(two);
	equal(two.memory.words.dhcp4.code, 'unapplied-invalid');
});

test('copied file with interfaces down does not impersonate partner in state.nodes', () => {
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 100));
	apply(one);
	edit(two, kea_file(one, 100));
	two.env.own = () => ({ name: 'one', addresses: [] });
	pairing.request(one.ctx, 'start');
	step(one);
	carry(one, two);
	step(two);
	equal(two.memory.state.nodes.one.label, 'node1');
});

// ---- what a guard must not stand in the way of ----

function with_ha(node, change) {
	let status = node.env.status;

	node.env.status = item => {
		let found = status(item);

		if (item == 'dhcp4')
			change(found, found.ha[0]);

		return found;
	};
}

test('the user is asked before a reload that leaves the clients alone, and only then', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// procd leaves a server alone whose file is the one it was started with.
	equal(pairing.apply_objection(one.env, 'reload'), null);
	two.up = false;
	equal(pairing.apply_objection(one.env, 'reload'), null);
	equal(pairing.apply_objection(one.env, 'restart'), 'partner-away');
	two.up = true;
	edit(one, kea_file(one, 200));
	equal(pairing.apply_objection(one.env), null);
	two.up = false;
	equal(pairing.apply_objection(one.env), 'partner-away');
	two.up = true;
	apply(one);
	rounds(one, two, 2);

	// A remark says nothing to Kea, and procd starts it again all the same.
	edit(one, '// a remark\n' + fs.readfile(one.file));
	now += 10;
	rounds(one, two, 2);
	equal([ verdict(one).level, pairing.apply_objection(one.env) ], [ 'ok', null ]);
	two.up = false;
	equal(pairing.apply_objection(one.env), 'partner-away');
	two.up = true;
	one.local = 'in-maintenance';
	equal(pairing.apply_objection(one.env), 'maintenance');
	one.local = null;
	one.mute = true;
	equal(pairing.apply_objection(one.env), 'no-status');
	one.mute = false;

	// Nodes that are no pair have nobody to wait for
	pairing.request(one.ctx, 'stop');
	rounds(one, two, 2);
	two.up = false;
	equal(pairing.apply_objection(one.env), null);
});

test('another way to prove who they are gets to the partner, should the servers refuse each other', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let file = node => {
		let parsed = json(kea_file(node, 100));

		for (let peer in parsed.Dhcp4['hooks-libraries'][0].parameters['high-availability'][0].peers) {
			peer['basic-auth-user'] = 'ha';
			peer['basic-auth-password'] = 'another';
		}

		return jsonc.stringify(parsed);
	};
	let knows = node => index(node.seen, '"another"') >= 0;

	for (let node in nodes)
		with_ha(node, (found, relation) => {
			if (knows(node) != knows(node.other)) {
				relation.local.state = 'partner-down';
				relation.remote = { in_touch: false, interrupted: true, state: 'unavailable' };
			}
		});

	edit(one, file(one));
	apply(one);
	rounds(one, two, 3);
	equal([ knows(two), verdict(one).level ], [ true, 'ok' ]);
});

test('nodes of which one is a passive backup take each other\'s edits', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	for (let node in nodes)
		with_ha(node, (found, relation) => {
			relation.mode = 'passive-backup';
			relation.local.state = node.id == 1 ? 'passive-backup' : 'backup';
			relation.remote.state = node.id == 1 ? 'backup' : 'passive-backup';
		});

	send(one, two, 222);
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(one).level ], [ 222, 'ok' ]);
	edit(two, kea_file(two, 223));
	apply(two);
	rounds(two, one, 3);
	equal([ lease_of(one), verdict(one).level ], [ 223, 'ok' ]);
});

test('maintenance somebody has started is no fault of the pair', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.local = 'in-maintenance';
	two.local = 'partner-in-maintenance';
	with_ha(one, found => { found.serving = false; });
	rounds(one, two, 2);
	now += pair.GRACE + 1;
	rounds(one, two, 2);
	equal([ verdict(two).level, codes(verdict(two)) ], [ 'ok', [] ]);
});

test('a daemon without a control socket is not waited for', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	with_ha(two, found => {
		found.reachable = false;
		found.reason = 'no-control-socket';
	});
	send(one, two, 302);
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(one).level ], [ 302, 'ok' ]);
});

test('a version is not to blame when the partner goes away while it starts', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let reload = two.env.reload;

	send(one, two, 501);
	two.env.reload = () => {
		reload();
		two.starting = true;
		one.up = false;
	};
	// The service of the partner goes on, and says that its server is gone.
	two.passes = () => {
		if (now % 10 == 0) {
			step(one);
			carry(one, two);
		}
	};
	step(two);
	two.passes = null;
	equal([ lease_of(two), two.memory.words.dhcp4.state ], [ 501, 'starting' ]);
	one.up = true;
	two.starting = false;
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 501, 'ok' ]);
});

test('a socket that was lost after a version ran does not keep it from the partner', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	two.up = two.link = false;
	edit(one, kea_file(one, 601));
	apply(one);
	step(one);
	equal(one.memory.words.dhcp4.state, 'runs');
	one.deaf = 'failed';
	step(one);
	one.memory = pairing.load_memory(one.ctx);
	step(one);
	equal([ one.memory.words.dhcp4.code, one.memory.words.dhcp4.old ], [ 'sockets', true ]);
	two.up = two.link = true;
	carry(one, two);
	step(two);
	equal(lease_of(two), 601);
});

test('a node goes by the name its addresses told while the interfaces come up', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(two, kea_file(one, 100));
	two.memory = pairing.load_memory(two.ctx);
	two.env.own = () => ({ name: 'one', addresses: [] });
	step(two);
	equal([ two.memory.state.nodes.one.label, two.memory.state.nodes.two.label ], [ 'node1', 'node2' ]);
	equal(pairing.report(two.env).me, 'two');
});

test('the memory of the release before serves on', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let file = pairing.memory_file(two.ctx);
	let memory = json(fs.readfile(file));

	delete memory.known.dhcp4.sig;
	delete memory.me;
	delete memory.uncertain;
	delete memory.state.ack;
	fs.writefile(file, sprintf('%J', memory));
	two.memory = pairing.load_memory(two.ctx);
	rounds(one, two, 2);
	edit(two, kea_file(two, 701));
	apply(two);
	rounds(two, one, 3);
	equal([ lease_of(one), verdict(one).level, verdict(one).lost ], [ 701, 'ok', [] ]);
});

test('a hold that 0.17.0 left behind is ended', () => {
	let two = joined()[1];
	let mark = fs.dirname(two.ctx.lock_file) + '/pair-held';

	config.mkdir_p(fs.dirname(mark), 0o700);
	fs.writefile(mark, '');
	two.orders = [];
	ok(pairing.release(two.env));
	equal(two.orders, [ { command: 'dhcp-enable' } ]);
	ok(!fs.access(mark));
});

test('a reload from elsewhere in the second of the save is settled by Kea itself', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let file = lease => {
		let parsed = json(kea_file(one, lease));

		parsed.Dhcp4['control-socket'] = { 'socket-type': 'unix', 'socket-name': 'kea4-ctrl-socket' };
		parsed.Dhcp4.subnet4 = [ { id: 1, subnet: '10.0.0.0/24', pools: [ { pool: '10.0.0.10 - 10.0.0.20' } ],
			reservations: [ { 'hw-address': '00:0C:29:AA:BB:CC', 'ip-address': '10.0.0.5' } ] } ];

		return jsonc.stringify(parsed);
	};
	let command = one.env.command;

	// As Kea 3.0.4 returns it
	one.env.command = (item, order) => {
		let reply = command(item, order);

		if (order.command == 'config-get') {
			let live = reply.arguments.Dhcp4;

			live['control-sockets'] = [ live['control-socket'] ];
			delete live['control-socket'];
			live['renew-timer'] = 900;
			live.subnet4[0].pools[0] = { pool: '10.0.0.10-10.0.0.20', 'option-data': [] };
			live.subnet4[0].reservations[0]['hw-address'] = '00:0c:29:aa:bb:cc';
		}

		return reply;
	};

	edit(one, file(150));
	apply(one);
	rounds(one, two, 2);
	now += 100;

	// The reload came, and nobody noted for which file
	edit(one, file(160));
	one.read();
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(one).level ], [ 160, 'ok' ]);
	now += 100;

	// It came in that second as well, but before the file was there. Kea is
	// told once more, and so the partner never has what this node does not.
	edit(one, file(170));
	one.loaded = now;
	one.seen = file(165);
	rounds(one, two, 2);
	equal([ one.seen == fs.readfile(one.file), lease_of(two) ], [ true, 170 ]);
});

test('the last word of a node gets through although the transport was busy, and is given up in time', () => {
	for (let failures in [ 3, 1000 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let begin = now, tries = 0;

		two.env.push = () => {
			if (tries++ < failures)
				return false;

			carry(two, one);
			return true;
		};
		pairing.leave(two.env, two.memory);
		step(one);
		equal('two:left' in map(verdict(one).problems, problem => `${problem.node}:${problem.code}`), failures == 3);
		ok(now - begin <= 12, `tried for ${now - begin} seconds`);
	}
});

test('the last word is said again when a file of the partner took its place', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let tries = 0;

	two.env.push = () => {
		// Written after the last word was, and before the session, which ends well
		if (tries++ == 0) {
			let state = pair.decode(one.env.sections()).state;

			state.retry = now;
			fs.writefile(pairing.shared_file(one.ctx), pair.encode(state));
			carry(one, two);
			return true;
		}

		carry(two, one);
		return true;
	};
	pairing.leave(two.env, two.memory);
	step(one);
	equal([ tries, 'two:left' in map(verdict(one).problems, problem => `${problem.node}:${problem.code}`) ], [ 3, true ]);
});

test('the last word is said again when the partner kept its own file', () => {
	for (let refusals in [ 0, 1, 2 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let tries = 0;

		// owsync keeps the later of two files. The partner has changed its own since the
		// session listed it, and does not take the one it asked for. Nothing says so here.
		two.env.push = () => {
			let mine = pairing.shared_file(two.ctx), other = pairing.shared_file(one.ctx);

			if (tries++ < refusals) {
				let state = pair.decode(one.env.sections()).state;
				let asked = fs.stat(mine).mtime < fs.stat(other).mtime;

				state.retry = now;
				fs.writefile(other, pair.encode(state));
				// It was to come here then, and is not sent. This side knows of that.
				return !asked;
			}

			if (fs.stat(mine).mtime < fs.stat(other).mtime)
				carry(one, two);
			else
				carry(two, one);

			return true;
		};
		pairing.leave(two.env, two.memory);
		step(one);
		equal([ tries, 'two:left' in map(verdict(one).problems, problem => `${problem.node}:${problem.code}`) ],
			[ [ 2, 4, 5 ][refusals], true ]);
	}
});

// ---- the eleventh review ----

// Both nodes serve DHCPv6 as well, with a server and a file of their own.
function kea_file6(node, lease, port) {
	return jsonc.stringify({
		Dhcp6: {
			'interfaces-config': { interfaces: [ 'br-lan/fd00::' + node.id ] },
			'hooks-libraries': [ { library: HA, parameters: { 'high-availability': [ {
				'this-server-name': 'six-' + node.name,
				mode: 'hot-standby',
				peers: [
					{ name: 'six-one', url: `http://10.0.0.1:${port ?? 8002}/`, role: 'primary' },
					{ name: 'six-two', url: `http://10.0.0.2:${port ?? 8002}/`, role: 'standby' }
				]
			} ] } } ],
			'valid-lifetime': lease
		}
	});
}

function lease6_of(node) {
	return json(fs.readfile(node.six.file)).Dhcp6['valid-lifetime'];
}

function edit6(node, content) {
	now++;
	fs.writefile(node.six.file + '.t', content);
	fs.rename(node.six.file + '.t', node.six.file);
	system(`touch -d @${now + node.clock} ${node.six.file}`);
}

function with_dhcp6(node) {
	let env = node.env;
	let six = node.six = { file: config.path(node.ctx, 'dhcp6'), up: false, starts: 0 };
	let four = { daemon: env.daemon, status: env.status, command: env.command, hash: env.hash, asked: env.asked, reload: env.reload,
		own: env.own };
	let port = seen => match(seen ?? '', /:(80[0-9]+)\//)?.[1];
	let talks = () => six.up && node.other.six.up && node.link && port(six.seen) == port(node.other.six.seen);

	env.own = () => {
		let own = four.own();

		return { ...own, addresses: [ ...own.addresses, { device: 'br-lan', address: 'fd00::' + node.id, prefix: 64 } ] };
	};
	env.daemon = item => item != 'dhcp6' ? four.daemon(item) :
		{ installed: true, enabled: node.services.dhcp6, running: six.up, died: six.died == true, pid: six.pid, started: six.started };
	env.hash = item => item == 'dhcp6' ? six.seen : four.hash(item);
	env.asked = item => item == 'dhcp6' ? (six.asked ? { ...six.asked, ago: now - six.asked.at } : null) : four.asked(item);
	env.command = (item, command) => {
		if (item != 'dhcp6')
			return four.command(item, command);

		if (command.command == 'config-get')
			return { result: 0, arguments: json(six.seen) };

		if (command.command == 'config-reload') {
			six.loaded = now;
			six.read_at = node.clock;
			six.seen = fs.readfile(six.file);
		}

		return { result: 0 };
	};
	env.status = item => item != 'dhcp6' ? four.status(item) : {
		reachable: six.up, reason: six.up ? null : 'connect-failed', serving: true,
		reload: now - six.loaded + node.clock - six.read_at, uptime: now - six.started + node.clock - six.started_by, pid: six.pid,
		sockets: { status: 'ready', errors: [] },
		ha: [ { mode: 'hot-standby', local: { state: talks() ? 'hot-standby' : 'partner-down' },
			remote: { in_touch: talks(), interrupted: !talks(), state: talks() ? 'hot-standby' : 'unavailable' } } ]
	};
	env.reload = () => {
		four.reload();
		six.asked = { at: now, sig: config.revision(six.file) };

		if (!node.services.dhcp6) {
			six.up = false;
		}
		else if (!six.up || six.seen != fs.readfile(six.file)) {
			six.up = true;
			six.starts++;
			six.pid = ++count;
			six.started = six.loaded = now;
			six.started_by = six.read_at = node.clock;
			six.seen = fs.readfile(six.file);
		}
	};
}

function joined6() {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	for (let node in nodes)
		with_dhcp6(node);

	for (let node in nodes) {
		node.services = { ...node.services, dhcp6: true };
		edit6(node, kea_file6(node, 1000));
		apply(node);
	}

	rounds(one, two, 4);
	equal([ verdict(one).level, verdict(two).level ], [ 'ok', 'ok' ]);

	return nodes;
}

// Kea is started in the second in which its file was written, so only the note of the
// reload tells that it has read it, and the next reload takes the place of that note.
test('what a reload proved is known after the next one, also of a file that was not looked at', () => {
	for (let what in [ 'a version of the partner waits', 'a version of the partner comes in the same look' ]) {
		let nodes = joined6(), one = nodes[0], two = nodes[1];
		let waits = what == 'a version of the partner waits';

		if (waits) {
			// Saved there and not applied, and later than what follows here
			two.clock = 900;
			edit6(two, kea_file6(two, 1100));
			rounds(one, two, 2);
			equal([ one.memory.words.dhcp6.state, one.memory.words.dhcp6.code ], [ 'waits', 'author' ], what);
			now += 60;
			edit6(one, kea_file6(one, 1200));
			apply(one);
			step(one);
			now += 60;
			edit(one, kea_file(one, 300));
			apply(one);
			rounds(one, two, 2);
			now += 60;
			edit(two, kea_file(two, 310));
			now += 5;
			two.start();
		}
		else {
			edit(two, kea_file(two, 310));
			apply(two);
			step(two);
			carry(two, one);
			edit6(one, kea_file6(one, 1200));
			apply(one);
		}

		rounds(one, two, 4);
		equal([ one.memory.words.dhcp4.state, lease_of(one), lease6_of(one) ], [ 'runs', 310, 1200 ], what);

		if (!waits)
			equal([ one.memory.words.dhcp6.state, lease6_of(two), verdict(one).level ], [ 'runs', 1200, 'ok' ], what);
	}
});

test('an edit that makes no difference to Kea is applied like any other', () => {
	// Kea gives the same hash with another order of the reservations, or with
	// a default written out.
	for (let how in [ 'page', 'elsewhere', 'elsewhere, no restart' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		one.digest = two.digest = seen => sprintf('%J', { ...json(seen).Dhcp4, 'match-client-id': null });
		one.memory = pairing.load_memory(one.ctx);
		two.memory = pairing.load_memory(two.ctx);
		rounds(one, two, 2);

		let parsed = json(kea_file(one, 100));

		parsed.Dhcp4['match-client-id'] = true;
		edit(one, jsonc.stringify(parsed));
		rounds(one, two, 1);
		equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ], how);
		now += 5;

		if (how == 'page')
			apply(one);
		else if (how == 'elsewhere')
			one.start();
		else
			one.read();

		now += 5;
		rounds(one, two, 3);

		if (how != 'elsewhere, no restart')
			equal([ json(fs.readfile(two.file)).Dhcp4['match-client-id'], verdict(one).level, verdict(two).level ],
				[ true, 'ok', 'ok' ], how);

		// What nobody can see is settled by the button the pages name.
		apply(one);
		now += 10;
		rounds(one, two, 3);
		equal([ json(fs.readfile(two.file)).Dhcp4['match-client-id'], verdict(two).level ], [ true, 'ok' ], how);
	}
});

test('what Kea had with a file is remembered over a restart of the service', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	rounds(one, two, 1);
	one.memory = pairing.load_memory(one.ctx);
	// The clock was set back since: the time tells nothing.
	one.clock = -5000;
	one.asked = null;
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands ], [ 'runs', false ]);
});

test('a clock that is set back while a version is tried is no fault of the version', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let reload = two.env.reload;

	send(one, two, 200);
	two.env.reload = () => {
		reload();
		two.clock = -3600;
	};
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.state, two.memory.trial ], [ 200, 'runs', null ]);
	ok(!('config-reload' in two.commands), 'the new process proves it');
	rounds(one, two, 2);
	equal(verdict(one).level, 'ok');

	// A time in the future proves nothing about a file of now.
	one.clock = -3600;
	edit(one, kea_file(one, 300));
	one.memory = pairing.load_memory(one.ctx);
	one.hashes = false;
	step(one);
	equal(one.memory.words.dhcp4.state, 'written');
});

test('a server that nobody can ask counts as running with its file only when it was started since', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;
	let read = one.read;

	one.env.status = item => item == 'dhcp4' ? { reachable: false, reason: 'no-control-socket' } : status(item);
	now += 100;
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, verdict(two).level ], [ 'runs', 'ok' ]);

	edit(one, kea_file(one, 200));
	now += 100;
	rounds(one, two, 2);
	equal([ lease_of(two), codes(verdict(two)) ], [ 100, [ 'one:dhcp4:not-applied:wait' ] ]);

	// The same after a restart of the service, which has no memory of that
	one.memory = pairing.load_memory(one.ctx);
	rounds(one, two, 2);
	equal(lease_of(two), 100);

	apply(one);
	rounds(one, two, 2);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);

	edit(one, kea_file(one, 300));
	now += 10;
	one.start();
	rounds(one, two, 2);
	equal(lease_of(two), 300, 'also when it was started from elsewhere');

	// Started in the second after the save, by nobody knows whom: that may
	// have been before it.
	for (let seconds in [ 1, 3 ]) {
		one.asked = null;
		edit(one, kea_file(one, 400 + seconds));
		now += seconds;
		one.start();
		rounds(one, two, 2);
		equal(lease_of(two), seconds > 1 ? 400 + seconds : 300, `${seconds} seconds after the save`);
	}

	// A remark is no other file to Kea, and the process has not changed.
	now += 60;
	save(one, '// a remark\n' + fs.readfile(one.file));
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, verdict(two).level ], [ 'runs', 'ok' ]);

	// The process that was seen with another file does not have this one,
	// whatever a clock says that was wrong for a while.
	one.clock = -500;
	save(one, kea_file(one, 500));
	one.clock = 0;
	now += 5;
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 403 ]);
});

test('a version with which a server waits for its partner for ever is not kept', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = two.env.status;

	two.env.status = item => {
		let found = status(item);

		if (item == 'dhcp4' && index(two.seen, '501') > 0) {
			found.ha[0].local.state = 'waiting';
			found.ha[0].remote = { in_touch: false, interrupted: true, state: 'unavailable' };
		}

		return found;
	};
	send(one, two, 501);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.state, two.memory.words.dhcp4.code ], [ 100, 'refused', 'no-contact' ]);

	// A node that is away altogether is no reason to go back.
	send(one, two, 1501);
	two.env.push = () => false;
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.state ], [ 1501, 'starting' ]);
});

test('a DHCPv6 server that is switched off on one node goes on the other as well', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let pid = two.pid;

	// Also when it has read its file since it was started, so that a reload
	// would start it again
	now += 5;
	two.six.loaded = now;
	one.services = { ...one.services, dhcp6: false };
	one.env.services_time = () => now;
	apply(one);
	rounds(one, two, 4);
	equal([ two.services.dhcp6, two.six.up, two.pid == pid ], [ false, false, true ]);
	equal([ verdict(one).level, verdict(two).level ], [ 'ok', 'ok' ]);

	// And on again
	one.services = { ...one.services, dhcp6: true };
	apply(one);
	rounds(one, two, 4);
	equal([ two.services.dhcp6, two.six.up, verdict(two).level ], [ true, true, 'ok' ]);
});

test('other ports for both servers get to the partner', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200, { port: 8011 }));
	edit6(one, kea_file6(one, 2000, 8012));
	apply(one);
	rounds(one, two, 6);
	equal([ lease_of(two), lease6_of(two) ], [ 200, 2000 ]);
	equal([ verdict(one).level, verdict(two).level ], [ 'ok', 'ok' ]);
});

test('a version for one server leaves the other alone', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let starts = two.six.starts;

	// The partner of the DHCPv6 server is gone, and does not matter for DHCPv4.
	one.six.up = false;
	send(one, two, 200);
	one.six.up = false;
	step(two);
	equal([ lease_of(two), two.six.starts ], [ 200, starts ]);

	// With another file for DHCPv6 that was read without a restart, be it for
	// a remark, procd would start that server again, and nobody stood in for it.
	now += 10;
	fs.writefile(two.six.file, '// a remark\n' + fs.readfile(two.six.file));
	system(`touch -d @${now} ${two.six.file}`);
	now += 5;
	two.six.seen = fs.readfile(two.six.file);
	two.six.loaded = now;
	send(one, two, 300);
	one.six.up = false;
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 200, 'partner-away' ]);
});

test('the DHCP servers are not held longer than was said, whatever happens', () => {
	for (let kind in [ 'late', 'author', 'gone' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let begin = now;

		if (kind != 'late') {
			edit(one, kea_file(one, 200));
			apply(one);
			one.starting = kind == 'author';
			one.up = kind != 'gone';
			step(one);

			if (kind == 'gone') {
				now += 40;
				step(one);
			}

			begin = now;
		}

		two.memory = pairing.load_memory(two.ctx);
		two.orders = [];

		let released = 0;
		let command = two.env.command;

		two.env.command = (item, order) => {
			if (order.command == 'dhcp-disable')
				ok(now + order.arguments['max-period'] <= begin + 31, `${kind}: held for ${order.arguments['max-period']} after ${now - begin}`);

			if (order.command == 'dhcp-enable')
				released ||= now;

			return command(item, order);
		};
		two.env.push = limit => {
			ok(limit > 0 && limit <= max(1, begin + 31 - now) * 1000, `${kind}: a session of ${limit} ms after ${now - begin}`);
			now += int(limit / 1000);

			if (kind == 'late' && now - begin < 24)
				return false;

			if (kind != 'late') {
				step(one);
				carry(one, two);
			}

			return true;
		};
		pairing.return_to_pair(two.env, two.memory);
		ok(released - begin <= 32, `${kind}: let go after ${released - begin} seconds`);

		// A partner that says its server does not run cannot be waited for.
		if (kind == 'gone')
			ok(released - begin <= 16, `let go after ${released - begin} seconds`);
	}
});

test('a hold of 0.17.0 is ended once for each server', () => {
	let nodes = joined6(), two = nodes[1];
	let mark = fs.dirname(two.ctx.lock_file) + '/pair-held';
	let enabled = [], failing = true;

	two.env.command = (item, order) => {
		push(enabled, item);

		return item == 'dhcp4' && failing ? { error: 'connect-failed' } : { result: 0 };
	};
	fs.writefile(mark, '');
	equal(pairing.release(two.env), false);
	equal(pairing.release(two.env), false);
	failing = false;
	equal([ pairing.release(two.env), fs.access(mark) ?? false, enabled ], [ true, false, [ 'dhcp4', 'dhcp6', 'dhcp4', 'dhcp4' ] ]);

	// One without a control socket cannot be held, nor let go.
	let status = two.env.status;

	two.env.status = item => item == 'dhcp4' ? { reachable: false, reason: 'no-control-socket' } : status(item);
	fs.writefile(mark, '');
	enabled = [];
	equal([ pairing.release(two.env), fs.access(mark) ?? false, enabled ], [ true, false, [ 'dhcp6' ] ]);
});

test('a rollback that fails does not make a node forget what it said of the rest', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let reload = two.env.reload, first = true;

	two.crashes = 200;
	send(one, two, 200);
	two.env.reload = () => {
		if (!first)
			return { result: false };

		first = false;
		reload();
	};
	step(two);
	equal([ two.memory.words.dhcp4.code, two.memory.words.dhcp6?.state, two.memory.words.services?.state ],
		[ 'rollback-failed', 'runs', 'runs' ]);
	carry(two, one);
	step(one);
	equal(codes(verdict(one)), [ 'two:dhcp4:rollback-failed:bad' ]);
});

test('the name of a server is read again when its file was changed in place', () => {
	let one = two_nodes()[0];
	let stamp = now;

	for (let name in [ 'one', 'two', 'one' ]) {
		fs.writefile(one.file, kea_file(one, 100, { name }));
		system(`touch -d @${stamp} ${one.file}`);
		equal(pairing.server_name(one.ctx), name);
	}
});

test('a node without a name of its own neither takes that of another one nor keeps silent', () => {
	for (let label in [ 'node2', 'OpenWrt' ]) {
		let nodes = two_nodes(), one = nodes[0], two = nodes[1];

		one.env.label = () => label == 'OpenWrt' ? label : 'node1';
		two.env.label = () => label;
		edit(one, kea_file(one, 100));
		apply(one);
		pairing.request(one.ctx, 'start');
		step(one);
		carry(one, two);

		// A copy of the partner's file, on a node with addresses that are in
		// none of the peers
		edit(two, kea_file(one, 100));
		two.env.own = () => ({ name: 'one', addresses: [ { device: 'br-lan', address: '10.9.9.9', prefix: 24 } ] });
		step(two);
		equal([ two.memory.state.nodes.one.label, keys(two.memory.state.nodes) ], [ one.env.label(), [ 'one' ] ], label);

		let found = verdict(two);

		equal([ found.me, found.level, found.problems[0].code, found.problems[0].detail ], [ '', 'wait', 'unknown-name', 'one' ], label);
		now += 200;
		step(two);
		equal(verdict(two).level, 'bad', label);

		// What the user asks for is done all the same.
		pairing.request(two.ctx, 'stop');
		step(two);
		equal([ two.memory.state.enabled, length(pairing.requested(two.ctx)) ], [ false, 0 ], label);
		carry(two, one);
		step(one);
		equal(one.memory.state.enabled, false, label);
	}
});

test('a node whose addresses are in no peer URL keeps its name when the host gets another one', () => {
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];
	let file = (node, lease) => replace(kea_file(node, lease), 'http://10.0.0.', 'http://10.5.5.');

	for (let node in nodes) {
		edit(node, file(node, 100));
		apply(node);
	}

	pairing.request(one.ctx, 'start');
	rounds(one, two, 3);
	equal([ verdict(one).me, verdict(two).me, verdict(two).level ], [ 'one', 'two', 'ok' ]);
	one.env.label = () => 'attic';
	two.env.label = () => 'cellar';
	rounds(one, two, 2);
	equal([ verdict(one).me, verdict(two).me, verdict(two).level ], [ 'one', 'two', 'ok' ]);
	equal(map(verdict(one).nodes, node => node.label), [ 'attic', 'cellar' ]);
});

// As when the servers meet over a tunnel, whose addresses are not looked at
test('a node whose addresses are in no peer URL is still told from its partner', () => {
	let file = (node, lease) => replace(kea_file(node, lease), 'http://10.0.0.', 'http://10.5.5.');
	let far_nodes = () => {
		let nodes = two_nodes(), one = nodes[0], two = nodes[1];

		for (let node in nodes) {
			node.env.label = () => 'OpenWrt';
			edit(node, file(node, 100));
			apply(node);
		}

		pairing.request(one.ctx, 'start');
		rounds(one, two, 3);
		equal([ one.memory.me, two.memory.me, verdict(two).level ], [ '', '', 'ok' ]);

		return nodes;
	};

	// It knows by which name it spoke, whatever the hosts are called.
	let nodes = far_nodes(), one = nodes[0], two = nodes[1];
	let seq = two.memory.state.nodes.one.seq;

	edit(two, file(one, 100));
	step(two);
	equal([ two.memory.spoke, two.memory.state.nodes.one.seq, verdict(two).problems[0].code ], [ 'two', seq, 'unknown-name' ]);

	// Without that memory, a host name of two nodes tells nothing.
	nodes = far_nodes();
	one = nodes[0];
	two = nodes[1];
	one.env.label = two.env.label = () => 'gateway';
	rounds(one, two, 2);
	edit(two, file(one, 100));
	fs.unlink(pairing.memory_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	step(two);
	equal([ two.memory.spoke, verdict(two).problems[0].code ], [ '', 'unknown-name' ]);

	// A router put in the place of another one has the right name and cannot
	// prove it. As the hint says, an address in the URL settles that.
	nodes = far_nodes();
	one = nodes[0];
	two = nodes[1];
	fs.unlink(pairing.memory_file(two.ctx));
	two.memory = pairing.load_memory(two.ctx);
	rounds(one, two, 2);
	equal([ verdict(two).problems[0].code, verdict(two).problems[0].detail ], [ 'unknown-name', 'two' ]);

	for (let node in nodes) {
		edit(node, kea_file(node, 100));
		apply(node);
	}

	rounds(one, two, 3);
	equal([ two.memory.spoke, verdict(one).level, verdict(two).level ], [ 'two', 'ok', 'ok' ]);

	// What it said of itself before is not taken for a word of the partner.
	nodes = far_nodes();
	one = nodes[0];
	two = nodes[1];
	two.died = true;
	two.up = false;
	now += 60;
	step(two);
	now += 60;
	step(two);
	equal(two.memory.words.dhcp4.code, 'not-running');
	two.up = true;
	two.died = false;

	let status = two.env.status;

	two.env.status = item => {
		let found = status(item);

		if (index(two.seen, '501') > 0) {
			found.ha[0].local.state = 'waiting';
			found.ha[0].remote = { in_touch: false, interrupted: true, state: 'unavailable' };
		}

		return found;
	};
	edit(one, file(one, 501));
	apply(one);
	step(one);
	carry(one, two);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 100, 'no-contact' ]);

	// Nor when the service was ended in the middle of it and started again
	let pause = two.env.sleep;

	edit(one, file(one, 1501));
	apply(one);
	step(one);
	carry(one, two);
	two.memory.state.nodes.two.items.dhcp4 = { version: 'x', state: 'failed', code: 'not-running' };
	two.env.sleep = () => die('killed');

	try {
		step(two);
	}
	catch (e) {
	}

	two.env.sleep = pause;
	two.memory = pairing.load_memory(two.ctx);
	equal([ lease_of(two), two.memory.trial?.name ], [ 1501, 'dhcp4' ]);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 100, 'no-contact' ]);

	// And the note of 0.17.0 serves in an update.
	nodes = far_nodes();
	one = nodes[0];
	two = nodes[1];
	edit(one, file(one, 200));
	apply(one);
	rounds(one, two, 3);

	for (let node in nodes) {
		system(`touch -d @${now} ${node.file}`);
		node.loaded = node.started = now;
		node.asked = { at: now, sig: replace(config.revision(node.file), /:[0-9a-f]+$/, '') };
		node.memory = pairing.load_memory(node.ctx);
		node.memory.loaded = {};
		node.memory.known.dhcp4.sig = null;
	}

	now += 100;
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);
});

test('two nodes with the host name every router comes with keep their names', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.env.label = two.env.label = () => 'OpenWrt';
	rounds(one, two, 2);

	// After an update, while the interfaces come up
	for (let node in nodes) {
		node.memory = pairing.load_memory(node.ctx);
		node.env.own = () => ({ name: node.name, addresses: [] });
	}

	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	equal([ one.memory.spoke, one.memory.words.dhcp4.state ], [ 'one', 'runs' ]);
	step(two);
	equal(two.memory.spoke, 'two');
});

test('the note of 0.17.0 on a reload, without the contents of the file, proves nothing', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let old = () => replace(config.revision(one.file), /:[0-9a-f]+$/, '');

	one.loaded = now;
	system(`touch -d @${now} ${one.file}`);
	one.asked = { at: now, sig: old() };

	// Changed in place, with the same size and time, and the service updated
	fs.writefile(one.file, replace(fs.readfile(one.file), ': 100', ': 900'));
	system(`touch -d @${now} ${one.file}`);
	equal(old(), one.asked.sig);
	one.memory = pairing.load_memory(one.ctx);
	one.commands = [];
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ]);
	equal('config-reload' in one.commands, false);
});

test('Kea reads the version of the pair once more after an update with the note of 0.17.0', () => {
	// The one that took the version first, the one that made it first, or both
	// at the same time, also when both say already that it is not applied, as
	// with 0.17.2. The file may have been given other rights since, or its
	// contents and its name in two different seconds.
	for (let i = 0; i < 8; i++) {
		let order = [ [ 1, 0 ], [ 0, 1 ], [], null ][i % 4];
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let update = node => {
			node.memory = pairing.load_memory(node.ctx);
			node.memory.loaded = {};
			node.commands = [];
		};

		send(one, two, 200);
		rounds(one, two, 3);

		// This one has the time of the system, not that of the simulation.
		if (i >= 4) {
			system(`touch -d @${fs.stat(two.file).ctime - 5} ${two.file}`);
			ok(fs.stat(two.file).ctime > fs.stat(two.file).mtime);
		}

		for (let node in nodes) {
			node.loaded = node.started = fs.stat(node.file).mtime;
			node.asked = { at: node.loaded, sig: replace(config.revision(node.file), /:[0-9a-f]+$/, '') };
		}

		now += 100;

		if (!length(order)) {
			update(one);
			update(two);

			if (!order) {
				let notes = map(nodes, node => node.asked);

				// Nor is anything done by a note on another file
				for (let node in nodes)
					node.asked = { ...node.asked, sig: replace(node.asked.sig, /[0-9]+$/, '1') };

				rounds(one, two, 3);

				for (let i, node in nodes) {
					equal([ node.memory.words.dhcp4.state, 'config-reload' in node.commands ], [ 'written', false ]);
					node.asked = notes[i];
				}
			}

			rounds(one, two, 4);
		}

		for (let i in order) {
			let node = nodes[i], other = nodes[1 - i];

			update(node);

			// Not while the other one cannot stand in
			other.up = false;
			step(node);
			equal([ node.memory.words.dhcp4.state, 'config-reload' in node.commands ], [ 'written', false ]);
			other.up = true;
			rounds(one, two, 3);
		}

		for (let node in nodes) {
			equal(filter(node.commands, name => name == 'config-reload'), [ 'config-reload' ], `${node.id} ${order}`);
			equal([ node.memory.words.dhcp4.state, lease_of(node), verdict(node).level ], [ 'runs', 200, 'ok' ]);
		}
	}
});

test('a trial 0.17.0 left behind in an update is finished, but not over an edit made since', () => {
	for (let edited in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let former = two.memory.known.dhcp4;

		send(one, two, 200);

		let env = two.env, reload = env.reload;

		env.reload = () => die('updated');

		try {
			step(two);
		}
		catch (e) {
		}

		env.reload = reload;
		system(`touch -d @${now} ${two.file}`);
		two.memory = pairing.load_memory(two.ctx);
		ok(two.memory.trial, 'noted');

		// As 0.17.0 wrote it
		let trial = two.memory.trial;

		two.memory.known.dhcp4 = trial.next;
		two.memory.trial = { name: trial.name, version: trial.version, author: trial.author, backup: trial.backup,
			written: replace(config.revision(two.file), /:[0-9a-f]+$/, ''), former, errors: [], silent: false, dead: false, contact: true, lost: null };
		two.crashes = 200;

		// In place, with the same size and time
		if (edited) {
			fs.writefile(two.file, replace(fs.readfile(two.file), ': 200', ': 900'));
			system(`touch -d @${now} ${two.file}`);
			two.crashes = 900;
		}

		step(two);

		if (edited)
			equal([ lease_of(two), two.memory.trial ], [ 900, null ]);
		else
			equal([ lease_of(two), two.memory.trial, two.memory.words.dhcp4.code ], [ 100, null, 'does-not-run' ]);
	}
});

test('which sockets were lost before a version is remembered over a restart of the service', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.deaf = 'retrying';
	one.errors = [ 'socket 17: no address on br-guest' ];
	step(one);
	edit(one, kea_file(one, 200));
	apply(one);
	// Another number at each try, and nothing to write for it
	one.errors = [ 'socket 23: no address on br-guest' ];
	step(one);
	equal(one.memory.words.dhcp4.old, true);

	let before = config.revision(pairing.memory_file(one.ctx));

	one.memory = pairing.load_memory(one.ctx);
	step(one);
	equal([ one.memory.words.dhcp4.old, config.revision(pairing.memory_file(one.ctx)) ], [ true, before ]);
	carry(one, two);
	step(two);
	equal(lease_of(two), 200);

	// The same on the node that takes a version
	two.deaf = 'retrying';
	two.errors = [ 'socket 31: no address on br-guest' ];
	step(two);
	edit(one, kea_file(one, 250));
	apply(one);
	step(one);
	carry(one, two);
	two.passes = () => { two.errors = [ `socket ${now % 100}: no address on br-guest` ]; };
	step(two);
	two.passes = null;
	equal([ lease_of(two), two.memory.words.dhcp4.old ], [ 250, true ]);

	// One more is a fault of the version.
	edit(one, kea_file(one, 300));
	apply(one);
	one.errors = [ 'socket 23: no address on br-guest', 'socket 24: no address on br-lan' ];
	step(one);
	one.memory = pairing.load_memory(one.ctx);
	step(one);
	equal(one.memory.words.dhcp4.old, false);
});

test('a server that was told not to answer is a fault two minutes later, not at once', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;

	now += 1000;
	rounds(one, two, 2);
	one.env.status = item => ({ ...status(item), serving: false });
	rounds(one, two, 2);
	equal([ codes(verdict(one)), codes(verdict(two)) ], [ [ 'one:dhcp4:disabled:wait' ], [ 'one:dhcp4:disabled:wait' ] ]);
	now += 130;
	rounds(one, two, 1);
	equal(codes(verdict(two)), [ 'one:dhcp4:disabled:bad' ]);
	one.env.status = status;
	rounds(one, two, 1);
	equal(verdict(two).level, 'ok');
});

test('a version is not taken over the thirty-third replaced edit, and an edit made in a trial is not undone', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	send(one, two, 200);
	edit(two, kea_file(two, 150));
	two.memory.lost = map(split(rtrim(sprintf('%032d', 0)), ''), (zero, i) => ({ item: 'dhcp4', time: 1, at: now + 1000 + i, by: 'one', backup: '' }));
	equal(length(two.memory.lost), 32);
	edit(one, kea_file(one, 250));
	apply(one);
	step(one);
	carry(one, two);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.code ], [ 150, 'conflicts-full' ]);

	pop(two.memory.lost);
	step(two);
	equal(lease_of(two), 250);

	// Kea does not come up, and meanwhile the user has written another file.
	let reload = two.env.reload;

	two.crashes = 300;
	two.memory.lost = [];
	send(one, two, 300);
	two.env.reload = () => {
		reload();
		edit(two, kea_file(two, 350));
	};
	step(two);
	equal([ lease_of(two), two.memory.trial ], [ 350, null ]);
});

test('a change saved right after another one was applied is not applied along', () => {
	// Kea is there again after one second, or after six on a slow router.
	for (let seconds in [ 1, 6 ])
		for (let later in [ 0, 1 ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let title = `${seconds} and ${later} seconds`;

			save(one, kea_file(one, 200));
			one.asked = { at: now, sig: config.revision(one.file) };
			now += seconds;
			one.start();
			now += later;
			save(one, kea_file(one, 300));
			one.commands = [];
			rounds(one, two, 2);
			equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, json(one.seen).Dhcp4['valid-lifetime'], lease_of(two) ],
				[ 'written', false, 200, 100 ], title);
			equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ], title);
			apply(one);
			rounds(one, two, 3);
			equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ], title);
		}

	// The same after a restart with the file as it was
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.asked = { at: now, sig: config.revision(one.file) };
	now += 2;
	one.start();
	save(one, kea_file(one, 200));
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ]);
});

test('a script that changes the file and reloads Kea is followed also right after a change was applied', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	apply(one);
	step(one);
	now += 2;
	save(one, kea_file(one, 300));
	one.start();
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ]);

	// Told to read the files that are as they were, which starts nothing again
	apply(one);
	now += 20;
	save(one, kea_file(one, 400));
	one.start();
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 400, 'ok' ]);
});

test('a reload that finds nothing new for a server is not asked about', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let content = kea_file(one, 200);

	save(one, content);
	one.env.reload();
	rounds(one, two, 3);
	two.up = false;
	equal(pairing.apply_objection(one.env), null, 'once');

	// procd is told again, and leaves the server alone
	now += 30;
	one.env.reload();
	now += 10;
	equal(pairing.apply_objection(one.env), null, 'twice');

	// The same bytes in another file, before the reload and after it
	save(one, content);
	equal(pairing.apply_objection(one.env), null, 'written again');
	one.env.reload();
	now += 10;
	equal(pairing.apply_objection(one.env), null, 'written again and applied');

	one.asked = null;
	equal(pairing.apply_objection(one.env), null, 'without a note, it was seen before');
	one.asked = { at: now - 10, sig: config.revision(one.file) };

	// Before anybody looked, only the note tells that, and not one that is too
	// young: procd may be about to start the server again.
	fs.unlink(pairing.seen_file(one.ctx));
	now -= 1;
	equal(pairing.apply_objection(one.env), 'partner-away', 'too early');
	now += 30;
	one.asked = null;
	equal(pairing.apply_objection(one.env), 'partner-away', 'without a note');
	one.asked = { at: now - 30, sig: replace(config.revision(one.file), /:[0-9a-f]+$/, '') };
	equal(pairing.apply_objection(one.env), 'partner-away', 'with a note of 0.17.0');
	one.asked = { at: now - 30, sig: config.revision(one.file) };
	save(one, '// a remark\n' + content);
	equal(pairing.apply_objection(one.env), 'partner-away', 'another file');
});

test('a clock that is set does not turn a saved file into one Kea has read', () => {
	// The same process, as after a reload over the control socket, or another
	for (let restart in [ false, true ])
		for (let jump in [ -50, 3600 ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let title = `${restart ? 'started' : 'read'}, ${jump}`;

			// Kea reads a file, and before anybody looks the next change is
			// saved, after the clock was set back or before it was set forward.
			one.clock = jump > 0 ? -jump : 0;
			edit(one, kea_file(one, 200));
			one.asked = null;
			now += 5;
			restart ? one.start() : one.read();
			now += 5;
			one.clock = jump > 0 ? one.clock : jump;
			save(one, kea_file(one, 300));
			one.clock = jump > 0 ? 0 : jump;
			now += 60;
			one.commands = [];
			rounds(one, two, 2);
			equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ], title);
			apply(one);
			rounds(one, two, 3);
			equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ], title);

			// Seen once by the clock as it is now, Kea is believed again.
			edit(one, kea_file(one, 400));
			one.asked = null;
			now += 5;
			one.read();
			rounds(one, two, 3);
			equal([ lease_of(two), verdict(two).level ], [ 400, 'ok' ], title);
		}

	// The clock was set at some time and Kea was seen since. A script changes
	// the file and has Kea read it, over the control socket or by a restart.
	for (let restart in [ false, true ])
		for (let jump in [ -50, 3600 ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];

			one.clock = jump;
			rounds(one, two, 2);
			edit(one, kea_file(one, 200));
			one.asked = null;
			now += 5;
			restart ? one.start() : one.read();
			rounds(one, two, 3);
			equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ], `seen since, ${restart ? 'started' : 'read'}, ${jump}`);
		}

	// A router without a battery goes on with the time of its newest file. It
	// starts Kea with that, and the pair is made when the right time is known.
	let nodes = two_nodes(), one = nodes[0], two = nodes[1];

	for (let node in nodes) {
		edit(node, kea_file(node, node.id * 100));
		now += 7200;
		node.clock = -7180;
		node.start();
		node.clock = 0;
	}

	now += 300;
	pairing.request(one.ctx, 'start');
	rounds(one, two, 4);
	equal([ lease_of(two), verdict(one).level, verdict(two).level ], [ 100, 'ok', 'ok' ]);
});

test('a saved file that lost to a later one of the partner is not applied along', () => {
	for (let what in [ 'dhcp6', 'services' ]) {
		let nodes = joined6(), one = nodes[0], two = nodes[1];

		one.link = two.link = false;

		if (what == 'dhcp6') {
			edit6(one, kea_file6(one, 5000));
		}
		else {
			now += 5;
			one.services = { ...one.services, dhcp6: false };
			one.env.services_time = () => now;
		}

		apply(one);
		step(one);
		edit(two, kea_file(two, 300));
		step(two);
		edit(one, kea_file(one, 400));
		step(one);
		one.link = two.link = true;
		rounds(one, two, 3);
		equal([ json(two.seen).Dhcp4['valid-lifetime'], lease_of(two), two.memory.words.dhcp4.code ], [ 100, 300, 'author' ], what);
		equal([ two.memory.words[what].code, two.memory.words[what].detail ], [ 'unapplied', 'kea-dhcp4' ], what);

		apply(one);
		rounds(one, two, 4);
		equal([ lease_of(two), two.six.up, lease6_of(two), verdict(two).level ],
			[ 400, what == 'dhcp6', what == 'dhcp6' ? 5000 : 1000, 'ok' ], what);
	}
});

test('a saved file is not applied along while Kea does not answer', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	edit(two, kea_file(two, 300));
	step(two);
	one.link = two.link = false;
	edit6(one, kea_file6(one, 5000));
	apply(one);
	step(one);
	one.link = two.link = true;
	two.mute = true;
	rounds(one, two, 2);
	equal([ json(two.seen).Dhcp4['valid-lifetime'], two.memory.words.dhcp6.code ], [ 100, 'unapplied' ]);

	// With the file it was started with, there is nothing to hold back.
	nodes = joined6();
	one = nodes[0];
	two = nodes[1];
	now += 60;
	edit6(one, kea_file6(one, 5000));
	apply(one);
	step(one);
	carry(one, two);
	two.mute = true;
	step(two);
	ok(two.memory.words.dhcp6.code != 'unapplied', sprintf('%J', two.memory.words.dhcp6));
});

test('a saved file does not get to a node whose daemon is off either', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	two.six.up = false;
	edit6(one, kea_file6(one, 5000));
	rounds(one, two, 2);
	equal([ lease6_of(two), two.memory.words.dhcp6.code ], [ 1000, 'author' ]);
	apply(one);
	rounds(one, two, 2);
	equal(lease6_of(two), 5000);

	// Off or stopped on both, there is nothing to apply.
	for (let how in [ 'off', 'stopped' ]) {
		for (let node in nodes) {
			node.services = { ...node.services, dhcp6: how != 'off' };
			apply(node);
			node.six.up = false;
		}

		rounds(one, two, 2);

		let lease = how == 'off' ? 6000 : 7000;

		edit6(one, kea_file6(one, lease));
		rounds(one, two, 2);
		equal(lease6_of(two), lease, how);
	}
});

test('a reload about the time of the request is no proof that this file was read', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let asked = one.env.asked;

	// Kea read the file between five and six seconds ago, and it was told to
	// five and a half seconds ago.
	one.digest = () => 'the same';
	now += 30;
	save(one, kea_file(one, 200));
	one.loaded = now;
	one.asked = { at: now, sig: config.revision(one.file) };
	now += 5;
	one.env.asked = item => { let note = asked(item); return note ? { ...note, ago: note.ago + 0.5 } : null; };
	one.commands = [];
	one.memory.loaded.dhcp4.pid = null;
	step(one);
	equal([ one.memory.words.dhcp4.state, one.commands ], [ 'runs', [ 'config-reload' ] ]);
});

test('a clock that is set back does not apply a saved change', () => {
	for (let asked in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, kea_file(one, 200));
		one.env.reload();
		one.asked = asked ? one.asked : null;
		one.clock = -30;
		now += 5;
		save(one, kea_file(one, 300));
		rounds(one, two, 2);
		equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ],
			asked ? 'reloaded by the application' : 'reloaded from elsewhere');
	}
});

test('a reload from elsewhere leaves a doubt only about the second of the save', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// Saved in the second after it: not read, and nothing to ask Kea
	edit(one, kea_file(one, 200));
	one.asked = null;
	one.start();
	now++;
	save(one, kea_file(one, 300));
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ]);

	// What is all the same to Kea has the same hash. The process tells then.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	one.digest = () => 'the same';
	edit(one, kea_file(one, 150));
	apply(one);
	rounds(one, two, 3);
	now += 100;
	save(one, kea_file(one, 200));
	one.asked = null;
	one.start();
	rounds(one, two, 3);
	equal([ lease_of(two), verdict(two).level ], [ 200, 'ok' ]);
});

test('a file that changes while Kea is told to read it is not taken for read', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let command = one.env.command;

	edit(one, kea_file(one, 200));
	one.read();
	save(one, kea_file(one, 300));
	one.env.command = (item, order) => {
		let reply = command(item, order);

		if (order.command == 'config-reload')
			save(one, kea_file(one, 400));

		return reply;
	};
	step(one);
	equal([ 'config-reload' in one.commands, one.memory.words.dhcp4.state ], [ true, 'written' ]);
	one.env.command = command;
	carry(one, two);
	step(two);
	equal(lease_of(two), 100);
});

test('a daemon that was switched and not started or stopped stays a matter of its node', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let turn = (node, on) => {
		now += 5;
		node.services = { ...node.services, dhcp6: on };
		node.env.services_time = () => now;
	};

	for (let on in [ false, true ]) {
		turn(one, on);
		rounds(one, two, 3);
		equal([ two.services.dhcp6, two.six.up ], [ !on, !on ], `switched ${on}`);
		ok('one:services:not-applied:wait' in codes(verdict(two)), join(' ', codes(verdict(two))));
		apply(one);
		rounds(one, two, 3);
		equal([ two.services.dhcp6, two.six.up, verdict(two).level ], [ on, on, 'ok' ], `applied ${on}`);
	}

	// Switched back before it was applied: there is nothing to do.
	let before = [ one.reloads, two.reloads ];

	turn(one, false);
	rounds(one, two, 1);
	turn(one, true);
	rounds(one, two, 3);
	equal([ [ one.reloads, two.reloads ], two.services.dhcp6, verdict(two).level ], [ before, true, 'ok' ]);
});

test('a daemon that ended by itself is switched on all the same', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	one.six.up = false;
	one.six.died = true;
	step(one);
	now += 60;
	rounds(one, two, 2);
	equal([ one.memory.words.services.state, one.memory.words.dhcp6.code, two.services.dhcp6 ], [ 'runs', 'not-running', true ]);
});

test('a switch that was only saved gives way to a later one of the partner', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	one.installed = two.installed = [ 'ctrl_agent' ];
	now += 5;
	one.services = { ...one.services, dhcp6: false };
	one.env.services_time = () => 1900000000;
	step(one);
	now += 5;
	two.services = { ...two.services, ctrl_agent: true };
	two.env.services_time = () => now;
	apply(two);
	rounds(two, one, 4);
	equal(one.services, { ctrl_agent: true, dhcp6: true, dhcp_ddns: false });
	equal([ one.six.up, verdict(one).level, verdict(one).lost[0].services.dhcp6 ], [ true, 'ok', false ]);
});

test('a file of the partner does not apply a saved switch along', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	now += 5;
	one.services = { ...one.services, dhcp6: false };
	one.env.services_time = () => now;
	step(one);
	edit(two, kea_file(two, 200));
	apply(two);
	rounds(two, one, 3);
	equal([ lease_of(one), one.six.up ], [ 100, true ]);
	equal([ one.memory.words.dhcp4.code, one.memory.words.dhcp4.detail ], [ 'unapplied', '/etc/config/kea' ]);
	apply(one);
	rounds(two, one, 4);
	equal([ lease_of(one), one.six.up, two.six.up, verdict(one).level ], [ 200, false, false, 'ok' ]);
});

test('with Kea stopped altogether a switch is not taken for applied, and one that was stays so', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let stop = () => { one.up = one.six.up = false; };

	stop();
	rounds(one, two, 2);
	equal(one.memory.words.services.state, 'runs');

	now += 5;
	one.services = { ...one.services, dhcp6: false };
	one.env.services_time = () => now;
	rounds(one, two, 2);
	equal([ one.memory.words.services.state, two.services.dhcp6, two.six.up ], [ 'written', true, true ]);

	one.start();
	rounds(one, two, 3);
	equal([ one.memory.words.services.state, two.services.dhcp6, two.six.up, verdict(two).level ], [ 'runs', false, false, 'ok' ]);
});

test('what a slow Kea finds when it starts is not taken for applied', () => {
	for (let looked in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 100;
		save(one, kea_file(one, 200));
		one.asked = { at: now, sig: config.revision(one.file) };
		one.pid = ++count;
		one.started = now;

		// The next change is saved, and Kea gets to read its file only then.
		now++;
		save(one, kea_file(one, 300));
		now += 3;
		one.read();
		now += 2;
		one.commands = [];

		// Something else had it read the file once more, long after its start
		if (looked) {
			now += 10;
			one.read();
			now += 2;
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 300 ]);
			continue;
		}

		rounds(one, two, 2);
		equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ]);
		equal(codes(verdict(two)), [ 'one:dhcp4:not-applied:wait' ]);
		now += 20;
		rounds(one, two, 2);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ], 'later');
		apply(one);
		rounds(one, two, 3);
		equal([ lease_of(two), verdict(two).level ], [ 300, 'ok' ], 'applied');
	}
});

test('what is known of the process outlives this program, and not the system', () => {
	// The clock is set back a little, and a change is saved right after.
	for (let restarted in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 100;
		one.asked = null;

		if (restarted)
			one.start();
		else
			one.read();

		one.memory = pairing.load_memory(one.ctx);
		one.clock = -4;
		save(one, kea_file(one, 555));
		now += 6;
		one.commands = [];
		rounds(one, two, 2);
		equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ],
			`${restarted}`);
	}

	// A router on which Kea takes six seconds to begin with its own count
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;

	one.env.status = item => item == 'dhcp4' ? { ...status(item), uptime: status(item).uptime - 6 } : status(item);
	rounds(one, two, 1);
	one.memory = pairing.load_memory(one.ctx);
	now += 10;
	edit(one, kea_file(one, 666));
	now += 3;
	one.read();
	now += 5;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two), verdict(two).level ], [ 'runs', 666, 'ok' ], 'read by a command');

	edit(one, kea_file(one, 667));
	one.start();
	now += 5;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two), verdict(two).level ], [ 'runs', 667, 'ok' ], 'started again');

	// A script that writes the file and has it read soon after an Apply
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	send(one, two, 200);
	rounds(one, two, 2);
	one.memory = pairing.load_memory(one.ctx);
	now += 3;
	save(one, kea_file(one, 300));
	one.start();
	now += 100;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two), verdict(two).level ], [ 'runs', 300, 'ok' ], 'soon after an Apply');

	// None of it is where it would be there after a restart of the system.
	let kept = json(fs.readfile(pairing.memory_file(one.ctx)));

	equal([ sort(keys(kept.loaded.dhcp4)), kept.clock ], [ [ 'hash', 'sig' ], null ]);
	equal(sort(keys(json(fs.readfile(pairing.seen_file(one.ctx))).loaded.dhcp4)), [ 'bytes', 'kept', 'pid', 'sig', 'started' ]);

	// What belongs to another file is not used
	edit(one, kea_file(one, 301));
	kept.loaded.dhcp4.sig = config.revision(one.file);
	fs.writefile(pairing.memory_file(one.ctx), sprintf('%J', kept));
	equal(pairing.load_memory(one.ctx).loaded.dhcp4.pid, null);
	fs.writefile(pairing.seen_file(one.ctx), '{ "loaded": ');
	equal(pairing.load_memory(one.ctx).clock, null, 'a file that ends early');
});

test('a clock that is put back and forward again does not make up for it', () => {
	for (let way in [ 'forward', 'program', 'kept' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 100;
		one.asked = null;
		edit(one, kea_file(one, 200));
		one.read();
		now += 5;
		rounds(one, two, 3);
		equal(lease_of(two), 200);

		// Kea counts from elsewhere, so that only the time can tell
		one.env.hash = () => '';
		one.clock = -60;
		now += 2;
		save(one, kea_file(one, 444));
		rounds(one, two, 1);
		equal(one.memory.words.dhcp4.state, 'written', way);

		if (way != 'kept')
			one.clock = 0;

		if (way == 'program')
			one.memory = pairing.load_memory(one.ctx);

		now += 5;
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 200 ], way);
	}
});

// The service sees the clock every two seconds. The time of a file is one that it
// never saw then, and tells nothing. The two looks between which it changed do.
test('a change of a moment in which the clock was another one is not taken for applied', () => {
	for (let by in [ 10, -10, 3600, -3600 ])
		for (let given in [ true, false ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let title = `${by}, ${given ? 'given' : 'read'}`;

			// Kea was started since the service looks at the clock.
			now += 60;
			send(one, two, 200);
			one.asked = null;
			now += 30;
			rounds(one, two, 2);

			one.clock = by;
			save(one, kea_file(one, 300));
			one.clock = 0;
			rounds(one, two, 1);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 200 ], title);

			now += 5;

			if (given) {
				// As by "config-set": what it had, and one value more
				one.seen = replace(one.seen, '"valid-lifetime"', '"cache-threshold": 0.3, "valid-lifetime"');
				one.loaded = now;
				one.read_at = one.clock;
			}
			else {
				one.read();
			}

			one.commands = [];
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ],
				given ? [ 'written', false, 200 ] : [ 'runs', false, 300 ], title);
		}
});

// Other rights given to a file are a change by its time, and none of what is in it.
test('a file that Kea has read goes on counting as read when it gets other rights', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	now += 60;
	send(one, two, 200);
	now += 30;
	edit(one, kea_file(one, 300));
	one.asked = null;
	rounds(one, two, 1);
	equal(one.memory.words.dhcp4.state, 'written');
	now += 5;
	one.read();
	now += 3;

	let changed = one.env.changed;

	one.env.changed = () => now + one.clock;
	now += 3;
	rounds(one, two, 3);
	one.env.changed = changed;
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 300 ]);
});

test('small steps of the clock add up, and rounding does not', () => {
	let nodes = joined(), one = nodes[0];
	let clock = () => one.memory.clock;

	for (let i = 0; i < 20; i++) {
		now += 2;
		one.clock = i % 2 ? 0.1 : -0.1;
		step(one);
	}

	equal([ clock().steps, clock().offset, clock().at ], [ [], 0, now ]);

	for (let i = 1; i <= 10; i++) {
		now += 2;
		one.clock = -0.2 * i;
		step(one);
	}

	equal([ length(clock().steps), sprintf('%.1f', clock().offset) ], [ 5, '-2.0' ]);
	equal(clock().steps[0], { from: now - 18, to: now - 15, was: 0 });

	// Nobody could read it once, so it took place some time after the last look.
	let offset = one.env.offset;

	one.env.offset = () => null;
	now += 2;
	step(one);
	one.env.offset = offset;
	one.clock = 7;
	now += 2;
	step(one);
	equal([ length(clock().steps), clock().steps[5].from, clock().steps[5].to, clock().offset ], [ 6, now - 4, now + 1, 7 ]);
	equal(sprintf('%.J', json(fs.readfile(pairing.seen_file(one.ctx))).clock), sprintf('%.J', clock()));

	// Not without end
	let since = clock().since;

	for (let i = 0; i < 40; i++) {
		now += 2;
		one.clock = i % 2 ? 60 : 0;
		step(one);
	}

	equal(length(clock().steps), 20);
	ok(clock().since > since);
	ok(clock().since <= clock().steps[0].from + 1, 'what it knows of begins where the last forgotten one ends');
});

test('a server is left alone by a reload when procd has its file, whatever the clock says', () => {
	// A remark that was saved only, and a clock that is put forward since
	for (let forgotten in [ false, true ]) {
		let nodes = joined6(), one = nodes[0], two = nodes[1];

		two.asked = null;
		now += 5;
		save(two, '// a remark\n' + fs.readfile(two.file));
		two.clock = 60;
		one.up = false;

		if (forgotten)
			fs.unlink(pairing.seen_file(two.ctx));

		equal(pairing.apply_objection(two.env), 'partner-away', `forward ${forgotten}`);
	}

	// A file nobody touched, and a clock that is put back
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	two.asked = null;
	two.clock = -15;
	now += 3600;
	one.up = false;
	equal(pairing.apply_objection(two.env), null, 'back');

	// The same file with other rights. Here the time of the file is real.
	let before = now;

	now = time() - 100;
	nodes = joined6();
	one = nodes[0];
	two = nodes[1];
	two.asked = null;
	now = time() + 5;
	fs.chmod(two.file, 0o640);
	one.up = false;
	equal(pairing.apply_objection(two.env), null, 'other rights');
	now = before;
});

test('a daemon that procd started again after a crash has a file procd does not know', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	// Saved only, and read by the process that takes the place of the one before
	now += 100;
	edit(two, kea_file(two, 300));
	now += 5;
	two.start();
	now += 20;
	rounds(one, two, 3);
	one.up = false;
	equal(pairing.apply_objection(two.env), 'partner-away');

	// The same file as before is no matter
	nodes = joined6();
	one = nodes[0];
	two = nodes[1];
	now += 100;
	two.start();
	now += 20;
	rounds(one, two, 3);
	one.up = false;
	equal(pairing.apply_objection(two.env), null);
	two.asked = null;
	fs.unlink(pairing.seen_file(two.ctx));
	equal(pairing.apply_objection(two.env), null, 'started long after the file was changed');
});

test('a daemon without a control socket has the file it was started with, however long ago it was asked', () => {
	for (let forgotten in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let status = one.env.status;

		one.env.status = item => item == 'dhcp4' ? { reachable: false, reason: 'no-control-socket' } : status(item);
		rounds(one, two, 2);
		edit(one, kea_file(one, 700));
		one.asked = { at: now, sig: config.revision(one.file) };
		now += 11;
		one.memory = pairing.load_memory(one.ctx);

		if (forgotten)
			one.memory.loaded = {};

		rounds(one, two, 2);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ], `${forgotten}`);
	}

	// The bytes it has, in a new file
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;

	one.env.status = item => item == 'dhcp4' ? { reachable: false, reason: 'no-control-socket' } : status(item);
	rounds(one, two, 2);
	one.memory = pairing.load_memory(one.ctx);
	now += 100;
	edit(one, kea_file(one, 100));
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, verdict(two).level ], [ 'runs', 'ok' ]);

	// A remark comes and goes, and the service starts again in between.
	let bytes = fs.readfile(one.file);

	now += 100;
	edit(one, '// a remark\n' + bytes);
	rounds(one, two, 2);
	equal(one.memory.words.dhcp4.state, 'runs');
	one.memory = pairing.load_memory(one.ctx);
	now += 100;
	edit(one, bytes);
	apply(one);
	now += 20;
	rounds(one, two, 2);
	equal(one.memory.words.dhcp4.state, 'runs');

	// Applied twice before the service looked: procd leaves the daemon alone the second time.
	now += 100;
	save(one, kea_file(one, 700));
	system(`touch -d @${now + 1} ${one.file}`);
	apply(one);
	now += 1;
	apply(one);
	now += 20;
	rounds(one, two, 4);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 700 ]);

	// The same with one more change that nobody applied
	now += 100;
	save(one, kea_file(one, 710));
	apply(one);
	now += 1;
	apply(one);
	save(one, kea_file(one, 720));
	now += 20;
	rounds(one, two, 4);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 700 ]);
});

test('a file put in place with an old time was changed when it was put there', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let before = now;

	// The other time of a file is that of the system, and nobody can set it.
	now = time();
	one.asked = null;
	one.loaded = one.started = now - 100;
	one.memory.loaded = {};
	fs.writefile(one.file, kea_file(one, 200));
	system(`touch -d @${now - 1000} ${one.file}`);
	rounds(one, two, 2);
	now = before;
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ]);
});

test('the kernel counts the start of a process in hundredths of a second', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	one.start();
	one.asked = { at: now + 0.005, sig: config.revision(one.file) };
	one.memory.loaded = {};
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 200 ]);
});

test('what procd has of a file is that of its last call, also when somebody else made it', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let before = fs.readfile(two.file);

	// Long after the last Apply a script writes another file and reloads Kea,
	// and then the one of before is saved again.
	now += 20;
	save(two, kea_file(two, 300));
	two.start();
	rounds(one, two, 3);
	now += 20;
	save(two, before);
	one.up = false;
	equal(pairing.apply_objection(two.env), 'partner-away');
});

test('an Apply that procd had nothing to do for does not say that Kea has the file', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let before = fs.readfile(one.file);

	// Kea was told over its socket to read another one meanwhile.
	one.env.hash = () => '';
	now += 100;
	edit(one, kea_file(one, 300));
	now += 3;
	one.read();
	now += 5;
	rounds(one, two, 3);
	equal(lease_of(two), 300);
	now += 5;
	save(one, before);
	one.asked = { at: now, sig: config.revision(one.file) };
	one.clock = -14;
	now += 5;
	rounds(one, two, 3);
	equal([ one.seen == before, lease_of(two), verdict(two).level ], [ true, 100, 'ok' ]);
});

test('what an earlier version noted of a file is enough to go on with', () => {
	// Of a router that is slow to start Kea, in the second of the save
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let status = one.env.status;

	one.env.status = item => item == 'dhcp4' ? { ...status(item), uptime: status(item).uptime - 3 } : status(item);
	now += 100;
	one.asked = null;
	fs.unlink(pairing.seen_file(one.ctx));
	one.memory = pairing.load_memory(one.ctx);
	edit(one, kea_file(one, 200));
	one.start();
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 200 ]);

	// It reads one, the clock is set back, and the next change is saved: it
	// seems to have read that later than now, and is not told to do so.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	now += 100;
	one.asked = null;
	fs.unlink(pairing.seen_file(one.ctx));
	one.memory = pairing.load_memory(one.ctx);
	edit(one, kea_file(one, 200));
	one.read();
	one.clock = -3;
	save(one, kea_file(one, 300));
	one.commands = [];
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ]);

	// The same bytes in a new file, which Kea did not read again
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	one.memory = pairing.load_memory(one.ctx);
	one.asked = null;
	now += 100;
	save(one, fs.readfile(one.file));
	one.commands = [];
	step(one);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands ], [ 'runs', false ]);
});

test('a clock that was set back does not keep a change that Kea has read from being passed on', () => {
	// The change is made on an idle pair, some time after the step, by a script
	// that starts Kea again or has it read the file.
	for (let row in [ [ -2, 2, 0, 'start' ], [ -10, 2, 5, 'start' ], [ -60, 20, 0, 'start' ], [ -60, 20, 3, 'start' ],
	    [ -10, 20, 3, 'read' ], [ -60, 20, 3, 'read' ], [ -3600, 20, 0, 'read' ] ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let what = sprintf('%J', row);

		now += 20;
		one.clock = row[0];

		// The service looks at Kea right after it saw that.
		if (row[3] == 'read')
			equal(pairing.watch_clock(one.env, one.memory), true) || step(one);

		now += row[1];
		edit(one, kea_file(one, 222));
		now += row[2];
		row[3] == 'start' ? one.start() : one.read();
		now += 2;
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, lease_of(two), verdict(two).level ], [ 'runs', 222, 'ok' ], what);
	}
});

test('a change that may be later than what Kea read stays on its node, whatever the clock was set by', () => {
	// Kea reads one, the clock is set, and the next change is saved, all of it
	// before this program looks. It saw Kea before, or never.
	for (let seen in [ true, false ])
		for (let by in [ -1, -2, -3, -4, -5, -10, -60, 60 ])
			for (let later in [ 2, 3, 4, 7 ]) {
				let nodes = joined(), one = nodes[0], two = nodes[1];
				let what = `seen ${seen}, set by ${by}, saved ${later} seconds later`;

				now += 100;
				one.asked = null;

				if (!seen)
					fs.unlink(pairing.seen_file(one.ctx));

				one.memory = pairing.load_memory(one.ctx);
				edit(one, kea_file(one, 200));
				one.read();
				one.clock = by;
				now += later;
				save(one, kea_file(one, 300));
				now += 5;
				one.commands = [];
				rounds(one, two, 2);
				equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ], what);
			}
});

test('when Kea read its file is told by the last look without that, too', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.env.hash = () => '';
	now += 100;
	step(one);
	now += 1;

	let before = one.memory.reads.dhcp4;

	// Another way to round it is no other reading, also below zero
	for (let by in [ 0, -1, -50, -99, -100, -101, -102, -500, 500 ]) {
		one.clock = by;
		step(one);
		equal([ one.memory.reads.dhcp4.after, one.memory.reads.dhcp4.started ], [ before.after, before.started ], `${by}`);
	}

	one.clock = 0;
	step(one);
	now += 10;
	edit(one, kea_file(one, 200));
	one.read();
	step(one);
	equal(one.memory.reads.dhcp4.after, now - 12);
	equal(pairing.load_memory(one.ctx).reads.dhcp4, one.memory.reads.dhcp4);

	one.start();
	step(one);
	equal([ one.memory.reads.dhcp4.after, one.memory.reads.dhcp4.started ], [ now, now ]);

	// Also of a process that never told its hash
	now += 50;
	step(one);
	now += 10;
	edit(one, kea_file(one, 201));
	one.read();
	step(one);
	equal([ one.memory.reads.dhcp4.hash, one.memory.reads.dhcp4.after ], [ '', now - 12 ]);
});

test('a file changed when the clock was set is not taken for one of before', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let looks = () => {
		for (let i = 0; i < 3; i++, now += 20)
			step(one);
	};

	looks();
	edit(one, kea_file(one, 200));
	apply(one);
	rounds(one, two, 3);
	looks();
	step(one);

	// The clock of the files is a little behind the other one.
	one.clock = 100;
	save(one, kea_file(one, 240));

	let at = now + one.clock - 2;

	one.env.changed = () => at;
	now += 2;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 200 ]);
	equal(pairing.when_read(one.env, one.memory, 'dhcp4', one.env.status('dhcp4')).after, false);
	now += 2;
	one.read();
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 240 ]);
});

test('without the start of the process a change of an unknown time counts as applied by an Apply only', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let daemon = one.env.daemon;

	now += 20;
	save(one, kea_file(one, 240));
	one.clock = -5000;
	fs.unlink(pairing.seen_file(one.ctx));
	one.memory = pairing.load_memory(one.ctx);
	one.env.daemon = name => ({ ...daemon(name), started: null });
	now += 5;

	// Kea does not answer at the first look.
	one.mute = true;
	step(one);
	now += 5;
	one.read();
	now += 5;
	one.mute = false;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ]);
	one.env.daemon = daemon;
	apply(one);
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 240 ]);
});

test('a reading that is as long after the start by the clock as the last one is another one', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.start();
	step(one);

	// The clock makes up for the time until Kea reads the next file.
	now += 10;
	one.clock = -33;
	step(one);
	now += 20;
	edit(one, kea_file(one, 200));
	now += 3;
	one.read();
	now += 2;
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 200 ]);
});

test('a look at which Kea does not tell its hash does not hide that it read the file', () => {
	for (let looks in [ 1, 6 ])
		for (let ago in [ 1, 10 ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let hash = one.env.hash;

			one.start();
			step(one);

			// By the clock this is as long after the start as the reading there.
			now += 20;
			one.clock = -20;
			step(one);
			now += 1;
			save(one, kea_file(one, 250));
			one.read();
			now += ago;
			one.env.hash = () => '';

			for (let i = 0; i < looks; i++, now += 2)
				step(one);

			one.env.hash = hash;
			now += 20;
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 250 ], `${looks} looks, ${ago} seconds after it`);
		}
});

test('a configuration that Kea got without a file does not make a later change look applied', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let asked = 0, hash = one.env.hash;

	now += 20;
	one.clock = -20;
	step(one);
	now += 1;

	// As by "config-set", as long after the start as the last reading
	one.loaded = now;
	one.read_at = one.clock;
	one.seen = kea_file(one, 260);
	now += 9;
	step(one);
	now += 5;
	one.clock = -35;
	step(one);
	save(one, kea_file(one, 300));
	now += 2;
	one.commands = [];
	rounds(one, two, 2);
	equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, json(one.seen).Dhcp4['valid-lifetime'], lease_of(two) ],
		[ 'written', false, 260, 100 ]);

	// Kea is not asked for it at every look.
	apply(one);
	rounds(one, two, 3);
	one.env.hash = name => {
		asked++;

		return hash(name);
	};

	for (let i = 0; i < 20; i++, now += 2)
		step(one);

	equal([ one.memory.words.dhcp4.state, lease_of(two), asked ], [ 'runs', 300, 0 ]);
});

test('a configuration that Kea got without a file does not make a change look applied that waits', () => {
	let given = (node, content) => {
		node.loaded = now;
		node.read_at = node.clock;
		node.seen = content;
	};
	let file = (node, lease, more) => jsonc.stringify({ Dhcp4: { ...jsonc.parse(kea_file(node, lease)).config.Dhcp4, ...more } });

	// The change, what Kea gets by "config-set" then, and whether that is the change
	for (let row in [
		[ { 'renew-timer': 60 }, { 'rebind-timer': 90 }, false ],
		[ { subnet4: [ { id: 1, subnet: '10.0.0.0/24' } ] }, { 'rebind-timer': 90 }, false ],
		[ {}, { subnet4: [], 'renew-timer': 50, 'rebind-timer': 90 }, false ],
		[ {}, { 'rebind-timer': 90, 'renew-timer': 900 }, true ],
		[ { 'renew-timer': 60 }, { 'renew-timer': 60, 'rebind-timer': 90 }, true ],
		// As Kea writes it, with the members the file does not have
		[ { 'server-tag': 'A  B' }, { 'server-tag': 'ab', 'rebind-timer': 90 }, true ],
		[ { subnet4: [ { pools: [ { pool: '10.0.0.0 - 10.0.0.127' } ] } ] }, { subnet4: [ { pools: [ { pool: '10.0.0.0/25' } ] } ], 'rebind-timer': 90 }, true ],
		[ { reservations: [ { 'hw-address': '1:2:3:A:b:c' } ] }, { reservations: [ { 'hw-address': '01:02:03:0a:0b:0c', hostname: '' } ] }, true ],
		[ { reservations: [ { duid: '0102030A' } ] }, { reservations: [ { duid: '01:02:03:0a', hostname: '' } ] }, true ],
		[ { reservations: [ { duid: '0x0102030A' } ] }, { reservations: [ { duid: '01:02:03:0a', hostname: '' } ] }, true ],
		[ { reservations: [ { 'client-id': "'My PC'" } ] }, { reservations: [ { 'client-id': '4D79205043', hostname: '' } ] }, true ],
		[ { 'option-data': [ { code: 60, data: 'AB:1:EF' } ] }, { 'option-data': [ { code: 60, name: 'dhcp-class', data: 'AB01EF' } ] }, true ],
		[ { subnet4: [ { 'client-class': 'guest' } ] }, { subnet4: [ { 'client-classes': [ 'guest' ], 'rebind-timer': 90 } ] }, true ],
		[ { subnet4: [ { 'require-client-classes': [ 'pxe' ] } ] }, { subnet4: [ { 'evaluate-additional-classes': [ 'pxe' ], 'rebind-timer': 90 } ] }, true ],
		[ { reservations: [ { prefixes: [ 'FD00:2:0::/64' ] } ] }, { reservations: [ { prefixes: [ 'fd00:2::/64' ], hostname: '' } ] }, true ]
	]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let what = sprintf('%J', row);

		edit(one, file(one, 150, { 'renew-timer': 50 }));
		apply(one);
		rounds(one, two, 3);
		now += 20;
		save(one, file(one, 150, row[0]));
		now += 10;
		step(one);
		now += 10;
		one.commands = [];
		given(one, file(one, 150, row[1]));

		for (let i = 0; i < 5; i++, now += 5)
			rounds(one, two, 1);

		equal([ one.memory.words.dhcp4.state, fs.readfile(two.file) == one.seen ], [ row[2] ? 'runs' : 'written', false ], what);
		equal(filter(one.commands, command => command == 'config-get'), [ 'config-get' ], what);
		equal('config-reload' in one.commands, false, what);

		// Read by hand, it is applied.
		now += 10;
		one.read();
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, verdict(two).level ], [ 'runs', 'ok' ], what);
	}
});

// Kea writes the members out which the file leaves to their default. So those that
// a change took away are still in what it runs with, also after it read the change.
test('a script that writes the file and starts Kea in the same second has applied it, be Kea slow or not', () => {
	let file = (node, lease, more) => jsonc.stringify({ Dhcp4: { ...jsonc.parse(kea_file(node, lease)).config.Dhcp4, ...more } });

	for (let row in [
		// Seconds until Kea says it read its file, how long before the change it was started, and the word on
		// it. In the last but one it had opened the file before.
		[ 0, 0, 'runs' ], [ 1, 0, 'runs' ], [ 2, 0, 'runs' ], [ 5, 0, 'runs' ], [ 2, 0, 'runs', true ], [ 5, 2, 'written' ]
	]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let command = one.env.command;
		let full = text => ({ Dhcp4: { 'match-client-id': true, ...json(text).Dhcp4 } });

		one.digest = two.digest = text => sprintf('%J', sort(keys(full(text).Dhcp4))) + json(text).Dhcp4['valid-lifetime'];
		one.env.command = (name, order) => {
			let reply = command(name, order);

			return order.command == 'config-get' ? { ...reply, arguments: full(one.seen) } : reply;
		};

		edit(one, file(one, 150, { 'match-client-id': true }));
		apply(one);
		rounds(one, two, 5);
		equal([ one.memory.words.dhcp4.state, lease_of(two), json(two.seen).Dhcp4['match-client-id'] ], [ 'runs', 150, true ]);
		now += 60;
		step(one);
		now += 1;

		let old = one.seen;

		if (row[1]) {
			one.start();
			now += row[1];
		}

		save(one, file(one, 150, {}));

		if (!row[1])
			one.start();

		one.loaded = now += row[0];
		one.read_at = one.clock;
		one.seen = row[3] ? old : fs.readfile(one.file);
		now += 1;
		rounds(one, two, 5);
		equal([ one.memory.words.dhcp4.state, one.seen == fs.readfile(one.file), json(two.seen).Dhcp4['match-client-id'] ],
			[ row[2], true, row[2] == 'runs' ? null : true ], sprintf('%J', row));
	}
});

test('but not when Kea was seen between, or nobody knows the time of the change', () => {
	for (let what in [ 'seen', 'no time', 'first look' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 60;
		pairing.watch_clock(one.env, one.memory);
		step(one);
		now += 1;
		one.start();

		if (what == 'seen') {
			step(one);
			save(one, kea_file(one, 240));
		}
		else if (what == 'first look') {
			save(one, kea_file(one, 240));
			one.loaded = now += 2;
			one.seen = kea_file(one, 230);
			delete one.memory.loaded.dhcp4;
		}
		else {
			// Nobody looked for a while, and the clock never showed that time.
			now += 40;
			save(one, kea_file(one, 240));
			one.env.changed = () => 2900000000;
			now += 20;
			pairing.watch_clock(one.env, one.memory);
		}

		step(one);
		now += 10;
		step(one);
		equal(one.memory.words.dhcp4.state, 'written', what);

		// As by "config-set"
		one.commands = [];
		one.loaded = now;
		one.read_at = one.clock;
		one.seen = kea_file(one, 260);
		now += 5;
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, 'config-reload' in one.commands, lease_of(two) ], [ 'written', false, 100 ], what);
	}
});

// Subnets often have the same values, and a program that gives Kea a configuration
// may have a part of the change in it.
test('what a change did is looked for in the place where it was made', () => {
	let whole = (first, second, more) => ({ Dhcp4: { 'rebind-timer': 1800, subnet4: [
		{ id: 1, subnet: '10.1.0.0/24', ...first }, { id: 2, subnet: '10.2.0.0/24', ...second } ], ...(more ?? {}) } });
	let clients = (...numbers) => ({ reservations: map(numbers, number => ({ 'hw-address': '00:00:00:00:00:0' + number, 'ip-address': '10.1.0.' + number })) });
	let option = (...values) => ({ 'option-data': map(values, value => ({ name: 'routers', ...value })) });
	let called = network => ({ Dhcp4: { 'shared-networks': [ { name: 'N', ...network } ] } });
	let net = (first, x) => ({ Dhcp4: { x: 6, 'shared-networks': [ { name: 'N', x, subnet4: [ { subnet: '10.1.0.0/24', ...first } ] } ] } });

	for (let row in [
		// What Kea had, the file, what Kea runs with, and whether that is another one
		[ 'adds a value of the other subnet', whole({ x: 5 }, {}), whole({ x: 5 }, { x: 5 }), whole({ x: 5 }, { y: 9 }), true ],
		[ 'and is read', whole({ x: 5 }, {}), whole({ x: 5 }, { x: 5 }), whole({ x: 5 }, { x: 5, y: 9 }), false ],
		[ 'takes one away', whole({ x: 5 }, { x: 5 }), whole({ x: 5 }, {}), whole({ x: 5 }, { x: 5, y: 9 }), true ],
		[ 'and is read', whole({ x: 5 }, { x: 5 }), whole({ x: 5 }, {}), whole({ x: 5 }, { y: 9 }), false ],
		[ 'swaps two', whole({ x: 5 }, { x: 6 }), whole({ x: 6 }, { x: 5 }), whole({ x: 5 }, { x: 6 }), true ],
		[ 'and is read', whole({ x: 5 }, { x: 6 }), whole({ x: 6 }, { x: 5 }), whole({ x: 6 }, { x: 5 }), false ],
		[ 'two clients, and one of them came by itself', whole(clients(1), {}), whole(clients(1, 2, 3), {}), whole(clients(1, 2), {}), true ],
		[ 'three clients, and two of them came by themselves', whole(clients(1), {}), whole(clients(1, 2, 3, 4), {}), whole(clients(1, 2, 3), {}), true ],
		[ 'two taken away, and one of them by itself', whole(clients(1, 2, 3), {}), whole(clients(1), {}), whole(clients(1, 2), {}), true ],
		[ 'and is read', whole(clients(1, 2, 3), {}), whole(clients(1), {}), whole(clients(1), {}), false ],
		[ 'a client in the other subnet', whole(clients(1), {}), whole({}, clients(1)), whole(clients(1), { y: 9 }), true ],
		[ 'one of three', whole({}, {}), whole({ x: 5 }, { x: 5 }, { z: 60 }), whole({ x: 5 }, { x: 5 }, { z: 3600 }), true ],
		[ 'one text of two', whole(option({ data: '10.1.0.1' }), {}, { a: 'b' }), whole(option({ data: '10.1.0.2' }), {}, { a: 'c' }),
			whole(option({ data: '10.1.0.1', code: 3 }), {}, { a: 'c' }), true ],
		[ 'one text of three, and Kea has the one before', whole({}, {}, { a: 'b', c: 'd', e: 'f' }), whole({}, {}, { a: 'c', c: 'e', e: 'g' }),
			whole({}, {}, { a: 'b', c: 'e', e: 'g' }), true ],
		[ 'one text of two, and Kea has none', whole({}, {}), whole({}, {}, { a: 'b', c: 'd' }), whole({}, {}, { a: 'b' }), true ],
		[ 'two texts taken away, and Kea has one without it', whole({}, {}, { a: 'b', c: '' }), whole({}, {}), whole({}, {}, { c: '' }), false ],
		[ 'the number of a subnet, which Kea gives it', whole({}, {}), { Dhcp4: { 'rebind-timer': 1800, y: true, subnet4: [ { subnet: '10.1.0.0/24' }, { subnet: '10.2.0.0/24' } ] } },
			whole({}, {}, { y: true }), false ],
		[ 'what Kea turns off by itself', whole({}, {}), whole({}, {}, { q: { 'enable-queue': true, a: 1, b: 2 } }), whole({}, {}, { q: { 'enable-queue': false, a: 1, b: 2 } }), false ],
		[ 'an option by its number', whole(option({ data: '10.1.0.1' }), {}), whole({ 'option-data': [ { code: 3, data: '10.1.0.2' } ] }, {}),
			whole(option({ data: '10.1.0.2', code: 3 }), {}), false ],
		// The subnets have what the server has.
		[ 'a value the server has', whole({ 'rebind-timer': 1800 }, {}), whole({}, {}), whole({ 'rebind-timer': 1800 }, { 'rebind-timer': 1800 }), false ],
		[ 'and one more', whole({ 'rebind-timer': 1800 }, {}), whole({ x: 1 }, {}), whole({ 'rebind-timer': 1800 }, { 'rebind-timer': 1800 }), true ],
		[ 'that of the server', whole({}, {}), whole({}, {}, { 'rebind-timer': 60 }), whole({ 'rebind-timer': 60 }, { 'rebind-timer': 60 }, { 'rebind-timer': 60 }), false ],
		// Of two around it the nearer one counts.
		[ 'a value of further outside than another one', net({}, 5), net({ x: 6 }, 5), net({ x: 5 }, 5), true ],
		[ 'that of the server, and Kea says it of the subnet', whole({ x: 6 }, {}, { x: 5 }), whole({}, { y: true }, { x: 5 }), whole({ x: 6 }, { x: 5, y: true }, { x: 5 }), true ],
		[ 'and is read', whole({ x: 6 }, {}, { x: 5 }), whole({}, { y: true }, { x: 5 }), whole({ x: 5 }, { x: 5, y: true }, { x: 5 }), false ],
		[ 'that of the server, now of the subnet', whole({}, {}, { x: 5 }), whole({ x: 5 }, {}), whole({ x: 5 }, { x: 5 }, { x: 5, y: 9 }), true ],
		[ 'and is read', whole({}, {}, { x: 5 }), whole({ x: 5 }, {}), whole({ x: 5 }, { x: 3 }, { x: 3 }), false ],
		[ 'and Kea got another one for the server', whole({}, {}, { x: 5 }), whole({ x: 5 }, {}), whole({ x: 6 }, { x: 6 }, { x: 6 }), true ],
		[ 'a default, written into a subnet', whole({}, {}, { a: 'b' }), whole({}, { x: 5 }), whole({ x: 5 }, { x: 5 }, { x: 5, a: 'b' }), true ],
		[ 'and is read', whole({}, {}, { a: 'b' }), whole({}, { x: 5 }), whole({ x: 5 }, { x: 5 }, { x: 5 }), false ],
		[ 'a value of the subnet, and Kea has it of the server alone', whole({}, {}), whole({ x: 5 }, {}), whole({ x: 7 }, { x: 5 }, { x: 5 }), true ],
		[ 'a text the subnet had, too', whole({ a: 'b' }, {}, { a: 'b' }), whole({}, {}, { a: 'c' }), whole({ a: 'b' }, { a: 'b' }, { a: 'b' }), true ],
		[ 'and is read', whole({ a: 'b' }, {}, { a: 'b' }), whole({}, {}, { a: 'c' }), whole({ a: 'c' }, { a: 'c' }, { a: 'c' }), false ],
		[ 'one that Kea has without it', whole({ x: 6 }, {}), whole({}, { y: true }), whole({ x: 6 }, { x: 6, y: true }, { x: 6 }), false ],
		[ 'a default', whole({}, {}, { x: 5 }), whole({}, { y: true }), whole({}, { y: true }, { x: 5 }), false ],
		[ 'a timer, which Kea has not without it', whole({ 'renew-timer': 6 }, {}), whole({}, { y: true }), whole({ 'renew-timer': 6 }, { y: true }), true ],
		[ 'a timer that Kea does not show', whole({}, {}), whole({ 'renew-timer': 6 }, { a: 'b', c: 'd', y: true }), whole({}, { a: 'b', c: 'd', y: true }), true ],
		// What tells an object, taken away together with something that is there
		[ 'a class taken away', whole({}, {}, { 'client-classes': [ { name: 'a' }, { name: 'b' } ] }), whole({ y: true }, {}, { 'client-classes': [ { name: 'a' } ] }),
			whole({ y: true }, {}, { 'client-classes': [ { name: 'a' }, { name: 'b' } ] }), true ],
		[ 'an option taken away', whole(option({ data: '10.1.0.1' }), {}), whole({ y: true }, {}), whole({ y: true, ...option({ data: '10.1.0.1', code: 3 }) }, {}), true ],
		[ 'one with the name of the network', called({ 'option-data': [ { name: 'N', data: '10.1.0.1' } ] }), called({ x: 1, y: true }),
			called({ x: 1, y: true, 'option-data': [ { name: 'N', data: '10.1.0.1' } ] }), true ],
		[ 'an option told by its number now', whole(option({ data: '10.1.0.1' }), {}), whole({ y: true, 'option-data': [ { code: 3, data: '10.1.0.1' } ] }, {}),
			whole({ y: true, ...option({ data: '10.1.0.1', code: 3 }) }, {}), false ],
		// A list is one value, in any order.
		[ 'a list', whole({}, {}, { l: [ 'a', 'b' ] }), whole({}, {}, { l: [ 'a', 'b', 'c' ] }), whole({}, {}, { l: [ 'c', 'b', 'a' ] }), false ],
		[ 'a list, and Kea has the one before', whole({}, {}, { l: [ 'a', 'b' ] }), whole({}, {}, { l: [ 'a' ] }), whole({}, {}, { l: [ 'b', 'a' ] }), true ],
		[ 'a list that Kea adds one to', whole({}, {}), whole({}, {}, { 'relay-supplied-options': [ '110' ] }), whole({}, {}, { 'relay-supplied-options': [ '65', '110' ] }), false ],
		[ 'and has not read', whole({}, {}), whole({}, {}, { 'relay-supplied-options': [ '110' ] }), whole({}, {}, { 'relay-supplied-options': [ '65' ] }), true ],
		// What Kea writes in a way that is not known does not keep the rest from counting.
		[ 'an unknown form', whole({}, {}), whole({}, {}, { a: 'Lan', b: 'x.y', c: 5 }), whole({}, {}, { a: 'lan.', b: 'x.y', c: 5 }), false ],
		[ 'into a network', whole({}, {}), { Dhcp4: { 'rebind-timer': 1800, 'shared-networks': [ { name: 'N', subnet4: whole({}, {}).Dhcp4.subnet4 } ] } }, whole({}, {}), true ]
	]) {
		equal(pairing.runs_another(row[1], row[2], row[3]), row[4], row[0]);
		equal(pairing.runs_another(row[1], row[2], row[2]), false, `${row[0]}: the file`);
	}
});

// Asked of what waits on the page: only a sure yes says that Kea runs with a file.
test('Kea runs with a file when it has all of it, and nothing of its own but defaults', () => {
	let file = { Dhcp4: { 'valid-lifetime': 600, 'match-client-id': true, 'multi-threading': { 'enable-multi-threading': false },
		'dhcp-ddns': { 'enable-updates': false },
		loggers: [ { name: 'kea-dhcp4', 'output-options': [ { output: 'kea-dhcp4.log' } ], severity: 'INFO' } ],
		'option-data': [ { name: 'domain-name', data: 'lan' } ],
		subnet4: [ { id: 1, subnet: '10.1.0.0/24', pools: [ { pool: '10.1.0.10 - 10.1.0.20' } ],
			reservations: [ { 'hw-address': '02:00:00:00:00:01', 'ip-address': '10.1.0.5' } ] } ] } };
	// What Kea adds: defaults, the code of an option, and the directory of the log
	let runs = change => {
		let has = json(sprintf('%J', file));

		has.Dhcp4.allocator = 'iterative';
		has.Dhcp4.loggers[0]['output-options'][0] = { output: '/var/log/kea/kea-dhcp4.log', flush: true };
		has.Dhcp4['option-data'][0] = { ...has.Dhcp4['option-data'][0], code: 15, space: 'dhcp4', 'csv-format': true };
		has.Dhcp4.subnet4[0]['reservations-global'] = false;
		has.hash = 'A0';

		if (change)
			change(has.Dhcp4);

		return has;
	};

	equal([ pairing.runs_file(file, runs()), pairing.runs_file(file, file) ], [ true, true ]);

	for (let what, change in {
		'another value': has => has['valid-lifetime'] = 700,
		'another log file': has => has.loggers[0]['output-options'][0].output = '/var/log/kea/old-kea-dhcp4.log',
		'a value that is gone': has => delete has['match-client-id'],
		'another one of a subnet': has => has.subnet4[0].pools[0].pool = '10.1.0.10 - 10.1.0.30',
		'one client less': has => has.subnet4[0].reservations = [],
		'one client more': has => push(has.subnet4[0].reservations, { 'hw-address': '02:00:00:00:00:02', 'ip-address': '10.1.0.6' }),
		'one subnet more': has => push(has.subnet4, { id: 2, subnet: '10.2.0.0/24' }),
		'one option more': has => push(has['option-data'], { name: 'routers', data: '10.1.0.1' }),
		'nothing at all': has => map(keys(has), name => delete has[name])
	})
		equal(pairing.runs_file(file, runs(change)), false, what);

	ok(!pairing.runs_file(file, {}));

	// Kea says nothing of a value that is the default, and of an empty text.
	for (let row in [ [ 'dhcp-socket-type', 'raw', 'udp' ], [ 'outbound-interface', 'same-as-inbound', 'use-routing' ], [ 'service-sockets-require-all', false, true ] ])
		for (let i in [ 1, 2 ]) {
			let with_it = { Dhcp4: { 'interfaces-config': { interfaces: [ 'lan' ], [row[0]]: row[i] } } };

			equal([ row[0], i, pairing.runs_file(with_it, { Dhcp4: { 'interfaces-config': { interfaces: [ 'lan' ], 're-detect': true } } }) ], [ row[0], i, i == 1 ]);
		}

	// Kea says nothing of the time between tries when it makes none, and tells both of them
	// otherwise (measured with 3.0.4).
	let sockets = (retries, wait) => ({ Dhcp4: { 'interfaces-config': { interfaces: [],
		...(retries != null ? { 'service-sockets-max-retries': retries } : {}), ...(wait != null ? { 'service-sockets-retry-wait-time': wait } : {}) } } });

	for (let row in [ [ sockets(0), sockets(), true ], [ sockets(null, 5000), sockets(), true ], [ sockets(0, 500), sockets(), true ],
	                  [ sockets(5), sockets(), false ], [ sockets(5, 500), sockets(), false ],
	                  [ sockets(5, 500), sockets(5, 5000), false ], [ sockets(null, 500), sockets(5, 5000), false ] ])
		equal([ row[0], row[1], pairing.runs_file(row[0], row[1]) ], row);

	// Kea has a timer only where its configuration does, and tells it in each subnet inside then.
	let timers = (server, network, subnet) => ({ Dhcp4: { ...(server ?? {}), 'shared-networks': [ { name: 'N', ...(network ?? {}),
		subnet4: [ { id: 1, subnet: '10.1.0.0/24', ...(subnet ?? {}) } ] } ] } });
	let renew = { 'renew-timer': 900 }, rebind = { 'rebind-timer': 1800 };

	for (let row in [ [ timers(), timers(renew, renew, renew), false ], [ timers(), timers({}, {}, rebind), false ], [ timers(renew), timers({ ...renew, ...rebind }, renew, renew), false ],
	                  [ timers(renew), timers(renew, renew, renew), true ], [ timers({}, rebind), timers({}, rebind, rebind), true ],
	                  [ timers(renew), timers(renew, renew, { 'renew-timer': 901 }), false ], [ timers(renew), timers(), false ] ])
		equal([ row[0], row[1], pairing.runs_file(row[0], row[1]) ], row);

	equal(pairing.runs_file({ Dhcp4: { 'boot-file-name': '' } }, { Dhcp4: { 'boot-file-name': 'x' } }), false);
	equal(pairing.runs_file({ Dhcp4: { 'boot-file-name': '' } }, { Dhcp4: { authoritative: false } }), true);

	// Kea turns that off by itself.
	equal(pairing.runs_file({ Dhcp4: { 'dhcp-queue-control': { 'enable-queue': true } } }, { Dhcp4: { 'dhcp-queue-control': { 'enable-queue': false } } }), true);
});

test('a change in one of two subnets waits when Kea gets a configuration by another way', () => {
	let file = (node, first, second) => jsonc.stringify({ Dhcp4: { ...jsonc.parse(kea_file(node, 150)).config.Dhcp4,
		subnet4: [ { id: 1, subnet: '10.0.0.0/24', ...first }, { id: 2, subnet: '10.2.0.0/24', ...second } ] } });
	let timer = { 'renew-timer': 900 };

	for (let row in [ [ [ timer, {} ], [ timer, timer ] ], [ [ timer, timer ], [ timer, {} ] ], [ [ timer, {} ], [ {}, timer ] ] ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, file(one, ...row[0]));
		apply(one);
		rounds(one, two, 3);

		let before = fs.readfile(two.file);

		equal([ one.memory.words.dhcp4.state, before ], [ 'runs', file(two, ...row[0]) ]);
		now += 20;
		save(one, file(one, ...row[1]));
		now += 10;
		step(one);
		now += 10;

		// As by "config-set", with another lifetime
		one.loaded = now;
		one.read_at = one.clock;
		one.seen = replace(file(one, ...row[0]), '150', '260');

		for (let i = 0; i < 4; i++, now += 5)
			rounds(one, two, 1);

		equal([ one.memory.words.dhcp4.state, fs.readfile(two.file) == before, fs.readfile(one.file) ],
			[ 'written', true, file(one, ...row[1]) ], sprintf('%J', row));
		now += 10;
		one.read();
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, fs.readfile(two.file) ], [ 'runs', file(two, ...row[1]) ], sprintf('%J', row));
	}
});

test('a reading of which nobody can tell what it was does not apply a change', () => {
	for (let what in [ 'no copy', 'no answer' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let command = one.env.command;

		now += 20;
		save(one, kea_file(one, 240));
		now += 10;
		step(one);

		// As after an update with a change that waits
		if (what == 'no copy')
			pairing.forget_running(one.ctx);
		else
			one.env.command = (name, order) => order.command == 'config-get' ? null : command(name, order);

		now += 10;
		one.loaded = now;
		one.read_at = one.clock;
		one.seen = kea_file(one, 260);
		now += 5;
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ], what);

		// It is asked again.
		one.env.command = command;
		apply(one);
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 240 ], what);
	}
});

test('the time a file had elsewhere does not matter', () => {
	for (let ahead in [ -100000, 30, 100000 ])
		for (let mode in [ 'start', 'read' ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let changed = now += 20;

			// As by "scp -p" from a system with another clock
			fs.writefile(one.file, kea_file(one, 240));
			system(`touch -d @${now + ahead} ${one.file}`);
			one.env.changed = () => changed;
			now += 2;
			step(one);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ], `${mode}, ${ahead} seconds ahead`);
			one.clock = 60;
			step(one);
			now += 10;
			one[mode]();
			now += 5;
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 240 ], `${mode}, ${ahead} seconds ahead`);
		}
});

test('a file that was saved before a clock was set of which nobody knows is read once Kea is started again', () => {
	// By how much the clock is ahead of the file at the time Kea is started
	for (let by in [ -5000, -40 ])
		for (let later in [ 0, 60 ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];

			now += 20;
			save(one, kea_file(one, 240));
			now += 5;

			// Set while the service was not there, whose notes are lost
			one.clock = by;
			fs.unlink(pairing.seen_file(one.ctx));
			one.memory = pairing.load_memory(one.ctx);
			step(one);
			now += 4;
			one.clock += later;
			step(one);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 100 ], `${by}, ${later}`);
			now += 4;
			one.start();
			now += 1;
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 240 ], `${by}, ${later}`);

			// What is saved now is not.
			now += 4;
			save(one, kea_file(one, 241));
			rounds(one, two, 3);
			equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 240 ], `${by}, ${later}`);
		}
});

test('what procd has of a file is that of the first process after a request, and not of a later one', () => {
	// Somebody else has Kea started with another file, soon after an Apply or
	// later, and puts the former one back.
	for (let after in [ 3, 5, 9, 20 ])
		for (let looks in [ true, false ]) {
			let nodes = joined6(), one = nodes[0], two = nodes[1];
			let what = `${after} seconds after it, ${looks ? 'seen' : 'not seen'}`;

			now += 20;
			save(two, kea_file(two, 304));
			apply(two);
			rounds(one, two, 3);

			let applied = fs.readfile(two.file);

			now += after;
			save(two, kea_file(two, 305));
			two.start();

			if (looks)
				rounds(one, two, 3);

			now += 20;
			save(two, applied);
			one.up = false;
			equal(pairing.apply_objection(two.env), 'partner-away', what);

			// After a crash nobody knows either.
			now += looks ? 5 : 0;
			two.start();
			equal(pairing.apply_objection(two.env), 'partner-away', what + ', after a crash');
			two.asked = null;
			equal(pairing.apply_objection(two.env), 'partner-away', what + ', without the note');

			// An Apply that has nothing to do for it shows that procd has it.
			now += 5;
			two.asked = { at: now, sig: config.revision(two.file) };

			for (let ago in [ 1, 6, 9 ]) {
				now = two.asked.at + ago;
				equal(pairing.apply_objection(two.env), 'partner-away', `${what}, ${ago} seconds after the next one`);
			}

			now = two.asked.at + 10;
			equal(pairing.apply_objection(two.env), null, what + ', ten seconds after the next one');
		}

	// Started again after a crash, with the file it had
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	now += 5;
	two.start();
	one.up = false;
	equal(pairing.apply_objection(two.env), null);
});

// A node has saved a change, and the other one applied a later one with which
// Kea of the first does not come up.
function crossed(change) {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let reload = one.env.reload;

	// A file that is put back has the time of that.
	one.env.reload = () => {
		if (one.memory.trial?.restoring)
			system(`touch -d @${now} ${one.file}`);

		return reload();
	};
	edit(one, '// as it runs\n' + kea_file(one, 110));
	apply(one);
	rounds(one, two, 3);
	one.link = two.link = false;
	change(one, two);
	edit(two, kea_file(two, 200));
	apply(two);
	step(two);
	one.crashes = 200;
	one.link = two.link = true;

	return nodes;
}

test('a node goes back to what Kea ran with, not to a change that was saved', () => {
	for (let looked in [ true, false ]) {
		let nodes = crossed(node => {
			edit(node, kea_file(node, 189));

			if (looked)
				step(node);
		}), one = nodes[0], two = nodes[1];

		rounds(one, two, 4);
		equal([ fs.readfile(one.file), one.seen, one.up ], [ '// as it runs\n' + kea_file(one, 110), fs.readfile(one.file), true ]);
		equal([ lease_of(two), codes(verdict(two)) ], [ 200, [ 'one:dhcp4:does-not-run:bad' ] ]);

		// The change is where it can be found, and is told of once.
		let lost = verdict(one).lost;

		equal([ length(lost), lost[0].by ], [ 1, 'two' ]);
		equal(json(fs.readfile(`${one.ctx.backup_dir}/kea-dhcp4.${lost[0].backup}.conf`)).Dhcp4['valid-lifetime'], 189);

		one.crashes = null;
		edit(two, kea_file(two, 201));
		apply(two);
		rounds(one, two, 3);
		equal([ lease_of(one), length(verdict(one).lost), verdict(one).level ], [ 201, 1, 'ok' ]);
	}
});

test('a node does not go back to a file of which nobody can tell whether Kea has read it', () => {
	let nodes = crossed(node => {
		// Saved in the second of a reload from elsewhere, which had another one
		now += 20;
		edit(node, kea_file(node, 188));
		node.read();
		save(node, kea_file(node, 189));
	}), one = nodes[0], two = nodes[1];

	carry(two, one);
	rounds(one, two, 4);
	equal([ fs.readfile(one.file), one.up, lease_of(two) ], [ '// as it runs\n' + kea_file(one, 110), true, 200 ]);
	equal(length(verdict(one).lost), 1);
});

test('a version comes in after an update with the note of 0.17.0, which left no copy', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	send(one, two, 200);
	rounds(one, two, 3);
	two.loaded = two.started = fs.stat(two.file).mtime;
	two.asked = { at: two.loaded, sig: replace(config.revision(two.file), /:[0-9a-f]+$/, '') };
	now += 100;
	two.memory = pairing.load_memory(two.ctx);
	two.memory.loaded = {};
	pairing.forget_running(two.ctx);
	edit(one, kea_file(one, 300));
	apply(one);
	step(one);
	carry(one, two);
	step(two);
	equal([ lease_of(two), two.memory.words.dhcp4.state ], [ 300, 'runs' ]);
});

test('a node without a copy of what Kea runs with says that its own change is no valid one', () => {
	let nodes = crossed(node => {
		pairing.forget_running(node.ctx);
		now += 20;
		save(node, 'SYNTHETIC');
	}), one = nodes[0], two = nodes[1];

	carry(two, one);
	step(one);
	equal([ one.memory.words.dhcp4.code, fs.readfile(one.file) ], [ 'unapplied-invalid', 'SYNTHETIC' ]);
});

test('a node without a copy of what Kea runs with does not try a version when nobody can tell what that is', () => {
	// A reload from elsewhere within the second of the change
	let nodes = crossed(node => {
		pairing.forget_running(node.ctx);
		now += 20;
		save(node, kea_file(node, 188));
		node.read();
		save(node, kea_file(node, 189));
	}), one = nodes[0], two = nodes[1];
	let ran = () => json(one.seen).Dhcp4['valid-lifetime'];

	carry(two, one);
	rounds(one, two, 4);
	equal([ lease_of(one), ran(), one.memory.words.dhcp4.code ], [ 189, 188, 'unapplied' ]);

	// Applied, it is known.
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(one), ran(), one.up, lease_of(two), codes(verdict(two)) ],
		[ 189, 189, true, 200, [ 'one:dhcp4:does-not-run:bad' ] ]);
});

test('the copy of what Kea runs with is not one of a change that came while it was made', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let hash = one.env.hash, copy = fs.dirname(one.ctx.lock_file) + '/running-dhcp4';

	edit(one, kea_file(one, 110));
	apply(one);

	// Between the look at the file and the copy
	one.env.hash = name => {
		if (one.memory.loaded.dhcp4?.sig != config.revision(one.file) && lease_of(one) == 110)
			edit(one, kea_file(one, 189));

		return hash(name);
	};
	step(one);
	equal(lease_of(one), 189);
	equal(fs.readfile(copy), null);
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, fs.readfile(copy) ], [ 'written', null ]);

	apply(one);
	rounds(one, two, 3);
	equal([ one.memory.words.dhcp4.state, fs.readfile(copy) ], [ 'runs', fs.readfile(one.file) ]);
});

test('a node that was ended while it went back does so at the next start', () => {
	let nodes = crossed(node => {
		edit(node, kea_file(node, 189));
		step(node);
	}), one = nodes[0], two = nodes[1];
	let reload = one.env.reload;

	one.env.reload = () => {
		if (one.memory.trial?.restoring)
			die('the power is gone');

		return reload();
	};
	carry(two, one);

	let ended = false;

	try {
		step(one);
	}
	catch (e) {
		ended = e.message == 'the power is gone';
	}

	ok(ended);
	one.env.reload = reload;

	// The copy in the memory of the system is lost with it.
	pairing.forget_running(one.ctx);
	fs.unlink(pairing.seen_file(one.ctx));
	one.memory = pairing.load_memory(one.ctx);
	rounds(one, two, 4);
	equal([ fs.readfile(one.file), one.seen, one.up, lease_of(two) ],
		[ '// as it runs\n' + kea_file(one, 110), fs.readfile(one.file), true, 200 ]);
	equal(length(verdict(one).lost), 1);
});

test('a node does not try a version when it does not know what to go back to', () => {
	let nodes = crossed(node => {
		edit(node, kea_file(node, 189));
		step(node);
	}), one = nodes[0], two = nodes[1];

	// As after an update with a change that waits
	pairing.forget_running(one.ctx);
	rounds(one, two, 3);
	equal([ lease_of(one), one.memory.words.dhcp4.code, codes(verdict(two)) ], [ 189, 'unapplied', [ 'one:dhcp4:unapplied:wait' ] ]);

	// Applied, it is what Kea runs with.
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(one), one.up, lease_of(two), codes(verdict(two)) ], [ 189, true, 200, [ 'one:dhcp4:does-not-run:bad' ] ]);
});

test('a node that goes back to its file does not take that for a new change', () => {
	// The change was applied, and nobody looked before the later one came.
	let nodes = crossed(node => {
		edit(node, kea_file(node, 189));
		apply(node);
	}), one = nodes[0], two = nodes[1];

	carry(two, one);
	rounds(one, two, 4);
	equal([ lease_of(one), one.up, lease_of(two), codes(verdict(two)) ], [ 189, true, 200, [ 'one:dhcp4:does-not-run:bad' ] ]);
	equal([ verdict(one).lost, verdict(two).lost ], [ [], [] ]);
});

// "Revert" on the pages, see changes.uc: the file is again what Kea runs with, and
// it is noted that this is no edit of now
function take_back(node, content) {
	let from = config.revision(node.file);

	fs.writefile(node.file + '.b', content);
	node.back = { dhcp4: { from, to: config.revision(node.file + '.b') } };
	fs.unlink(node.file + '.b');
	edit(node, content);
}

test('a change that is taken back does not undo what the partner changed meanwhile', () => {
	let both = nodes => [ lease_of(nodes[0]), lease_of(nodes[1]), verdict(nodes[0]).level ];
	let waits = then => {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, kea_file(one, 200));
		rounds(one, two, 2);
		now += 90;
		edit(two, kea_file(two, 300));
		then(nodes, one, two);
		rounds(one, two, 4);

		return nodes;
	};

	// Kea on two starts high availability, so one does not take its file yet.
	equal(both(waits((nodes, one, two) => {
		apply(two);
		two.starting = true;
		rounds(one, two, 2);
		take_back(one, kea_file(one, 100));
		rounds(one, two, 1);
		two.starting = false;
	})), [ 300, 300, 'ok' ]);

	// The change of two waits itself.
	let nodes = waits((nodes, one, two) => {
		rounds(one, two, 2);
		take_back(one, kea_file(one, 100));
	});

	equal([ lease_of(nodes[1]), codes(verdict(nodes[1])) ], [ 300, [ 'two:dhcp4:not-applied:wait' ] ]);

	// What two changed is still on its way when one takes its own back.
	equal(both(waits((nodes, one, two) => {
		apply(two);
		step(two);
		step(two);
		take_back(one, kea_file(one, 100));
		step(one);
	})), [ 300, 300, 'ok' ]);

	// The same contents as an edit that is meant are later than those of two.
	equal(both(waits((nodes, one, two) => {
		apply(two);
		two.starting = true;
		rounds(one, two, 2);
		edit(one, kea_file(one, 100));
		apply(one);
		two.starting = false;
	})), [ 100, 100, 'ok' ]);

	// So is one that comes after a change that was taken back.
	equal(both(waits((nodes, one, two) => {
		take_back(one, kea_file(one, 100));
		step(one);
		edit(one, kea_file(one, 200));
		step(one);
		apply(two);
		step(two);
		now += 30;
		edit(one, kea_file(one, 100));
		apply(one);
	})), [ 100, 100, 'ok' ]);

	// With nothing on two, both have the former one.
	nodes = joined();
	edit(nodes[0], kea_file(nodes[0], 200));
	rounds(nodes[0], nodes[1], 2);
	take_back(nodes[0], kea_file(nodes[0], 100));
	rounds(nodes[0], nodes[1], 3);
	equal(both(nodes), [ 100, 100, 'ok' ]);
	edit(nodes[1], kea_file(nodes[1], 300));
	apply(nodes[1]);
	rounds(nodes[0], nodes[1], 4);
	equal(both(nodes), [ 300, 300, 'ok' ]);
});

test('nor does it when a clock was ahead before, and the version is of a time to come', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.clock = two.clock = 86400;
	edit(one, kea_file(one, 150));
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(two), verdict(one).level ], [ 150, 'ok' ]);
	one.clock = two.clock = 0;
	rounds(one, two, 2);

	// Twice without a link, so that the second version has two times in it
	for (let n in [ 200, 400 ]) {
		let was = lease_of(one);

		one.link = two.link = false;
		now += 10;
		edit(one, kea_file(one, n));
		step(one);
		now += 10;
		edit(two, kea_file(two, n + 100));
		apply(two);
		step(two);
		now += 10;
		take_back(one, kea_file(one, was));
		step(one);
		one.link = two.link = true;
		rounds(one, two, 6);
		equal([ lease_of(one), lease_of(two), verdict(one).level ], [ n + 100, n + 100, 'ok' ]);
	}
});

// Who takes back what is no change of this node, or no longer the last one, makes an
// edit of now: a note of what was taken back is good for that very change only.
test('a note of another change does not make an edit an earlier one', () => {
	let later = (one, two, content) => {
		one.link = two.link = false;
		now += 10;
		edit(two, kea_file(two, 300));
		apply(two);
		step(two);
		now += 10;
		content();
		apply(one);
		step(one);
		one.link = two.link = true;
		rounds(one, two, 6);

		return [ lease_of(one), lease_of(two), verdict(one).level ];
	};

	// The version is one of two.
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 4);
	equal(lease_of(one), 200);
	equal(later(one, two, () => take_back(one, kea_file(one, 100))), [ 100, 100, 'ok' ]);

	// The change that was taken back is not the last one of one.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	edit(one, kea_file(one, 200));
	step(one);
	take_back(one, kea_file(one, 100));
	step(one);
	edit(one, kea_file(one, 250));
	step(one);
	equal(later(one, two, () => edit(one, kea_file(one, 100))), [ 100, 100, 'ok' ]);
});

test('a switch that is taken back does not undo what the partner switched meanwhile', () => {
	// "else": a note of another change of the switches, "since": it left others behind
	for (let noted in [ true, false, 'else', 'since' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let at = {};
		let flip = (node, name) => {
			node.services = { ...node.services, [name]: !node.services[name] };
			at[node.name] = ++now;
		};

		one.installed = two.installed = [ 'dhcp6', 'ctrl_agent' ];

		for (let node in nodes) {
			let name = node.name;

			at[name] = now;
			node.env.services_time = () => at[name];
		}

		rounds(one, two, 2);
		flip(one, 'dhcp6');
		step(one);
		now += 9;
		flip(two, 'ctrl_agent');
		apply(two);
		step(two);
		now += 9;

		let from = one.services;

		flip(one, 'dhcp6');

		if (noted)
			one.back = { services: { from: noted == 'else' ? { ...from, dhcp_ddns: !from.dhcp_ddns } : from,
				to: noted == 'since' ? { ...one.services, dhcp_ddns: !one.services.dhcp_ddns } : one.services } };

		step(one);
		rounds(one, two, 4);
		equal([ one.services.ctrl_agent, two.services.ctrl_agent, one.services.dhcp6 ], [ noted == true, noted == true, false ]);
	}
});

test('a change that is taken back after the clock was set back is of now', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// The clock of one is ahead for its change, and right when that is taken back.
	one.clock = 100;
	edit(one, kea_file(one, 200));
	rounds(one, two, 2);

	// Somebody makes the same change on two: that is the same version.
	edit(two, kea_file(two, 200));
	step(two);
	one.link = two.link = false;
	one.clock = 0;
	now += 10;
	take_back(one, kea_file(one, 100));
	step(one);
	now += 10;
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	one.link = two.link = true;
	rounds(one, two, 6);
	equal([ lease_of(one), lease_of(two), verdict(one).level ], [ 300, 300, 'ok' ]);
});

test('a note of what was taken back is not for the edit after that', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	step(one);
	one.link = two.link = false;
	now += 10;
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	now += 10;

	// Both before the service looked
	take_back(one, kea_file(one, 100));
	edit(one, kea_file(one, 250));
	apply(one);
	step(one);
	one.link = two.link = true;
	rounds(one, two, 6);
	equal([ lease_of(one), lease_of(two), verdict(one).level ], [ 250, 250, 'ok' ]);
});

// The partner has made the same change, and applied it there. It was only saved on this
// node, so there is nothing of it to undo on the other one.
test('a change that runs on the partner is not undone by taking it back where it was only saved', () => {
	let both = (one, two) => [ lease_of(one), lease_of(two), jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], codes(verdict(one)),
		length(verdict(one).lost), length(verdict(two).lost) ];

	// "unheard": two had not heard of the change of one, and the version is one of two.
	for (let how in [ 'applied', 'unheard', 'saved', 'saved, unheard', 'away' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let unheard = index(how, 'unheard') >= 0, applied = index(how, 'saved') < 0;

		one.link = two.link = !unheard;
		edit(one, kea_file(one, 200));

		if (unheard)
			step(one);
		else
			rounds(one, two, 2);

		now += 60;
		edit(two, kea_file(two, 200));

		if (applied)
			apply(two);

		step(two);
		step(two);
		one.link = two.link = true;
		rounds(one, two, 3);
		equal([ one.memory.known.dhcp4.author, codes(verdict(one)) ], [ (unheard ? two : one).memory.self,
			applied ? [ 'one:dhcp4:not-applied:wait' ] : [ 'one:dhcp4:not-applied:wait', 'two:dhcp4:not-applied:wait' ] ], how);
		now += 60;

		if (how == 'away') {
			// The partner cannot stand in, so one goes on with the file it runs with for now.
			one.link = two.link = false;
			take_back(one, kea_file(one, 100));
			step(one);
			step(one);
			equal([ lease_of(one), one.memory.words.dhcp4.state ], [ 100, 'waits' ]);

			// A later change of two counts, as always.
			now += 60;
			edit(two, kea_file(two, 300));
			apply(two);
			step(two);
			one.link = two.link = true;
			rounds(one, two, 4);
			equal(both(one, two), [ 300, 300, 300, [], 0, 0 ], how);
			continue;
		}

		take_back(one, kea_file(one, 100));
		rounds(one, two, 4);
		// What two had saved as well, on top of what it knew, is told as replaced.
		equal(both(one, two), applied ? [ 200, 200, 200, [], 0, 0 ] :
			[ 100, 100, 100, [], 1, 1 ], how);
	}

	// With a version of two that one had in force it is an edit like any other.
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 4);
	equal(both(one, two), [ 200, 200, 200, [], 0, 0 ]);
	take_back(one, kea_file(one, 100));
	apply(one);
	rounds(one, two, 4);
	equal(both(one, two), [ 100, 100, 100, [], 0, 0 ]);

	// Kea does not come up with it: the node goes back to its file, and that is no edit.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	edit(one, kea_file(one, 200));
	rounds(one, two, 2);
	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 3);
	one.crashes = 200;
	take_back(one, kea_file(one, 100));
	rounds(one, two, 5);
	equal(both(one, two), [ 100, 200, 100, [ 'one:dhcp4:does-not-run:bad' ], 0, 0 ]);
});

// Both make the same change, "first" before the other one, and only one applies it. Returns
// what lets them hear of each other. An "old" one has 0.17.4, which does not say who made it.
function applied_on_one(nodes, first, old) {
	let one = nodes[0], two = nodes[1];
	let hear = times => {
		for (let i = 0; i < times; i++) {
			step(one);
			carry(one, two);

			if (old) {
				let file = pairing.shared_file(two.ctx);

				fs.writefile(file, replace(fs.readfile(file), /"made": (true|false), /g, ''));
			}

			step(two);
			carry(two, one);
		}
	};

	hear(1);

	for (let node in (first == 'one' ? [ one, two ] : [ two, one ])) {
		now += 60;
		edit(node, kea_file(node, 200));
		hear(1);
	}

	apply(one);
	hear(3);
	now += 60;

	return hear;
}

test('a change that a partner with 0.17.4 made and applied is not undone, nor one with a socket that was missing before', () => {
	for (let how in [ 'old', 'upgraded', 'sockets', 'sockets, two first' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		if (index(how, 'sockets') == 0) {
			one.deaf = 'failed';
			one.errors = [ 'socket 17: no address on br-guest' ];
		}

		let hear = applied_on_one(nodes, index(how, 'two') < 0 ? 'one' : 'two', how == 'old');

		equal([ how, one.memory.words.dhcp4.state, two.memory.words.dhcp4.state ], [ how, index(how, 'sockets') < 0 ? 'runs' : 'failed', 'written' ]);

		// What 0.17.4 left has none of this.
		if (how == 'upgraded') {
			let file = pairing.memory_file(one.ctx), left = json(fs.readfile(file));

			delete left.ran;
			delete left.known.dhcp4.made;
			delete left.known.dhcp4.instead;
			fs.writefile(file, sprintf('%J', left));
			one.memory = pairing.load_memory(one.ctx);
			hear(2);
		}

		take_back(two, kea_file(two, 100));
		hear(5);
		equal([ how, lease_of(one), lease_of(two), jsonc.parse(two.seen).config.Dhcp4['valid-lifetime'],
			length(verdict(one).lost), length(verdict(two).lost) ], [ how, 200, 200, 200, 0, 0 ]);
	}
});

// The partner cannot know of the applied change when it had changed its own once more.
test('an applied change that goes with one that the partner takes back is told', () => {
	for (let first in [ 'one', 'two' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let hear = applied_on_one(nodes, first);

		edit(two, kea_file(two, 250));
		hear(2);
		equal([ first, lease_of(one), lease_of(two), length(verdict(one).lost) ], [ first, 200, 250, 0 ]);
		now += 60;
		take_back(two, kea_file(two, 100));
		hear(5);

		let lost = verdict(one).lost;

		equal([ first, lease_of(one), lease_of(two), map(lost, entry => `${entry.node}:${entry.item}:${entry.by}`) ], [ first, 100, 100, [ 'one:dhcp4:two' ] ]);
		ok(index(fs.readfile(`${one.ctx.backup_dir}/kea-dhcp4.${lost[0].backup}.conf`), '200') >= 0);
	}

	// One more change on top of it is an edit like any other, and so is that of before
	// once the change was in force on both nodes.
	for (let how in [ [ 'one', false, 250 ], [ 'two', false, 250 ], [ 'one', true, 250 ], [ 'two', true, 250 ], [ 'one', true, 100 ], [ 'two', true, 100 ] ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let hear = applied_on_one(nodes, how[0]);

		if (how[1]) {
			apply(two);
			hear(3);
		}

		edit(two, kea_file(two, how[2]));
		apply(two);
		hear(5);
		equal([ how, lease_of(one), lease_of(two), length(verdict(one).lost), length(verdict(two).lost) ], [ how, how[2], how[2], 0, 0 ]);
	}
});

// One saved something else for a while. The text of before is no change of its own then.
test('a node that came back to what it ran with has not made that change', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	for (let made in [ true, false ]) {
		edit(one, kea_file(one, made ? 150 : 100));
		step(one);
		step(one);
		equal([ lease_of(one), one.memory.words.dhcp4.made ], [ made ? 150 : 100, made ]);
	}

	nodes = joined();
	one = nodes[0];
	two = nodes[1];

	edit(one, kea_file(one, 150));
	rounds(one, two, 1);
	now += 60;
	edit(two, kea_file(two, 200));
	rounds(one, two, 1);
	now += 60;
	take_back(one, kea_file(one, 100));
	rounds(one, two, 1);
	// That is known also after a restart of the service.
	one.memory = pairing.load_memory(one.ctx);
	apply(two);
	step(two);
	carry(two, one);
	edit(two, kea_file(two, 100));
	rounds(two, one, 3);
	equal([ one.memory.words.dhcp4.state, one.memory.words.dhcp4.made, two.memory.words.dhcp4.state ], [ 'runs', false, 'written' ]);
	take_back(two, kea_file(two, 200));
	rounds(two, one, 5);
	equal([ lease_of(one), lease_of(two), jsonc.parse(two.seen).config.Dhcp4['valid-lifetime'] ], [ 200, 200, 200 ]);

	// It has, when it ran with another one since, be it with a socket that is missing.
	one = joined()[0];
	one.deaf = 'failed';
	one.errors = [ 'socket 17: no address on br-guest' ];
	step(one);

	for (let lease in [ 200, 100 ]) {
		edit(one, kea_file(one, lease));
		apply(one);
		step(one);
		step(one);
		equal([ lease, one.memory.words.dhcp4.old, one.memory.words.dhcp4.made ], [ lease, true, true ]);
	}
});

// procd starts a daemon at the first one, and leaves it alone at the second.
test('a daemon that was told twice to read its file, and started at the first time, has it', () => {
	let one = joined()[0];

	edit(one, kea_file(one, 200));
	one.start();
	one.asked = { at: now + 1, since: now, sig: config.revision(one.file) };
	now++;
	// Nothing is known of the process of before.
	one.memory.loaded = {};
	fs.unlink(pairing.seen_file(one.ctx));
	one.memory = pairing.load_memory(one.ctx);
	// Like the control agent, it cannot be asked when it read a file.
	one.env.status = () => ({ reachable: false, reason: 'no-control-socket' });
	step(one);
	equal(one.memory.words.dhcp4.state, 'runs');
});

test('a switch that runs on the partner is not undone by taking it back where it was only saved', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let at = {};
	let flip = node => {
		node.services = { ...node.services, ctrl_agent: !node.services.ctrl_agent };
		at[node.name] = ++now;
	};

	one.installed = two.installed = [ 'ctrl_agent' ];

	for (let node in nodes) {
		let name = node.name;

		at[name] = now;
		node.env.services_time = () => at[name];
	}

	rounds(one, two, 2);
	flip(one);
	rounds(one, two, 2);
	now += 9;
	flip(two);
	apply(two);
	rounds(one, two, 2);

	let from = one.services;

	flip(one);
	one.back = { services: { from, to: one.services } };
	rounds(one, two, 4);
	equal([ one.services.ctrl_agent, two.services.ctrl_agent, one.running, verdict(one).level ], [ true, true, [ 'ctrl_agent' ], 'ok' ]);
});

// The partner runs the version that is taken back, but it never left it: nobody made that
// change there.
test('what is taken back stays so when the partner only has the configuration of before', () => {
	let has = (one, two) => [ lease_of(one), jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], lease_of(two) ];

	for (let how in [ 'refused', 'away', 'at once' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		if (how == 'refused')
			two.crashes = 200;

		one.link = two.link = how != 'away';
		now += 60;
		edit(one, kea_file(one, 200));
		apply(one);

		if (how != 'at once') {
			rounds(one, two, 4);
			now += 60;
		}

		edit(one, kea_file(one, 100));
		rounds(one, two, how == 'at once' ? 1 : 3);
		now += 20;
		take_back(one, kea_file(one, 200));
		rounds(one, two, 4);
		one.link = two.link = true;
		rounds(one, two, 5);
		equal(has(one, two), [ 200, 200, how == 'refused' ? 100 : 200 ], how);
	}

	// The partner made it once, and did not hear that this node had it as well.
	let first = joined(), late = first[1];

	edit(late, kea_file(late, 150));
	apply(late);
	step(late);
	carry(late, first[0]);
	step(first[0]);
	step(first[0]);
	equal(has(first[0], late), [ 150, 150, 150 ]);
	now += 60;
	edit(first[0], kea_file(first[0], 200));
	apply(first[0]);
	step(first[0]);
	now += 60;
	edit(first[0], kea_file(first[0], 150));
	rounds(first[0], late, 3);
	now += 20;
	take_back(first[0], kea_file(first[0], 200));
	rounds(first[0], late, 5);
	equal(has(first[0], late), [ 200, 200, 200 ]);

	// Daemons that the partner does not have, by the switch and by the file
	for (let daemon in [ 'dhcp6', 'ctrl_agent' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let at = {};
		let set = on => {
			one.services = { ...one.services, [daemon]: on };
			at.one = ++now;
		};

		for (let node in nodes) {
			let name = node.name;

			at[name] = now;
			node.env.services_time = () => at[name];
		}

		one.installed = [ daemon ];
		set(true);
		apply(one);
		rounds(one, two, 4);
		now += 60;

		let on = one.services;

		set(false);
		rounds(one, two, 3);
		one.back = { services: { from: one.services, to: on } };
		set(true);

		let reloads = one.reloads;

		rounds(one, two, 5);
		equal([ one.services[daemon], one.running, one.reloads - reloads ], [ true, [ daemon ], 0 ], daemon);
	}

	let nodes = joined(), one = nodes[0], two = nodes[1];
	let file = config.path(one.ctx, 'ctrl_agent');
	let agent = port => jsonc.stringify({ 'Control-agent': { 'http-host': '127.0.0.1', 'http-port': port } });
	let write = port => {
		fs.writefile(file + '.t', agent(port));
		fs.rename(file + '.t', file);
		system(`touch -d @${now} ${file}`);
	};

	one.installed = [ 'ctrl_agent' ];
	one.services = { ...one.services, ctrl_agent: true };
	write(8000);
	apply(one);
	rounds(one, two, 4);
	now += 60;
	write(9000);
	rounds(one, two, 3);

	let from = config.revision(file), reloads = one.reloads;

	now += 30;
	write(8000);
	one.back = { ctrl_agent: { from, to: config.revision(file) } };
	rounds(one, two, 5);
	equal([ jsonc.parse(fs.readfile(file)).config['Control-agent']['http-port'], one.reloads - reloads ], [ 8000, 0 ]);
});

// The note of the pages is good for ten minutes, and a node may have to wait for longer.
test('what is taken back is of the same time however long the partner is away', () => {
	for (let same in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		edit(one, kea_file(one, 200));
		rounds(one, two, 2);
		now += 60;
		edit(two, kea_file(two, same ? 200 : 300));
		apply(two);
		step(two);
		step(two);
		carry(two, one);
		one.link = two.link = two.up = false;
		step(one);
		now += 30;
		take_back(one, kea_file(one, 100));
		step(one);
		step(one);
		one.back = null;

		// Also when the service starts again
		one.memory = pairing.load_memory(one.ctx);

		for (let i = 0; i < 30; i++) {
			now += 30;
			step(one);
		}

		equal([ lease_of(one), one.memory.words.dhcp4.state ], [ 100, 'waits' ]);
		two.up = one.link = two.link = true;
		rounds(one, two, 6);
		// The change that gave way to the later one is told, though it was taken back since.
		equal([ lease_of(one), lease_of(two), verdict(one).level, length(verdict(one).lost) ],
			same ? [ 200, 200, 'ok', 0 ] : [ 300, 300, 'ok', 1 ]);
	}
});

test('a change that the partner has just applied is not undone while its servers find each other', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	rounds(one, two, 2);
	now += 60;
	edit(two, kea_file(two, 200));
	two.starting = true;
	apply(two);
	rounds(one, two, 2);
	equal([ two.memory.words.dhcp4.state, two.memory.words.dhcp4.made ], [ 'starting', true ]);
	take_back(one, kea_file(one, 100));
	step(one);
	carry(one, two);
	equal([ lease_of(one), one.memory.words.dhcp4.state ], [ 100, 'waits' ]);
	two.starting = false;
	rounds(one, two, 5);
	equal([ lease_of(one), lease_of(two), verdict(one).level, two.memory.words.dhcp4.made ], [ 200, 200, 'ok', false ]);

	// With one more change on top of it nobody can tell on this node, and the other one says what it lost.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	edit(one, kea_file(one, 200));
	rounds(one, two, 2);
	now += 60;
	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 3);
	now += 60;
	edit(one, kea_file(one, 210));
	rounds(one, two, 3);
	take_back(one, kea_file(one, 100));
	rounds(one, two, 5);
	equal([ lease_of(one), lease_of(two), map(verdict(two).lost, entry => [ entry.node, entry.item, entry.by, entry.backup != '' ]) ],
		[ 100, 100, [ [ 'two', 'dhcp4', 'one', true ] ] ]);

	// Once both run with a change it is that of both, and a later one replaces it without a word.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	edit(one, kea_file(one, 200));
	rounds(one, two, 2);
	now += 60;
	edit(two, kea_file(two, 200));
	apply(two);
	rounds(one, two, 2);
	apply(one);
	rounds(one, two, 3);
	now += 60;
	edit(one, kea_file(one, 210));
	apply(one);
	rounds(one, two, 5);
	equal([ lease_of(two), length(verdict(two).lost) ], [ 210, 0 ]);
});

// Both files were applied, and changed once more before the service looked at Kea. Then
// nobody can tell whether Kea has read the later ones, and the partner has changes, too.
test('a node that cannot tell what Kea has read does not wait for that for ever', () => {
	let has = node => [ lease_of(node), lease6_of(node), jsonc.parse(node.seen).config.Dhcp4['valid-lifetime'], json(node.six.seen).Dhcp6['valid-lifetime'] ];
	let take_back6 = (node, content) => {
		let from = config.revision(node.six.file);

		fs.writefile(node.six.file + '.b', content);
		node.back = { ...(node.back ?? {}), dhcp6: { from, to: config.revision(node.six.file + '.b') } };
		fs.unlink(node.six.file + '.b');
		edit6(node, content);
	};
	let nodes = joined6(), one = nodes[0], two = nodes[1];

	now += 60;
	edit(one, kea_file(one, 200));
	edit6(one, kea_file6(one, 2000));
	apply(one);
	edit(one, kea_file(one, 210));
	edit6(one, kea_file6(one, 2100));
	rounds(one, two, 3);
	now += 20;
	edit(two, kea_file(two, 300));
	edit6(two, kea_file6(two, 3000));
	apply(two);
	rounds(one, two, 3);
	take_back(one, kea_file(one, 200));
	take_back6(one, kea_file6(one, 2000));
	rounds(one, two, 5);
	equal([ has(one), has(two), verdict(one).level ], [ [ 300, 3000, 300, 3000 ], [ 300, 3000, 300, 3000 ], 'ok' ]);

	// The partner has only saved its change for DHCPv6: that of DHCPv4 does not wait for it.
	nodes = joined6();
	one = nodes[0];
	two = nodes[1];
	now += 60;
	edit6(one, kea_file6(one, 2000));
	apply(one);
	edit6(one, kea_file6(one, 2100));
	rounds(one, two, 3);
	now += 20;
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	step(two);
	edit6(two, kea_file6(two, 3000));
	take_back6(one, kea_file6(one, 2000));
	rounds(one, two, 5);
	equal([ has(one), codes(verdict(one)) ], [ [ 300, 2000, 300, 2000 ], [ 'two:dhcp6:not-applied:wait' ] ]);
});

test('a Kea that has read its file is believed when its answer to that was lost', () => {
	// It takes longer than anybody waits for an answer, it does so at once and the answer
	// is lost all the same, or it does not do it at all.
	for (let how in [ 'late', 'at once', 'never' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let command = one.env.command;
		let told = () => length(filter(one.commands, one => one == 'config-reload'));

		one.env.command = (item, order) => {
			if (order.command != 'config-reload')
				return command(item, order);

			if (how == 'at once' && told())
				return command(item, order);

			push(one.commands, order.command);
			now += how == 'late' ? 2 : 0;

			if (how != 'never')
				one.read();

			return { error: 'no-reply' };
		};
		now += 60;
		edit(one, kea_file(one, 200));
		one.read();
		rounds(one, two, 1);
		equal([ told(), one.memory.words.dhcp4.state, lease_of(two) ], [ 1, 'written', 100 ], how);
		now += 20;
		rounds(one, two, 1);
		equal([ told(), one.memory.words.dhcp4.state ], [ 1, how == 'late' ? 'runs' : 'written' ], how);

		for (let i = 0; i < 6; i++) {
			now += 40;
			rounds(one, two, 1);
		}

		equal([ told(), one.memory.words.dhcp4.state, lease_of(two) ],
			{ late: [ 1, 'runs', 200 ], 'at once': [ 2, 'runs', 200 ], never: [ 3, 'written', 100 ] }[how], how);
	}
});

test('a change that was saved while a slow Kea came up is not applied by the service', () => {
	for (let times in [ 1, 2 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 30;
		edit(one, kea_file(one, 200));
		apply(one);

		if (times == 2)
			apply(one);

		// In the second in which Kea gets to read its file, and just before or after that
		one.loaded = now + 1;
		edit(one, kea_file(one, 300));
		rounds(one, two, 4);
		now += 60;
		rounds(one, two, 2);
		equal([ jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], lease_of(two), codes(verdict(one)) ],
			[ 200, 100, [ 'one:dhcp4:not-applied:wait' ] ], `${times}`);
		ok(!('config-reload' in one.commands), `${times}`);
	}
});

// The second Apply finds nothing to do, and procd leaves the process alone.
test('a file that is again what was applied twice goes to the partner', () => {
	for (let slow in [ false, true ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 30;
		edit(one, kea_file(one, 200));
		apply(one);
		now += 1;
		apply(one);
		save(one, kea_file(one, 300));

		if (slow)
			one.read();

		now += 8;
		take_back(one, kea_file(one, 200));
		now += 8;
		rounds(one, two, 4);

		// Kea has read the later one, and says so.
		equal([ jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], lease_of(two), codes(verdict(one)) ],
			slow ? [ 300, 100, [ 'one:dhcp4:not-applied:wait' ] ] : [ 200, 200, [] ]);
	}
});

test('a node goes back to what was applied, also when a change after that was taken back', () => {
	for (let taken in [ true, false ]) {
		let nodes = crossed(node => {
			edit(node, kea_file(node, 189));
			apply(node);
			edit(node, kea_file(node, 195));
			step(node);
		}), one = nodes[0], two = nodes[1];

		// Not taken back, nobody saw Kea with 189, and 110 is the last one it is known to run with.
		if (taken)
			take_back(one, kea_file(one, 189));

		carry(two, one);
		rounds(one, two, 4);
		equal([ one.up, lease_of(two), codes(verdict(two)) ], [ true, 200, [ 'one:dhcp4:does-not-run:bad' ] ]);
		equal([ lease_of(one), length(verdict(one).lost) ], taken ? [ 189, 0 ] : [ 110, 1 ]);
	}
});

test('what a slow Kea read of another change waits, and Kea is not told to read the file', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, kea_file(one, 200));
	apply(one);
	edit(one, kea_file(one, 300));
	one.read();
	rounds(one, two, 1);
	take_back(one, kea_file(one, 200));
	rounds(one, two, 4);
	equal([ jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], codes(verdict(one)) ], [ 300, [ 'one:dhcp4:not-applied:wait' ] ]);
	ok(!('config-reload' in one.commands));
});

test('a file that is again what Kea was started with goes to the partner', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	// Applied, and changed once more before the service looked at Kea
	edit(one, kea_file(one, 200));
	apply(one);
	edit(one, kea_file(one, 300));
	rounds(one, two, 3);
	equal(codes(verdict(one)), [ 'one:dhcp4:not-applied:wait' ]);
	take_back(one, kea_file(one, 200));
	rounds(one, two, 4);
	equal([ lease_of(two), verdict(one).level ], [ 200, 'ok' ]);

	// A process that is slow to start may have read the later one.
	nodes = joined();
	one = nodes[0];
	two = nodes[1];
	edit(one, kea_file(one, 200));
	apply(one);
	edit(one, kea_file(one, 300));
	one.read();
	rounds(one, two, 1);
	take_back(one, kea_file(one, 200));
	rounds(one, two, 4);
	ok(jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'] == lease_of(two) || length(codes(verdict(one))), 'what two has was in force on one');
});

// A process that is slow to start reads a later change, which is taken back: with more in
// it than in the file, or with all that is in the file only in a comment.
test('what a slow Kea may have read is not taken for the file that came back', () => {
	let with_timer = (node, lease, timer, comment) => {
		let parsed = jsonc.parse(kea_file(node, lease)).config;

		parsed.Dhcp4['renew-timer'] = timer;

		return jsonc.stringify(parsed) + (comment ?? '');
	};
	let runs = node => {
		let has = jsonc.parse(node.seen).config.Dhcp4;

		return [ has['valid-lifetime'], has['renew-timer'] ];
	};

	for (let row in [ [ [ 200, 50 ], [ 200, 99 ] ], [ [ 100, 50, '// a remark\n' ], [ 999, 50 ] ] ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let wanted = with_timer(one, ...row[0]);

		edit(one, with_timer(one, 100, 50));
		apply(one);
		rounds(one, two, 4);
		equal(verdict(one).level, 'ok');

		edit(one, wanted);
		apply(one);
		edit(one, with_timer(one, ...row[1]));
		one.read();
		rounds(one, two, 1);

		// Without the partner Kea has to go on, and nothing is said that is not so.
		one.link = two.link = false;
		take_back(one, wanted);
		step(one);
		equal([ runs(one), one.memory.words.dhcp4.state ], [ row[1], 'written' ]);

		one.link = two.link = true;
		rounds(one, two, 4);
		equal([ runs(one), verdict(one).level ], [ slice(row[0], 0, 2), 'ok' ]);
	}
});

// What the clock, Kea and the service say of a history with known times, in
// seconds since the start of the system:
//   steps     [ { t, by } ], when the clock was set
//   started   the process, and "began" is from when on Kea counts
//   read      when Kea read the file last, and "changed" when that was saved
//   looks     when the service looked at the clock, the last one at Kea, too
// A step before the first look, or in a time without looks, is one that only the
// file can tell of.
function told(history) {
	let t = 0;
	let ahead = at => {
		let sum = 1900000000.4;

		for (let one in history.steps)
			if (one.t <= at)
				sum += one.by;

		return sum;
	};
	let wall = at => at + ahead(at);
	let since = at => int(wall(t) - wall(at));
	let status = () => ({ uptime: since(history.began), reload: since(history.read <= t ? history.read : history.began) });
	let env = {
		now: () => int(wall(t)), mono: () => int(t), offset: () => ahead(t),
		daemon: () => ({ started: history.started }), status, changed: () => int(wall(history.changed))
	};
	let memory = { reads: {}, clock: null };

	for (t in history.looks)
		if (pairing.watch_clock(env, memory) && history.began < t)
			pairing.when_read(env, memory, 'dhcp4', status());

	return {
		read: pairing.when_read(env, memory, 'dhcp4', status()).after,
		started: pairing.started_after_change(env, memory, 'dhcp4', history.started)
	};
}

test('what came first is told right, whenever the clock was set', () => {
	let seed = 20261227;
	let real = most => {
		seed = (seed * 48271) % 2147483647;

		return most * (seed % 1000000) / 1000000.0;
	};
	let near = (at, most) => at + (real(2) < 1 ? -1 : 1) * real(most);
	let counts = { read: 0, started: 0, cold: 0, set: 0, unseen: 0 };

	for (let i = 0; i < 15000; i++) {
		let cold = i % 4 == 3;
		let started = 1010 + real(90);
		let began = started + (real(2) < 1 ? real(5) : 0);
		let read = began + (real(2) < 1 ? 0.05 : real([ 4, 20, 100 ][int(real(3))]));
		let changed = near([ read, began, started ][int(real(3))], [ 2, 6, 100 ][int(real(3))]);
		let last = max(read, changed) + 0.1;
		let steps = [];

		// Two steps within one look of the service are one for it, and one more
		// before it first looked can hide another.
		for (let k = 0; k < min(i % 3, cold ? 1 : 2); k++) {
			let t = near([ read, changed, started, last ][int(real(4))], [ 3, 10, 50 ][int(real(3))]);

			// Nor does Kea know of one from before it began to count, and a slow
			// start makes up for a small one forward.
			if (t > 1005 && !(cold && t > started - 1 && t < began + 1) &&
			    !length(filter(steps, one => one.t > t - 3 && one.t < t + 3)))
				push(steps, { t, by: [ (cold ? -2 : -1) - real(3), -2 - real(60), (cold ? 7 : 1) + real(60), (cold ? 7 : 1) + real(8) ][int(real(4))] });
		}

		steps = sort(steps, (one, two) => one.t - two.t);

		let asked = max(last, steps[length(steps) - 1]?.t ?? 0) + real([ 3, 30 ][int(real(2))]);
		let looks = [];

		for (let t = !cold ? 1000 : (steps[0]?.t ?? started) + real(5); t < asked; t += 2)
			push(looks, t);

		let history = { steps, started, began, read, changed, looks: [ ...looks, asked ] };
		let found = told(history);
		let what = sprintf('%d: %J says %J', i, { ...history, looks: [ history.looks[0], asked ] }, found);
		let close = length(filter(steps, one => one.t > min(read, changed, started) - 70 && one.t < max(read, changed, started) + 70));

		// Both are known to a second, and what Kea says of its age to another one.
		if (changed > read)
			ok(found.read !== true && (found.read === false || changed < read + (cold ? 4.5 : 3)), what);
		else if (changed < read - 2.1 && !cold && !close)
			equal(found.read, true, what);

		if (changed > started)
			equal(found.started, false, what);
		else if (changed < started - 2.3 && !close && (!cold || began == started))
			equal(found.started, true, what);

		counts.read += found.read === true;
		counts.started += found.started;
		counts.cold += cold;
		counts.set += length(steps) > 0;
	}

	// The file is of a time of which the service does not know that the clock was
	// ahead. Then Kea has it when it was started later than that, unless the clock
	// came to show the time of the file again. (When it was behind, the file looks
	// older than it is, and nothing tells.)
	for (let i = 0; i < 6000; i++) {
		let hole = i % 2;
		let first = 1100;
		let blind = hole ? 1200 + real(100) : first;
		let from = hole ? 1110 : 1020;
		let changed = from + 5 + real(blind - from - 10);
		let before = from + 1 + real(changed - from - 2);
		let after = changed + 1 + real(blind - changed - 2);
		let by = 4 + real([ 60, 5000 ][int(real(2))]);
		let started = real(3) < 1 ? 1003 + real(blind - 1004) : blind + 3 + real(60);
		let read = started + (real(2) < 1 ? 0.05 : real(40));

		// Set twice before anybody looks again, with or without a rest
		let steps = [ { t: before, by }, { t: after, by: real(3) < 1 ? -by : -by - 3 + real(6) } ];

		if (real(3) < 1)
			push(steps, { t: max(read, blind) + 3 + real(20), by: real(2) < 1 ? -3 - real(100) : 3 + real(100) });

		let asked = max(read, blind, steps[length(steps) - 1].t) + 3 + real(20);
		let looks = [];

		for (let t = hole ? 1000 : first; t < asked; t += 2)
			if (!hole || t < from || t >= blind)
				push(looks, t);

		let history = { steps, started, began: started, read, changed, looks: [ ...looks, asked ] };
		let found = told(history);
		let what = sprintf('unseen %d: %J says %J', i, { ...history, looks: [ history.looks[0], blind, asked ] }, found);

		if (changed > read)
			ok(found.read !== true, what);

		if (changed > started)
			equal(found.started, false, what);

		let ahead = t => {
			let sum = 0;

			for (let one in steps)
				sum += one.t <= t ? one.by : 0;

			return sum;
		};
		let shown = false;

		for (let t = blind - 3; t < asked + 3; t += 1)
			shown = shown || (t + ahead(t) > changed + by - 6 && t + ahead(t) < changed + by + 6);

		if (!shown && started > blind + 2.5)
			equal([ found.read, found.started ], [ true, true ], what);

		counts.unseen += found.read === true;
	}

	ok(counts.read > 2000 && counts.started > 2000 && counts.cold > 2000 && counts.set > 5000 && counts.unseen > 1000, sprintf('%J', counts));
});

// The answer of Kea to "config-reload" is lost; "late" it reads the file all the same.
let lossy = (node, late) => {
	let command = node.env.command;

	node.env.command = (item, order) => {
		if (order.command != 'config-reload')
			return command(item, order);

		push(node.commands, order.command);
		now += 2;

		if (late)
			node.read();

		return { error: 'no-reply' };
	};
};

test('a change that is saved after Kea was told to read the one before is not applied', () => {
	for (let looked in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		lossy(one, true);
		now += 60;
		edit(one, kea_file(one, 200));
		one.read();
		rounds(one, two, 1);
		equal(one.memory.words.dhcp4.state, 'written');

		if (looked) {
			now += 20;
			rounds(one, two, 1);
		}

		edit(one, kea_file(one, 300));
		now += 20;
		rounds(one, two, 3);
		equal([ jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], one.memory.words.dhcp4.state, lease_of(two) != 300 ],
			[ 200, 'written', true ], `${looked}`);
	}
});

test('a file that Kea refused to load is not taken for one that it runs with', () => {
	// With the hash of its configuration Kea says itself that it is the one before.
	for (let hashes in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		one.hashes = hashes;
		edit(one, kea_file(one, 200));
		one.unloadable = true;

		// procd leaves the process alone: it was started with these bytes once.
		one.env.reload = () => {
			now++;
			one.asked = { at: now, sig: config.revision(one.file) };
		};
		apply(one);
		now += 10;
		rounds(one, two, 6);
		equal([ codes(verdict(two)), lease_of(two) ], [ [ 'one:dhcp4:not-loaded:bad', 'two:dhcp4:author:wait' ], 100 ], `${hashes}`);
	}
});

test('a change that is saved while a slow Kea came up is not applied, however slow', () => {
	for (let seconds in [ 1, 4, 6, 8 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 30;
		edit(one, kea_file(one, 200));
		apply(one);

		// Kea gets to read its file so long after its start, and somebody saves the next one before.
		now += seconds - 1;
		edit(one, kea_file(one, 300));
		one.loaded = now;
		rounds(one, two, 4);
		now += 60;
		rounds(one, two, 2);
		equal([ seconds, lease_of(two), codes(verdict(one)) ], [ seconds, 100, [ 'one:dhcp4:not-applied:wait' ] ]);
	}
});

test('a file that Kea refused to load is not tried again by itself', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let told = () => length(filter(one.commands, name => name == 'config-reload'));

	edit(one, kea_file(one, 200));
	one.unloadable = true;
	one.env.reload = () => {
		now++;
		one.asked = { at: now, sig: config.revision(one.file) };
	};
	apply(one);

	for (let i = 0; i < 5; i++) {
		now += 40;
		rounds(one, two, 1);
	}

	equal([ told(), codes(verdict(one))[0] ], [ 1, 'one:dhcp4:not-loaded:bad' ]);
});

test('a reading that may have been before Kea was told to read the file proves nothing', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.hashes = false;
	one.clock = 100;
	edit(one, kea_file(one, 150));
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(two), verdict(one).level ], [ 150, 'ok' ]);

	// Set back, the clock shows the time of that reading once more.
	one.clock = 0;
	rounds(one, two, 1);
	edit(one, kea_file(one, 200));
	one.env.reload = () => {
		now++;
		one.asked = { at: now, sig: config.revision(one.file) };
	};
	lossy(one, false);
	apply(one);

	for (let i = 0; i < 12; i++) {
		now += 10;
		rounds(one, two, 1);
		equal([ i, one.memory.words.dhcp4.state, lease_of(two) ], [ i, 'written', 150 ]);
	}
});

test('a node goes back to what was applied twice, when a change after that was taken back', () => {
	for (let times in [ 1, 2 ]) {
		let nodes = crossed(node => {
			edit(node, kea_file(node, 189));

			for (let i = 0; i < times; i++) {
				apply(node);
				now++;
			}

			edit(node, kea_file(node, 195));
			step(node);
		}), one = nodes[0], two = nodes[1];

		take_back(one, kea_file(one, 189));

		// procd is known to have left the process alone after that.
		now += 10;
		carry(two, one);
		rounds(one, two, 4);
		equal([ times, one.up, lease_of(one), lease_of(two), codes(verdict(two)), length(verdict(one).lost) ],
			[ times, true, 189, 200, [ 'one:dhcp4:does-not-run:bad' ], 0 ]);
	}
});

test('Kea is not told to read a file for another daemon while the partner cannot stand in', () => {
	let nodes = joined6(), one = nodes[0], two = nodes[1];
	let told = 0, command = one.env.command;

	one.env.command = (item, order) => {
		told += item == 'dhcp6' && order.command == 'config-reload';

		return command(item, order);
	};
	now += 60;
	edit6(one, kea_file6(one, 2000));
	apply(one);
	edit6(one, kea_file6(one, 2100));
	rounds(one, two, 3);
	now += 20;
	edit(two, kea_file(two, 300));
	apply(two);
	step(two);
	step(two);
	edit6(two, kea_file6(two, 3000));

	// Taken back, nobody can tell which one Kea has read. The other server for DHCPv6 is down.
	let from = config.revision(one.six.file);

	fs.writefile(one.six.file + '.b', kea_file6(one, 2000));
	one.back = { dhcp6: { from, to: config.revision(one.six.file + '.b') } };
	fs.unlink(one.six.file + '.b');
	edit6(one, kea_file6(one, 2000));
	two.six.up = false;
	rounds(one, two, 5);
	equal([ told, lease_of(one), one.memory.words.dhcp4.code ], [ 0, 100, 'unapplied' ]);
	two.six.up = true;
	rounds(one, two, 5);
	equal([ told, lease_of(one), lease6_of(one) ], [ 1, 300, 2000 ]);
});

test('a version that the application may not write is refused with the reason, and not tried for ever', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let parsed = jsonc.parse(kea_file(two, 200)).config;

	push(parsed.Dhcp4['hooks-libraries'], { library: '/usr/lib/kea/hooks/libdhcp_run_script.so', parameters: { name: '/tmp/any.sh' } });
	edit(two, jsonc.stringify(parsed));
	apply(two);
	rounds(one, two, 4);
	equal([ lease_of(one), one.memory.words.dhcp4.state, one.memory.words.dhcp4.code ], [ 100, 'refused', 'invalid' ]);
	ok(index(one.memory.words.dhcp4.detail, 'run_script') >= 0, one.memory.words.dhcp4.detail);
});

test('Kea is not told to read a file that a page looks after, nor while the partner cannot stand in', () => {
	for (let how in [ 'watched', 'away', 'watched, and the file of the start' ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let watched = index(how, 'watched') == 0, file = watched && how != 'watched' ? 100 : 200;

		edit(one, kea_file(one, 200));

		// Kea may have got anything in between.
		if (file == 100) {
			now++;
			one.read();
			edit(one, kea_file(one, 100));
		}

		// procd leaves the daemon alone.
		now++;
		one.asked = { at: now, since: now, sig: config.revision(one.file), watched };

		let command = one.env.command, sent = 0;

		one.env.command = (item, order) => {
			sent += order.command == 'config-reload';

			return command(item, order);
		};
		two.up = watched;

		for (let i = 0; i < 6; i++) {
			now += 10;
			rounds(one, two, 1);
			equal([ how, i, sent, one.memory.words.dhcp4.state, lease_of(two) ], [ how, i, 0, 'written', 100 ]);
		}

		// One that nobody looks after is told as soon as the partner is back.
		two.up = true;
		now += 10;
		rounds(one, two, 4);
		equal([ how, sent, lease_of(two) ], watched ? [ how, 0, 100 ] : [ how, 1, 200 ]);
	}
});

test('a version of the partner may name a secret-file elsewhere, as it does there', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	edit(one, replace(kea_file(one, 300), '"valid-lifetime"', '"user-context": { "secret-file": "/etc/keys/a.key" }, "valid-lifetime"'));
	apply(one);
	rounds(one, two, 4);
	equal([ lease_of(two), two.memory.words.dhcp4.state ], [ 300, 'runs' ]);
});

// Both nodes save the same change, and only the first one applies it.
function same_on_both(first) {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	now += 300;

	for (let node in (first == 'one' ? [ one, two ] : [ two, one ])) {
		now += 60;
		edit(node, kea_file(node, 200));
		rounds(one, two, 2);
	}

	now += 5;
	apply(one);
	rounds(one, two, 4);
	now += 60;
	rounds(one, two, 2);

	return nodes;
}

test('a node that comes back to its own change made it, whatever was saved there meanwhile', () => {
	for (let first in [ 'one', 'two' ])
		for (let between in [ 100, 250 ])
			for (let taken in [ true, false ])
				for (let restarted in [ '', 'before', 'between' ]) {
					let nodes = same_on_both(first), one = nodes[0], two = nodes[1];

					if (restarted == 'before')
						one.memory = pairing.load_memory(one.ctx);

					edit(one, kea_file(one, between));
					rounds(one, two, 2);
					now += 60;

					if (restarted == 'between')
						one.memory = pairing.load_memory(one.ctx);

					(taken ? take_back : edit)(one, kea_file(one, 200));
					rounds(one, two, 3);
					now += 60;
					take_back(two, kea_file(two, 100));
					rounds(one, two, 6);
					now += 60;
					rounds(one, two, 3);
					equal([ lease_of(one), lease_of(two), jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], verdict(one).lost ],
						[ 200, 200, 200, [] ], sprintf('%J', [ first, between, taken, restarted ]));
				}
});

test('a node that comes back to its own change made it, also when the partner has saved it once more', () => {
	for (let first in [ 'one', 'two' ]) {
		let nodes = same_on_both(first), one = nodes[0], two = nodes[1];

		for (let edited in [ [ 0, 250 ], [ 1, 260 ], [ 1, 200 ], [ 0, 200 ] ]) {
			now += 60;
			edit(nodes[edited[0]], kea_file(nodes[edited[0]], edited[1]));
			rounds(one, two, 3);
		}

		now += 60;
		take_back(two, kea_file(two, 100));
		rounds(one, two, 6);
		now += 60;
		rounds(one, two, 3);
		equal([ first, lease_of(one), lease_of(two), verdict(one).lost ], [ first, 200, 200, [] ]);
	}
});

test('an applied change that goes with one the partner takes back is told, with the backup that has it', () => {
	let backup_of = (node, found) =>
		jsonc.parse(fs.readfile(`${node.ctx.backup_dir}/kea-dhcp4.${found.lost[0]?.backup}.conf`)).config.Dhcp4['valid-lifetime'];

	for (let how in [ 'one', 'two', 'one, restarted', 'two, restarted' ])
		for (let course in [ [ [ 1, 250 ] ], [ [ 1, 250 ], [ 0, 250 ] ], [ [ 0, 250 ], [ 1, 250 ] ], [ [ 1, 250 ], [ 1, 200 ] ],
			[ [ 1, 250 ], [ 1, 260 ] ], [ [ 0, 250 ], [ 0, 200 ], [ 1, 260 ] ] ]) {
			let nodes = same_on_both(split(how, ',')[0]), one = nodes[0], two = nodes[1];
			let at = pair.edited_at(one.memory.known.dhcp4);

			if (how != split(how, ',')[0])
				one.memory = pairing.load_memory(one.ctx);

			for (let edited in course) {
				now += 60;
				edit(nodes[edited[0]], kea_file(nodes[edited[0]], edited[1]));
				rounds(one, two, 2);

				if (!edited[0] && edited[1] == 200)
					at = pair.edited_at(one.memory.known.dhcp4);
			}

			now += 60;
			take_back(two, kea_file(two, 100));
			rounds(one, two, 6);
			now += 60;
			rounds(one, two, 3);

			let found = verdict(one), what = sprintf('%J', [ how, course ]);

			equal(lease_of(one), lease_of(two), what);

			if (lease_of(one) == 200)
				equal(found.lost, [], what);
			else
				equal([ lease_of(one), map(found.lost, entry => [ entry.node, entry.by, entry.time == at ]), backup_of(one, found) ],
					[ 100, [ [ 'one', 'two', true ] ], 200 ], what);
		}
});

test('a change that ran on the partner and was put back there on purpose is not told as lost', () => {
	for (let back in [ 100, 300 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 300;
		edit(one, kea_file(one, 200));
		apply(one);
		step(one);
		step(one);
		carry(one, two);

		// Nothing of the other node gets here.
		step(two);
		step(two);
		equal(two.memory.words.dhcp4.state, 'runs');
		now += 600;
		edit(two, kea_file(two, back));
		apply(two);
		step(two);
		step(two);
		now += 60;
		carry(two, one);
		rounds(one, two, 5);
		equal([ lease_of(one), lease_of(two), verdict(one).lost ], [ back, back, [] ]);
	}
});

test('a moment of another clock, and a restart of the service', () => {
	for (let by in [ 10, -10, 3600, -3600 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		now += 60;
		send(one, two, 200);
		one.asked = null;
		now += 30;
		rounds(one, two, 2);
		one.clock = by;
		save(one, kea_file(one, 300));
		one.clock = 0;
		rounds(one, two, 1);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 200 ], `${by}`);

		// Later Kea reads another file, which is none of the changes here.
		one.memory = pairing.load_memory(one.ctx);
		now += 5;
		one.seen = replace(one.seen, '"valid-lifetime"', '"cache-threshold": 0.3, "valid-lifetime"');
		one.loaded = now;
		one.read_at = one.clock;
		rounds(one, two, 3);
		equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'written', 200 ], `${by} later`);
	}
});

// As the service does: the clock every two seconds, and the rest once a minute when
// nothing changes
function serve(nodes, seconds) {
	for (let until = now + seconds; now < until; ) {
		now += 2;

		for (let node in nodes) {
			let last = node.service ??= { seen: null, next: 0 };

			if (pairing.watch_clock(node.env, node.memory))
				last.next = 0;

			let seen = join('|', [ config.stat_revision(pairing.shared_file(node.ctx)), config.stat_revision(node.file), sprintf('%J', node.asked) ]);

			if (seen != last.seen || now >= last.next) {
				last.seen = seen;
				last.at = now;
				last.settled = step(node).settled;
				last.next = now + (last.settled ? 60 : 2);
			}

			carry(node, node.other);
		}
	}
}

test('a change in a moment of another clock is only saved, also between two looks that are a minute apart', () => {
	for (let by in [ 0, -5, -13, -16, -20, -28, -31, -40, -900, 16, 900 ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];

		one.asked = two.asked = null;
		now += 100;
		one.start();
		two.start();
		serve(nodes, 200);

		while (now != one.service.at || !one.service.settled)
			serve(nodes, 2);

		serve(nodes, 16);
		now++;
		one.start();
		now--;
		serve(nodes, 14);
		now++;
		one.clock = by;
		save(one, kea_file(one, 200));
		one.clock = 0;
		now--;
		serve(nodes, 40);
		equal([ by, one.memory.words.dhcp4.state, lease_of(two) ], [ by, 'written', 100 ]);
	}
});

test('a file that nobody could read for a while counts as changed when it was', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];

	one.asked = null;
	now += 100;
	one.start();
	serve(nodes, 100);
	save(one, kea_file(one, 200));

	// The clock is looked at, and the file is not.
	for (let i = 0; i < 10; i++) {
		now += 2;
		pairing.watch_clock(one.env, one.memory);
	}

	one.start();
	now += 2;
	serve(nodes, 20);
	equal([ one.memory.words.dhcp4.state, lease_of(two) ], [ 'runs', 200 ]);
});

// procd compares with the bytes of the last start, and not with what Kea was given since.
function with_procd(node) {
	node.bytes = node.seen;
	node.env.reload = () => {
		node.reloads++;
		now++;

		let sig = config.revision(node.file);

		node.asked = { at: now, sig, since: node.asked?.sig == sig ? node.asked.since : now };

		if (fs.readfile(node.file) != node.bytes) {
			node.start();
			node.bytes = node.seen;
		}
	};
}

test('a port that was changed without a start of Kea, and is changed back, gets the servers together again', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let port = node => match(node.seen, /:(80[0-9]+)\//)[1];

	with_procd(one);
	with_procd(two);
	now += 100;
	rounds(one, two, 2);

	// A script writes the file, and has Kea read it over its socket.
	edit(two, kea_file(two, 100, { port: 8005 }));
	now += 3;
	two.read();
	now += 3;
	rounds(one, two, 4);
	now += 100;
	rounds(one, two, 4);
	equal([ codes(verdict(one)), talks(one), port(one), port(two) ], [ [], true, '8005', '8005' ]);

	now += 100;
	edit(one, kea_file(one, 100));
	apply(one);
	rounds(one, two, 6);
	now += 100;
	rounds(one, two, 6);
	equal([ codes(verdict(one)), talks(one), port(one), port(two) ], [ [], true, '8001', '8001' ]);
});

function backup_of(node, entry) {
	return jsonc.parse(fs.readfile(`${node.ctx.backup_dir}/kea-dhcp4.${entry?.backup}.conf`) ?? '')?.config?.Dhcp4?.['valid-lifetime'];
}

test('an applied change is told as undone, also when the partner had made the text of before', () => {
	for (let quick in [ true, false ]) {
		let nodes = joined(), one = nodes[0], two = nodes[1];
		let next = () => {
			edit(two, kea_file(two, 200));
			step(two);
		};

		// Save & Apply on two, and the next Save there while one still takes that
		now += 100;
		edit(two, kea_file(two, 150));
		apply(two);
		step(two);
		step(two);
		carry(two, one);

		if (quick)
			one.passes = () => {
				one.passes = null;
				next();
			};

		step(one);
		carry(one, two);
		rounds(one, two, 3);

		if (!quick)
			next();

		rounds(one, two, 3);
		equal([ quick, lease_of(one), lease_of(two), two.memory.words.dhcp4.state ], [ quick, 150, 200, 'written' ]);

		// The same change on one, with Save & Apply
		now += 60;
		edit(one, kea_file(one, 200));
		apply(one);
		rounds(one, two, 4);
		equal([ quick, one.memory.words.dhcp4.state, two.memory.words.dhcp4.state ], [ quick, 'runs', 'written' ]);

		// One more Save on two, and Revert to what Kea ran with there all along
		now += 60;
		edit(two, kea_file(two, 250));
		rounds(one, two, 2);
		now += 60;
		take_back(two, kea_file(two, 150));
		rounds(one, two, 6);

		let lost = verdict(one).lost;

		equal([ quick, lease_of(one), lease_of(two), map(lost, entry => [ entry.node, entry.by, backup_of(one, entry) ]) ],
			[ quick, 150, 150, [ [ 'one', 'two', 200 ] ] ]);
	}
});

test('an applied change and a saved one that both go are both told', () => {
	for (let restarted in [ false, true ]) {
		let nodes = same_on_both('one'), one = nodes[0], two = nodes[1];
		let applied = pair.edited_at(one.memory.known.dhcp4);

		now += 60;
		edit(one, kea_file(one, 250));
		rounds(one, two, 2);

		let saved = pair.edited_at(one.memory.known.dhcp4);

		if (restarted)
			one.memory = pairing.load_memory(one.ctx);

		now += 60;
		edit(two, kea_file(two, 260));
		rounds(one, two, 2);
		now += 60;
		take_back(two, kea_file(two, 100));
		rounds(one, two, 6);

		let lost = verdict(one).lost;

		equal([ restarted, lease_of(one), map(lost, entry => [ entry.time, backup_of(one, entry) ]), length(uniq(map(lost, entry => entry.at))) ],
			[ restarted, 100, [ [ saved, 250 ], [ applied, 200 ] ], 2 ]);

		// Read by a user, they are gone, and nothing keeps their backups any more.
		pairing.request(one.ctx, 'seen', lost);
		rounds(one, two, 2);
		equal(verdict(one).lost, []);
	}
});

test('a version is not taken when there is no room for both notes', () => {
	let nodes = same_on_both('one'), one = nodes[0], two = nodes[1];

	now += 60;
	edit(one, kea_file(one, 250));
	rounds(one, two, 2);
	now += 60;
	edit(two, kea_file(two, 260));
	rounds(one, two, 2);
	one.memory.lost = map(split(rtrim(sprintf('%031d', 0)), ''), (zero, i) => ({ item: 'dhcp6', time: 1, at: now + 1000 - i, by: 'two', backup: '' }));
	equal(length(one.memory.lost), 31);
	now += 60;
	take_back(two, kea_file(two, 100));
	rounds(one, two, 6);
	equal([ lease_of(one), one.memory.words.dhcp4.code, length(one.memory.lost) ], [ 250, 'conflicts-full', 31 ]);
	pop(one.memory.lost);
	rounds(one, two, 6);
	equal([ lease_of(one), length(verdict(two).lost) ], [ 100, 32 ]);
});

// Both save one more change on top of that, which waits on both. Then the other one takes
// back all of it.
function taken_back(meanwhile, crash) {
	let nodes = same_on_both('one'), one = nodes[0], two = nodes[1];
	let applied = pair.edited_at(one.memory.known.dhcp4);

	now += 60;
	edit(two, kea_file(two, 250));
	rounds(one, two, 2);
	now += 60;
	one.crashes = crash;
	edit(one, kea_file(one, 250));
	rounds(one, two, 2);
	meanwhile(one, two);
	now += 60;
	take_back(two, kea_file(two, 100));
	rounds(one, two, 6);

	return { one, two, applied, told: () => map(verdict(one).lost, entry => [ entry.time == applied, backup_of(one, entry) ]) };
}

test('the backup of an applied change that goes has that one, also when Kea does not run', () => {
	for (let how, meanwhile in {
		runs: () => null,
		died: (one, two) => {
			apply(one);
			rounds(one, two, 2);
			equal(one.memory.words.dhcp4.code, 'not-running');
		}
	}) {
		let found = taken_back(meanwhile, how == 'died' ? 250 : null);

		equal([ how, lease_of(found.one), found.told() ], [ how, 100, [ [ true, 200 ] ] ]);
	}

	// Kea is stopped there, and the partner has one more change by then. Without a copy, or
	// with one of something else, no backup is named, and not a wrong one.
	for (let copy in [ true, false, null ]) {
		let nodes = same_on_both('one'), one = nodes[0], two = nodes[1];
		let applied = pair.edited_at(one.memory.known.dhcp4);

		now += 60;
		edit(one, kea_file(one, 250));
		rounds(one, two, 2);
		one.up = false;
		rounds(one, two, 2);

		let kept = fs.dirname(one.ctx.lock_file) + '/running-dhcp4';

		if (copy === false)
			fs.unlink(kept);
		else if (copy == null)
			fs.writefile(kept, kea_file(one, 210));

		now += 60;
		edit(two, kea_file(two, 260));
		rounds(one, two, 2);
		now += 60;
		take_back(two, kea_file(two, 100));
		rounds(one, two, 6);

		let lost = verdict(one).lost;

		equal([ copy, lease_of(one), one.up, map(lost, entry => [ entry.time == applied, backup_of(one, entry) ]) ],
			[ copy, 100, false, [ [ false, 250 ], [ true, copy ? 200 : null ] ] ]);
		equal(lost[1].backup != '', copy == true);
	}
});

test('an applied change that a node goes back to is not told as gone, until it is', () => {
	let found = taken_back(() => null, 100), one = found.one;

	equal([ lease_of(one), one.up, jsonc.parse(one.seen).config.Dhcp4['valid-lifetime'], one.memory.words.dhcp4.state, found.told() ],
		[ 200, true, 200, 'refused', [] ]);

	one.crashes = null;
	pairing.request(one.ctx, 'retry');
	rounds(one, found.two, 5);
	equal([ lease_of(one), found.told() ], [ 100, [ [ true, 200 ] ] ]);
});

test('switches that were applied are told as undone with what was applied', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let set = (node, dhcp_ddns, ctrl_agent) => {
		now += 60;
		node.switched_at = now;
		node.services = { dhcp6: false, dhcp_ddns, ctrl_agent };
	};

	for (let node in nodes) {
		let own = node;

		node.installed = [ 'dhcp_ddns', 'ctrl_agent' ];
		node.running = [];
		node.switched_at = 1000;
		node.env.services_time = () => own.switched_at;
	}

	rounds(one, two, 3);
	set(two, true, false);
	rounds(one, two, 2);
	set(one, true, false);
	rounds(one, two, 2);
	one.running = [ 'dhcp_ddns' ];
	rounds(one, two, 3);
	equal([ one.memory.words.services.state, two.memory.words.services.state ], [ 'runs', 'written' ]);

	let applied = pair.edited_at(one.memory.known.services);

	set(two, true, true);
	rounds(one, two, 2);
	set(one, true, true);
	rounds(one, two, 2);

	let from = two.services;

	set(two, false, false);
	two.back = { services: { from, to: two.services } };
	rounds(one, two, 5);
	equal([ one.services, map(verdict(one).lost, entry => [ entry.item, entry.node, entry.by, entry.time == applied, entry.services ]) ],
		[ { dhcp6: false, dhcp_ddns: false, ctrl_agent: false },
			[ [ 'services', 'one', 'two', true, { dhcp6: false, dhcp_ddns: true, ctrl_agent: false } ] ] ]);
});

test('a note that 0.17.4 left in a trial is told as well', () => {
	let nodes = joined(), one = nodes[0], two = nodes[1];
	let entry = { item: 'dhcp4', time: now, by: 'two', backup: '', at: now + 5 };

	for (let kept in [ null, entry, [ { ran: false, note: entry } ] ]) {
		let saved = json(fs.readfile(pairing.memory_file(one.ctx)));

		saved.trial = { name: 'dhcp4', version: one.memory.known.dhcp4.version, author: 'two', written: config.revision(one.file),
			backup: '', ran: null, errors: [], silent: false, dead: false, contact: false, lost: kept };
		saved.lost = [];
		fs.writefile(pairing.memory_file(one.ctx), sprintf('%J\n', saved));
		one.memory = pairing.load_memory(one.ctx);
		rounds(one, two, 1);
		equal([ one.memory.trial, one.memory.lost ], [ null, kept ? [ entry ] : [] ]);
	}
});

// Written in place, as large as before, and with the time it had: "touch -r", "tar" and
// "rsync -t" do that. Only the time of the last change of any kind tells then, and with
// two changes in one second not even that.
test('a file that has the time and the size of before is another one all the same', () => {
	let write = (node, content, at) => {
		let time = fs.stat(node.file).mtime, sig = config.stat_revision(node.file);
		let file = fs.open(node.file, 'w');

		file.write(content);
		file.close();
		system(`touch -d @${time} ${node.file}`);
		equal(config.stat_revision(node.file), sig);
		node.env.changed = () => at;
	};
	// As the service does: a look every two seconds, and all of it once a minute
	let look = (node, times) => {
		for (let i = 0; i < times; i++) {
			now += 2;
			equal(pairing.watch_clock(node.env, node.memory), false);
		}
	};

	for (let twice in [ false, true ])
		for (let reads in [ true, false ]) {
			let nodes = joined(), one = nodes[0], two = nodes[1];
			let what = sprintf('%J', [ twice, reads ]);

			now += 60;
			edit(one, kea_file(one, 3600));

			let at = now;

			one.env.changed = () => at;
			apply(one);
			rounds(one, two, 1);

			if (!twice) {
				look(one, 5);
				rounds(one, two, 3);
				equal([ lease_of(two), verdict(one).level, one.memory.files.dhcp4.same ], [ 3600, 'ok', true ], what);
				at = ++now;
			}

			write(one, kea_file(one, 3700), at);
			look(one, 2);

			if (reads)
				one.read();

			look(one, 25);
			rounds(one, two, 4);

			equal([ one.memory.words.dhcp4?.state, lease_of(two), codes(verdict(one)) ], reads ? [ 'runs', 3700, [] ] :
				[ 'written', 3600, [ 'one:dhcp4:not-applied:wait' ] ], what);

			// Other rights are a change of the file as well, and nobody has to read it again.
			now += 60;
			at = now;
			one.env.changed = () => at;
			look(one, 3);
			rounds(one, two, 1);
			equal([ one.memory.words.dhcp4?.state, lease_of(two), one.memory.files.dhcp4.at >= at ], [ reads ? 'runs' : 'written', reads ? 3700 : 3600, true ], what);

			// It is not read at every look. This change could not be made: it has no time of its own.
			let seen = one.memory.files.dhcp4.at;

			write(one, kea_file(one, 3800), at);
			look(one, 1);
			equal(one.memory.files.dhcp4.at > seen, true, what);
			write(one, kea_file(one, 3700), at);

			// A change that no look has seen yet did not come before a process that is older.
			now += 10;
			look(one, 1);

			let started = one.env.mono();

			equal(pairing.started_after_change(one.env, one.memory, 'dhcp4', started), true, what);
			now += 1;
			write(one, kea_file(one, 3800), now);
			equal(pairing.started_after_change(one.env, one.memory, 'dhcp4', started), false, what);
			write(one, kea_file(one, 3700), now);

			// The clock was set back, and the time of the file comes once more.
			at = now + 20;
			one.env.changed = () => at;
			look(one, 9);
			look(one, 1);
			seen = one.memory.files.dhcp4.at;
			write(one, kea_file(one, 3900), at);
			look(one, 1);
			equal([ one.memory.files.dhcp4.at, one.memory.files.dhcp4.at == seen ], [ seen, true ], what);

			// So it is when no look came in that second, as the service was busy.
			write(one, kea_file(one, 3700), now);
			look(one, 5);
			equal(one.memory.files.dhcp4.at > seen, true, what);
			seen = one.memory.files.dhcp4.at;
			at = now + 60;
			one.env.changed = () => at;
			look(one, 5);
			write(one, kea_file(one, 3900), at);
			now += 120;
			look(one, 1);
			equal(one.memory.files.dhcp4.at < now - 100, true, what);

			// Nor is it read at each look when it is another one.
			seen = one.memory.files.dhcp4.at;
			look(one, 2);
			write(one, kea_file(one, 3700), at);
			look(one, 5);
			equal(one.memory.files.dhcp4.at, seen, what);

			// The clock comes to that second again after a look that was past it.
			now += 60;
			at = now;
			one.env.changed = () => at;
			write(one, kea_file(one, 3700), at);
			look(one, 5);
			seen = one.memory.files.dhcp4.at;
			write(one, kea_file(one, 3900), at);
			now -= 8;
			look(one, 5);
			equal(one.memory.files.dhcp4.at, seen, what);

			// A look at a file that cannot be read tells nothing, and the next one tries again.
			write(one, kea_file(one, 3700), at);
			now += 60;
			at = now;
			one.env.changed = () => at;
			fs.chmod(one.file, 0);
			look(one, 5);
			fs.chmod(one.file, 0o644);
			now += 10;
			look(one, 1);
			equal(one.memory.files.dhcp4.at > now - 100, true, what);
			seen = one.memory.files.dhcp4.at;
			look(one, 1);
			equal(one.memory.files.dhcp4.at > seen, true, what);
		}
});

rm_rf(root);
done();
