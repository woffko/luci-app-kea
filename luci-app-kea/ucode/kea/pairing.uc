// SPDX-License-Identifier: Apache-2.0

'use strict';

// How a node keeps its Kea files and the configuration of the pair the
// same; pair.uc has the rules, node.uc what the node knows of itself.
//
// Nobody has to tell this code about a change. It looks at Kea's files, and
// what differs from the version the node had in force is an edit made
// here, whoever wrote it: a page of this application, the import, another
// package or an editor. An edit is checked by Kea and becomes the
// configuration of the pair. What came from the partner is checked by the
// Kea of this node and put in place, with a backup of the file it replaces.
//
// Clients keep a server all the while:
// - a node takes a configuration only after another one runs it;
// - a node that serves takes it only while the partner serves too;
// - a node whose Kea does not come up with it goes back to the file it had
//   and says so.
//
// "env" is the node: see node.uc. Tests bring their own.

import * as fs from 'fs';
import * as config from 'luci.kea.config';
import * as jsonc from 'luci.kea.jsonc';
import * as pair from 'luci.kea.pair';

// Seconds a daemon gets to come up with a new file, and seconds it may stay
// silent before that counts as a failure.
const COME_UP = 60;
const SILENT = 30;

// Seconds Kea gets to follow the signal of a reload.
const FOLLOW = 5;

// Seconds after which Kea is asked again about a file it refused.
const CHECK_AGAIN = 50;

// The states of high availability in which a server does its part. In the
// others it is still starting: it looks for its partner and takes over the
// leases, and answers no client.
const SETTLED = [ 'hot-standby', 'load-balancing', 'partner-down', 'passive-backup', 'backup',
	'communication-recovery', 'in-maintenance', 'partner-in-maintenance', 'terminated' ];

const ACTIONS = [ 'start', 'stop', 'retry', 'seen' ];

export function shared_file(ctx) {
	return (ctx.uci_dir ?? '/etc/config') + '/kea-pair';
};

// What the node remembers of the pair. In a directory of its own: Kea reads
// every *.json file in /etc/kea that a configuration includes.
export function memory_file(ctx) {
	return ctx.conf_dir + '/pair/state.json';
};

function request_file(ctx, action) {
	return fs.dirname(ctx.lock_file) + '/pair-' + action;
}

function text(value) {
	return type(value) == 'string' ? value : '';
}

function object(value) {
	return type(value) == 'object' ? value : {};
}

// ---- memory --------------------------------------------------------------------
//
// {
//   state,                    the state of the pair as last known
//   known: { ITEM: ... },     the version this node had in force, with its
//                             comparable text: what the file is compared to
//   refused: { ITEM: word },  versions this node could not take
//   checked: { ITEM: ... },   the last file Kea was asked about; not saved
//   pressed: { ITEM: ... },   the last file Kea was told to read; not saved
//   words, lost               what this node says: see pair.uc
//   since                     the start of the pair this node takes part in
//   retried                   the last request to try again it followed
// }

export function load_memory(ctx) {
	let read = null;

	try {
		read = json(fs.readfile(memory_file(ctx)) ?? '');
	}
	catch (e) {
	}

	read = object(read);

	return {
		state: type(read.state) == 'object' ? { ...pair.empty(), ...read.state } : pair.empty(),
		known: object(read.known),
		refused: object(read.refused),
		checked: {},
		pressed: {},
		words: object(read.words),
		lost: type(read.lost) == 'array' ? read.lost : [],
		since: +read.since || 0,
		retried: +read.retried || 0
	};
};

function save_memory(ctx, memory) {
	let file = memory_file(ctx);
	let content = sprintf('%J\n', { ...memory, checked: {}, pressed: {} });

	if (fs.readfile(file) == content)
		return true;

	config.mkdir_p(fs.dirname(file), 0o700);

	if (!config.write_private(file + '.new', content) || !fs.rename(file + '.new', file)) {
		fs.unlink(file + '.new');
		return false;
	}

	return true;
}

// ---- requests of the pages ----------------------------------------------------

// Leave a word for the service. "start" makes the configuration of this
// node that of the pair, "stop" ends it for all nodes, "retry" takes up
// again what was refused, "seen" puts the notes on replaced edits away.
export function request(ctx, action) {
	if (!(action in ACTIONS))
		return { result: false, error: 'invalid action' };

	config.mkdir_p(fs.dirname(ctx.lock_file), 0o700);

	return config.write_private(request_file(ctx, action), '') ?
		{ result: true } : { result: false, error: 'cannot leave the request' };
};

export function requested(ctx) {
	return filter(ACTIONS, action => fs.access(request_file(ctx, action)));
};

// ---- the files of this node ------------------------------------------------------

// An item as this node has it: { exists, mtime, sig } with { text, content,
// parsed } when it can be shared, or { code, detail } when it cannot.
function local(env, name, own) {
	if (name == pair.SERVICES) {
		let content = sprintf('%J', env.services());

		return { exists: true, mtime: env.services_time(), sig: '', text: content, content, parsed: {} };
	}

	let file = config.path(env.ctx, name);
	let sig = config.revision(file);
	let content = sig != '' ? fs.readfile(file) : null;

	if (content == null)
		return { exists: false };

	let found = { exists: true, mtime: fs.stat(file)?.mtime ?? 0, sig };
	let part = pair.share(name, content, own);

	if (part.code)
		return { ...found, code: part.code, detail: part.detail };

	return {
		...found,
		text: pair.comparable(name, part.config),
		content: jsonc.stringify(part.config),
		parsed: part.parsed
	};
}

// The name of this server in its own files, or ''.
export function server_name(ctx) {
	for (let name in [ 'dhcp4', 'dhcp6' ]) {
		let found = pair.own_name(name, jsonc.parse(fs.readfile(config.path(ctx, name)) ?? '').config);

		if (found != '')
			return found;
	}

	return '';
};

function item_text(name, item) {
	return name == pair.SERVICES ? item.content : pair.comparable(name, jsonc.parse(item.content).config);
}

function remember(item, comparable, ha) {
	return {
		version: item.version,
		time: item.time,
		author: item.author,
		history: item.history,
		text: comparable,
		ha
	};
}

// The first line that says something in the output of a check.
function reason(output) {
	for (let line in split(text(output), '\n'))
		if (trim(line) != '')
			return substr(trim(line), 0, 400);

	return '';
}

// ---- the daemons -----------------------------------------------------------------

// The state of a daemon that has not read its file since it was written.
//
// A reload does not always reach it: procd sends its signal only when the
// file differs from the one it saw last. A file that was changed and
// changed back, or written again as it was, would stay "not applied" for
// ever. So when somebody asked for a reload and nothing came of it, Kea
// itself is told to read the file, once for each time it was asked for.
// Its answer also says why it does not load a file.
function unread(env, memory, name, mtime) {
	let asked = env.asked_at();

	if (asked < mtime || env.now() - asked < FOLLOW)
		return { state: 'written' };

	if (memory.pressed[name]?.asked != asked || memory.pressed[name].mtime != mtime) {
		let reply = env.command(name, { command: 'config-reload' });

		memory.pressed[name] = { asked, mtime,
			error: reply?.result > 0 ? (text(reply.text) || 'config-reload') : '' };
	}

	return memory.pressed[name].error == '' ? { state: 'written' } :
		{ state: 'failed', code: 'not-loaded', detail: memory.pressed[name].error };
}

// Whether a daemon runs with its file of the time "mtime": { state, code,
// detail }.
//   off        it is switched off
//   stopped    somebody stopped it
//   runs       it has read the file and does its part
//   written    it runs with what it read before
//   starting   it has read the file and is not ready yet
//   failed     it does not run, or runs and cannot serve
function activity(env, memory, name, mtime) {
	if (name == pair.SERVICES)
		return { state: 'runs' };

	let daemon = env.daemon(name);

	if (!daemon.running) {
		if (daemon.died)
			return { state: 'failed', code: 'not-running' };

		return { state: daemon.enabled ? 'stopped' : 'off' };
	}

	let status = env.status(name);

	if (!status.reachable) {
		// Without a control socket nobody can ask it.
		if (status.reason in [ 'no-control-socket', 'no-socket-module' ])
			return { state: 'runs' };

		return env.now() - mtime > SILENT ? { state: 'failed', code: 'no-answer' } : { state: 'starting' };
	}

	if (status.loaded_at < mtime)
		return unread(env, memory, name, mtime);

	let deaf = { code: 'sockets', detail: text(status.sockets?.errors?.[0]) };

	if (status.sockets?.status == 'failed')
		return { state: 'failed', ...deaf };

	for (let relation in (status.ha ?? []))
		if (!(relation.local.state in SETTLED))
			return { state: 'starting' };

	// Kea tries again to open a socket, as often as its file says.
	if (status.sockets?.status == 'retrying')
		return { state: 'starting', ...deaf };

	return { state: 'runs' };
}

// Whether a daemon cannot open some of its sockets.
function is_deaf(env, name) {
	return env.daemon(name).running && env.status(name).sockets?.status in [ 'failed', 'retrying' ];
}

// Whether this node has to go on serving because the partner does not.
function alone(status) {
	for (let relation in (status.reachable ? status.ha : [])) {
		if (relation.mode == 'passive-backup' || !(relation.local.state in SETTLED))
			continue;

		if (!relation.remote.in_touch || relation.remote.interrupted || !(relation.remote.state in SETTLED))
			return true;
	}

	return false;
}

// A socket that does not open is a fault of that node, such as an interface
// without an address or another DHCP server on it. It is told, and does not
// keep the configuration from the other node, which looks after its own.
function runs_elsewhere(state, me, name, version) {
	for (let node, word in state.nodes) {
		let said = word.items[name];

		if (node != me && said?.version == version && (said.state in pair.IN_FORCE || said.code == 'sockets'))
			return true;
	}

	return false;
}

// Wait for a daemon to come up with the file of the time "mtime". Returns
// what activity() says in the end. "deaf" says that it could not open all
// of its sockets before either: that is not waited for then.
function come_up(env, memory, name, mtime, deaf) {
	let found = null;
	let dead = 0;

	for (let waited = 0; waited < COME_UP; waited++) {
		env.sleep(1000);
		found = activity(env, memory, name, mtime);

		if (found.state in [ 'runs', 'off', 'stopped' ] || found.code == 'not-loaded' ||
		    (deaf && found.code == 'sockets'))
			return found;

		// procd reports a daemon as gone for a moment while it restarts it.
		dead = found.state == 'failed' ? dead + 1 : 0;

		if (dead >= 5)
			return found;
	}

	return found;
}

// ---- taking a version ------------------------------------------------------------

function refuse(memory, name, item, code, detail) {
	let word = { version: item.version, state: 'refused', code, detail: detail ?? '' };

	memory.refused[name] = word;

	return word;
}

function take_services(env, memory, name, item, words) {
	let wanted = object(json(item.content));
	let now = env.services();
	let missing = [];
	let differ = filter(pair.SERVICE_NAMES, daemon => type(wanted[daemon]) == 'bool' && wanted[daemon] != now[daemon]);

	for (let daemon in differ) {
		if (!wanted[daemon])
			continue;

		if (!env.daemon(daemon).installed)
			push(missing, config.CONFIGS[daemon].binary);

		// Its configuration comes first.
		if (words[daemon] && !(words[daemon].state in pair.IN_FORCE))
			return { version: item.version, state: 'waits', code: 'author' };
	}

	if (length(missing))
		return refuse(memory, name, item, 'not-installed', join(', ', missing));

	for (let daemon in differ)
		if (!env.set_service(daemon, wanted[daemon]))
			return refuse(memory, name, item, 'not-written');

	if (length(filter(config.CONFIG_ORDER, daemon => env.daemon(daemon).running)))
		env.reload();

	memory.known[name] = remember(item, item.content, false);

	return { version: item.version, state: 'runs' };
}

// Put a version of the pair in place on this node. "here" is the node's
// file, "edit" the version the node had, or its edit that does not count.
function take(env, memory, me, name, item, here, own, edit, words) {
	let ctx = env.ctx;

	if (memory.refused[name]?.version == item.version)
		return memory.refused[name];

	if (name == pair.SERVICES)
		return take_services(env, memory, name, item, words);

	let made = pair.adopt(name, json(item.content), own, here.parsed ?? null);

	// Not remembered as refused: an interface may just not be up yet.
	if (made.code)
		return { version: item.version, state: 'refused', code: made.code, detail: made.detail ?? '' };

	let daemon = env.daemon(name);

	if (daemon.running) {
		if (!runs_elsewhere(memory.state, me, name, item.version))
			return { version: item.version, state: 'waits', code: 'author' };

		if (config.CONFIGS[name].dhcp && alone(env.status(name)))
			return { version: item.version, state: 'waits', code: 'partner-away' };
	}

	let file = config.path(ctx, name);
	let saved = config.locked(ctx, () => config.revision(file) == (here.sig ?? '') ?
		config.save(ctx, name, jsonc.stringify(made.config)) : { result: false, busy: true });

	if (!saved.result) {
		if (saved.busy || !(saved.validation || match(text(saved.error), /^refused: /)))
			return { version: item.version, state: 'waits', code: 'busy', detail: text(saved.error) };

		return refuse(memory, name, item, 'invalid', reason(saved.validation) || saved.error);
	}

	let former = memory.known[name];
	let written = config.revision(file);
	let mtime = fs.stat(file)?.mtime ?? 0;

	memory.known[name] = remember(item, item_text(name, item), length(pair.peer_names(name, made.config)) > 0);

	if (edit && edit.author == me && !pair.follows(item, edit.version))
		memory.lost = [
			{ item: name, time: edit.time, by: item.author, backup: saved.backup, at: max(env.now(), item.time) },
			...memory.lost
		];

	save_memory(ctx, memory);

	if (!daemon.running && !daemon.died)
		return { version: item.version, ...activity(env, memory, name, mtime) };

	let deaf = is_deaf(env, name);

	env.log(`${name}: taking the version of ${item.author}`);
	env.reload();

	let found = come_up(env, memory, name, mtime, deaf);
	let worse = found.code == 'sockets' ? !deaf : found.state in [ 'failed', 'written' ];

	if (!worse || saved.backup == '' || daemon.died)
		return { version: item.version, ...found };

	// Back to what this node ran with, unless somebody changed the file
	// meanwhile: that is an edit then, and the next look takes care of it.
	let back = config.locked(ctx, () => config.revision(file) == written ?
		config.restore(ctx, name, saved.backup) : { result: false });

	if (!back.result)
		return { version: item.version, ...found };

	env.log(`${name}: did not come up with the version of ${item.author}, back to the former file`);

	if (former)
		memory.known[name] = former;
	else
		delete memory.known[name];

	refuse(memory, name, item, 'does-not-run', found.detail);
	save_memory(ctx, memory);
	env.reload();

	return memory.refused[name];
}

// ---- one item ---------------------------------------------------------------------

// Whether an edit made on this node can become the configuration of the
// pair: null, or { code, detail }.
function objection(env, memory, name, here) {
	if (here.code)
		return { code: here.code, detail: here.detail };

	if (name == pair.SERVICES)
		return null;

	// Without high availability this node would leave the pair and both
	// would serve on their own. That is not passed on.
	if (memory.known[name]?.ha && !length(pair.peer_names(name, here.parsed)))
		return { code: 'ha-removed' };

	let last = memory.checked[name];

	// A file that was refused is looked at again after a while: what it
	// needs, such as a hook library, may have been installed.
	if (last?.sig != here.sig || (!last.valid && env.now() - last.at >= CHECK_AGAIN)) {
		let check = config.validate_file(env.ctx, name, config.path(env.ctx, name));

		memory.checked[name] = { sig: here.sig, at: env.now(), valid: check.valid,
			detail: check.valid ? '' : reason(check.output) };
	}

	return memory.checked[name].valid ? null : { code: 'invalid-here', detail: memory.checked[name].detail };
}

function publish(env, memory, me, name, here, known, at) {
	let made = pair.successor(known, me, at, env.random(), here.content);

	memory.state.items[name] = made;
	memory.known[name] = remember(made, here.text, length(pair.peer_names(name, here.parsed)) > 0);
	delete memory.refused[name];

	return made;
}

// The word of a node on an item that is in its file.
function in_file(env, memory, name, item, here) {
	let before = memory.words[name];

	// Once in force, it stays so in the state: whether the daemon is well
	// today is told elsewhere, and need not be written to flash.
	if (before?.version == item.version && before.state == 'runs')
		return before;

	return { version: item.version, ...activity(env, memory, name, here.mtime) };
}

function settle(env, memory, me, name, own, words) {
	let item = memory.state.items[name];
	let daemon = name == pair.SERVICES ? { installed: true } : env.daemon(name);

	if (!daemon.installed) {
		if (!item)
			return null;

		return daemon.enabled ?
			{ version: item.version, state: 'refused', code: 'not-installed', detail: config.CONFIGS[name].binary } :
			{ version: item.version, state: 'absent' };
	}

	let here = local(env, name, own);

	if (item && here.exists && !here.code && here.text == item_text(name, item)) {
		memory.known[name] = remember(item, here.text, length(pair.peer_names(name, here.parsed)) > 0);
		delete memory.refused[name];

		return in_file(env, memory, name, item, here);
	}

	let known = memory.known[name];
	let edit = known;

	// A node that has not been in the pair takes what the pair has. It adds
	// only what the pair does not have.
	if (here.exists && (known ? here.code || here.text != known.text : !item)) {
		let against = objection(env, memory, name, here);

		edit = pair.successor(known, me, here.mtime, env.random(), here.content ?? '');

		if (!item || pair.later(item, edit) == edit) {
			if (against) {
				// Of a daemon that is switched off, the pair may well have no
				// configuration. The example of the Control Agent's package
				// is one that Kea does not accept as it is.
				if (!item && !daemon.enabled && !daemon.running)
					return null;

				return { version: known?.version ?? '', state: 'blocked', ...against };
			}

			item = publish(env, memory, me, name, here, known, here.mtime);
			env.log(`${name}: an edit made on this node goes to the pair`);

			return in_file(env, memory, name, item, here);
		}
	}

	return item ? take(env, memory, me, name, item, here, own, edit, words) : null;
}

// ---- one look -----------------------------------------------------------------------

// The name of this node in the pair.
function own_name(env, memory, own) {
	if (own.name != '')
		return own.name;

	for (let name in [ 'dhcp4', 'dhcp6' ]) {
		let item = memory.state.items[name];
		let made = item ? pair.adopt(name, json(item.content), own, null) : null;

		if (made?.config && pair.own_name(name, made.config) != '')
			return pair.own_name(name, made.config);
	}

	return env.label();
}

// Make the configuration of this node that of the pair.
function start(env, memory, me, own) {
	let now = env.now();

	memory.state.enabled = true;
	memory.state.changed = max(now, memory.state.changed + 1);
	memory.refused = {};

	for (let name in pair.ITEMS) {
		if (name != pair.SERVICES && !env.daemon(name).installed)
			continue;

		let here = local(env, name, own);
		let item = memory.state.items[name];

		if (!here.exists || objection(env, memory, name, here))
			continue;

		if (!item || here.text != item_text(name, item))
			publish(env, memory, me, name, here, item, now);
	}
}

function write_shared(env, content) {
	let file = shared_file(env.ctx);
	let former = fs.stat(file)?.mtime ?? 0;
	let next = fs.dirname(file) + '/.kea-pair.new';

	if (!config.write_private(next, content)) {
		fs.unlink(next);
		return false;
	}

	// The transport keeps the newer of two files. This one was made from the
	// other and must not lose to it because a clock went back.
	if (former >= env.now())
		env.date(next, former + 1);

	if (!fs.rename(next, file)) {
		fs.unlink(next);
		return false;
	}

	return true;
}

// Look once at the pair and at the files of this node, and do what is to be
// done. Returns { enabled, code, settled }: "code" when the shared file is
// of a later release and was left alone, "settled" when nothing is open.
export function step(env, memory) {
	let ctx = env.ctx;
	let actions = requested(ctx);
	let sections = env.sections();
	let read = sections ? pair.decode(sections) : {};

	if (read.code == 'newer')
		return { enabled: true, code: 'newer', settled: false };

	memory.state = pair.merge(memory.state, read.state);

	for (let action in actions)
		fs.unlink(request_file(ctx, action));

	let own = env.own();
	let me = own_name(env, memory, own);

	own.name = me;

	if ('stop' in actions) {
		memory.state.enabled = false;
		memory.state.changed = max(env.now(), memory.state.changed + 1);
	}

	if ('seen' in actions)
		memory.state.seen = max(env.now(), memory.state.seen,
			...map(pair.verdict(memory.state, env.now()).lost, entry => entry.at));

	if ('retry' in actions)
		memory.state.retry = max(env.now(), memory.state.retry + 1);

	// Asked for on one node, done on the one that refused something.
	if (memory.state.retry != memory.retried) {
		memory.refused = {};
		memory.checked = {};
		memory.retried = memory.state.retry;
	}

	if ('start' in actions)
		start(env, memory, me, own);

	// Where a pair is started, on which node, says whose configuration it
	// is to have. The other node joins with nothing of its own, also when
	// it was in the pair before and was changed since.
	if (memory.state.enabled && memory.since != memory.state.changed) {
		if (!('start' in actions))
			memory.known = {};

		memory.since = memory.state.changed;
	}

	if (memory.state.enabled) {
		let words = {};

		for (let name in pair.ITEMS) {
			let word = settle(env, memory, me, name, own, words);

			if (word)
				words[name] = word;
		}

		memory.words = words;
		memory.lost = slice(filter(memory.lost, entry => entry.at > memory.state.seen), 0, 5);
		pair.speak(memory.state, me, env.label(), words, memory.lost);
	}

	save_memory(ctx, memory);

	// Nothing is written on a router whose nodes were never made a pair.
	if (memory.state.changed > 0) {
		let content = pair.encode(memory.state);

		if (!read.state || content != pair.encode(read.state)) {
			if (write_shared(env, content))
				env.push();
		}
	}

	let open = filter(keys(memory.words), name => !(memory.words[name].state in pair.IN_FORCE));

	return { enabled: memory.state.enabled, settled: !length(open) };
};

// ---- the start of the system ----------------------------------------------------------

// A node that was away has the configuration of the day it left. When the
// system starts, its DHCP servers are told not to answer until the
// partner was asked for a newer one. They are told for a limited time, so
// that they serve by themselves should this program end; and a partner
// that does not answer is not waited for longer than that.
const HOLD = 30;

export function return_to_pair(env, memory) {
	let held = {};
	let deadline = env.now() + HOLD;

	if (!memory.state.enabled)
		return step(env, memory);

	memory.refused = {};

	let hold = () => {
		for (let name in [ 'dhcp4', 'dhcp6' ])
			if (!held[name] && env.daemon(name).running && env.status(name).reachable) {
				held[name] = env.command(name, {
					command: 'dhcp-disable', arguments: { 'max-period': max(deadline - env.now(), 1) }
				})?.result == 0;
			}
	};

	let reached = false;

	while (!reached && env.now() < deadline) {
		hold();
		reached = env.push();

		if (!reached)
			env.sleep(1000);
	}

	// The partner may have had to put its newer state over an older file of
	// this node first.
	if (reached) {
		hold();
		env.sleep(3000);
		env.push();
	}

	env.log(reached ? 'back in the pair, the partner was asked for its configuration' :
		'the partner cannot be reached, serving with the configuration of this node');

	let found = step(env, memory);

	for (let name, done in held)
		if (done)
			env.command(name, { command: 'dhcp-enable' });

	return found;
};

// ---- for the pages ---------------------------------------------------------------------

// What the pages show. Nothing of the configuration itself is in it.
export function report(env) {
	let ctx = env.ctx;
	let memory = load_memory(ctx);
	let sections = env.sections();
	let read = sections ? pair.decode(sections) : {};
	let state = pair.merge(memory.state, read.state);
	let own = env.own();
	let peers = {};

	for (let name in [ 'dhcp4', 'dhcp6' ]) {
		let parsed = jsonc.parse(fs.readfile(config.path(ctx, name)) ?? '').config;

		for (let peer in pair.peer_names(name, parsed))
			peers[peer] = true;
	}

	let me = own_name(env, { state }, own);
	let found = pair.verdict(state, env.now());
	let names = length(peers) ? sort(keys(peers)) : pair.members(state);
	let items = {};

	for (let name, item in state.items)
		items[name] = { version: item.version, time: item.time, author: item.author };

	return {
		// Whether this node is one of several servers
		pair: length(names) > 1,
		enabled: state.enabled,
		me,
		nodes: map(names, name => ({ name, label: state.nodes[name]?.label ?? '', me: name == me })),
		items,
		service: env.service_running(),
		transport: env.transport(),
		file: read.code ?? 'ok',
		now: env.now(),
		...found
	};
};
