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
// - a node that serves takes it only while the partner can stand in for it;
// - a node whose Kea does not come up with it, loses a socket by it or loses
//   the partner by it goes back to the file it had and says so. What it has
//   to go back to is noted before, so that it does also when this program
//   was ended meanwhile.
//
// Durations are measured with env.mono(), which no setting of the clock
// moves: a router has no clock of its own and gets the time from the
// network some time after its start.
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

// Seconds Kea gets to follow the signal of a reload, and seconds a daemon
// may be gone, as in a restart, before that is told.
const FOLLOW = 5;
const RESTART = 30;

// Milliseconds one session with the partner may take where something waits
// for it.
const SESSION = 5000;

// Seconds after which Kea is asked again about a file it refused.
const CHECK_AGAIN = 50;

// The states of high availability in which a server does its part. In the
// others it is still starting: it looks for its partner and takes over the
// leases, and answers no client.
const SETTLED = [ 'hot-standby', 'load-balancing', 'partner-down', 'passive-backup', 'backup',
	'communication-recovery', 'in-maintenance', 'partner-in-maintenance', 'terminated' ];

// Those in which a server answers the clients of a partner that is gone, or
// will once it notices. One in maintenance does not, and "terminated" ends
// high availability until both are started again.
const STANDS_IN = [ 'hot-standby', 'load-balancing', 'partner-down', 'communication-recovery',
	'partner-in-maintenance' ];

const DHCP = [ 'dhcp4', 'dhcp6' ];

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
//   words, lost               what this node says: see pair.uc
//   since                     the start of the pair this node takes part in
//   retried                   the last request to try again it followed
//   arrived: { ITEM: ... },   when each version was first seen here
//   trial                     the version Kea is being tried with, and what
//                             to go back to: see try_out()
//
// and for as long as the program runs
//   checked: { ITEM: ... },   the last file Kea was asked about
//   pressed: { ITEM: ... },   the last file Kea was told to read
//   loaded: { ITEM: ... },    the last file Kea was seen to have read, with
//                             the hash of what it had then
//   heard: { ITEM: ... },     the sockets it could not open, with this
//                             version and with the one before
//   silent, down: { ITEM: }   since when it does not answer or is gone
// }

const PASSING = { checked: {}, pressed: {}, loaded: {}, heard: {}, silent: {}, down: {} };

function item_text(name, item) {
	return name == pair.SERVICES ? item.content : pair.comparable(name, jsonc.parse(item.content).config);
}

// The memory as it is in the file.
function read_memory(ctx) {
	let read = null;

	try {
		read = json(fs.readfile(memory_file(ctx)) ?? '');
	}
	catch (e) {
	}

	read = object(read);

	let state = { ...pair.empty(), ...object(read.state) };

	return {
		state: { ...state, items: object(state.items), nodes: object(state.nodes) },
		known: object(read.known),
		refused: object(read.refused),
		words: object(read.words),
		lost: type(read.lost) == 'array' ? read.lost : [],
		since: +read.since || 0,
		retried: +read.retried || 0,
		arrived: object(read.arrived),
		trial: type(read.trial) == 'object' ? read.trial : null
	};
}

export function load_memory(ctx) {
	let memory = read_memory(ctx);

	for (let name, known in memory.known)
		known.text ??= item_text(name, memory.state.items[name]);

	return { ...memory, ...json(sprintf('%J', PASSING)) };
};

function save_memory(ctx, memory) {
	let file = memory_file(ctx);
	let saved = { ...memory, known: {} };

	for (let name in keys(PASSING))
		delete saved[name];

	// The text of the version that is in the state is not written twice.
	for (let name, known in memory.known)
		saved.known[name] = known.version == memory.state.items[name]?.version ? { ...known, text: null } : known;

	let content = sprintf('%J\n', saved);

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

// An item as this node has it: { exists, mtime, sig, raw } with { text,
// content, parsed } when it can be shared, or { code, detail } when it cannot.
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

	let found = { exists: true, mtime: fs.stat(file)?.mtime ?? 0, sig, raw: content };
	let part = pair.share(name, content, own);

	if (part.code)
		return { ...found, code: part.code, detail: part.detail };

	// A copy of the partner's file: both servers would go by one name.
	let expected = pair.misnamed(name, part.parsed, own);

	if (expected)
		return { ...found, code: 'wrong-name', detail: expected };

	return {
		...found,
		text: pair.comparable(name, part.config),
		content: jsonc.stringify(part.config),
		parsed: part.parsed
	};
}

// The name of this server in its own files, or ''.
export function server_name(ctx) {
	for (let name in DHCP) {
		let found = pair.own_name(name, jsonc.parse(fs.readfile(config.path(ctx, name)) ?? '').config);

		if (found != '')
			return found;
	}

	return '';
};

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

// The first line that says something in what Kea said, without the secrets
// it quotes: it goes to the partner and to everybody who may see the pages.
// "content" is the configuration it is about, when no file has it.
function reason(ctx, output, content) {
	for (let line in split(text(output), '\n'))
		if (trim(line) != '')
			return substr(config.mask_known(ctx, trim(line), content), 0, 400);

	return '';
}

// ---- the daemons -----------------------------------------------------------------

// Whether a daemon has read its file as it is now, by the times. "here" is
// the file, with its revision, time and comparable text.
//
// Kea tells how long ago it last read a file, in whole seconds. When this
// application told it to since, the note on that says which file it was. A
// reload from elsewhere is known by the time alone, and two seconds remain
// in which that does not decide. Then it is looked at whether Kea still has
// what it had when it last ran with a known file.
function read_since(env, memory, name, here, status) {
	let asked = env.asked(name);

	if (asked && asked.sig == here.sig && status.reload <= asked.ago)
		return true;

	let read_at = env.now() - status.reload;

	if (read_at < here.mtime || read_at > here.mtime + 1)
		return read_at > here.mtime;

	let last = memory.loaded[name];

	// The reload was one for another state of the file, and nobody looked
	// since what Kea had then.
	if (asked && asked.sig != here.sig && status.reload <= asked.ago && asked.ago - status.reload <= FOLLOW &&
	    !(last?.at >= asked.at))
		return false;

	return (last?.hash ?? '') == '' || env.hash(name) != last.hash;
}

// The same, also for a file that was changed and changed back: Kea has not
// read it again, and runs with just that.
function has_read(env, memory, name, here, status) {
	let last = memory.loaded[name];

	return read_since(env, memory, name, here, status) ||
		(here.text != null && last?.text == here.text && last.hash != '' && env.hash(name) == last.hash);
}

function note_loaded(env, memory, name, here) {
	if (memory.loaded[name]?.sig != here.sig)
		memory.loaded[name] = { sig: here.sig, at: env.mono(), hash: env.hash(name), text: here.text };
}

// The state of a daemon that has not read its file since it was written.
//
// A reload does not always reach it: procd sends its signal only when the
// file differs from the one it saw last. A file that was written again as
// it was could stay "not applied" for ever. So when somebody asked for a reload of this very file and nothing
// came of it, Kea itself is told to read it, once for each time it was
// asked for. Its answer also says why it does not load a file.
function unread(env, memory, name, here) {
	let asked = env.asked(name);

	if (!asked || asked.sig != here.sig || asked.ago < FOLLOW)
		return { state: 'written' };

	if (memory.pressed[name]?.asked != asked.at || memory.pressed[name].sig != here.sig) {
		let reply = env.command(name, { command: 'config-reload' });

		memory.pressed[name] = { asked: asked.at, sig: here.sig,
			error: reply?.result > 0 ? (reason(env.ctx, reply.text) || 'config-reload') : '' };
	}

	return memory.pressed[name].error == '' ? { state: 'written' } :
		{ state: 'failed', code: 'not-loaded', detail: memory.pressed[name].error };
}

// What a daemon says about the sockets it could not open.
function socket_errors(status) {
	if (!(status.sockets?.status in [ 'failed', 'retrying' ]))
		return [];

	return length(status.sockets.errors ?? []) ? status.sockets.errors : [ '' ];
}

// Whether a daemon runs with its file: { state, code, detail, errors }.
//   off        it is switched off
//   stopped    somebody stopped it
//   runs       it has read the file and does its part
//   written    it runs with what it read before
//   starting   it has read the file and is not ready yet
//   failed     it does not run, or runs and cannot serve
// "errors" are those of its sockets, once it has read the file.
function activity(env, memory, name, here) {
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

		memory.silent[name] ??= env.mono();

		return env.mono() - memory.silent[name] > SILENT ? { state: 'failed', code: 'no-answer' } : { state: 'starting' };
	}

	delete memory.silent[name];

	if (!has_read(env, memory, name, here, status))
		return unread(env, memory, name, here);

	note_loaded(env, memory, name, here);

	let errors = socket_errors(status);
	let deaf = { code: 'sockets', detail: errors[0], errors };

	if (status.sockets?.status == 'failed')
		return { state: 'failed', ...deaf };

	for (let relation in (status.ha ?? []))
		if (!(relation.local.state in SETTLED))
			return { state: 'starting', errors };

	// Kea tries again to open a socket, as often as its file says.
	if (length(errors))
		return { state: 'starting', ...deaf };

	return { state: 'runs', errors };
}

// The errors of "now" that were not there before.
function added(now, before) {
	return filter(now ?? [], error => !(error in (before ?? [])));
}

function note_sockets(memory, name, version, errors) {
	let last = memory.heard[name];

	memory.heard[name] = last?.version == version ? { ...last, errors } : { version, errors, before: last?.errors };
}

// What a node says of an item, from what activity() found. "old" tells
// that the sockets it cannot open were lost before this version: that is a
// fault of the node, such as an interface without an address or another
// DHCP server on it, and not one of the version.
function word_of(memory, name, version, found) {
	let word = { version, state: found.state };

	if (found.code) {
		word.code = found.code;
		word.detail = text(found.detail);
	}

	if (found.errors)
		note_sockets(memory, name, version, found.errors);

	if (found.code == 'sockets')
		word.old = memory.heard[name].before == null || !length(added(found.errors, memory.heard[name].before));

	return word;
}

// Whether this node has to go on serving because the partner cannot stand
// in for it.
function alone(status) {
	for (let relation in (status.reachable ? status.ha : [])) {
		if (relation.mode == 'passive-backup' || !(relation.local.state in SETTLED))
			continue;

		if (!relation.remote.in_touch || relation.remote.interrupted || !(relation.remote.state in STANDS_IN))
			return true;
	}

	return false;
}

function in_maintenance(status) {
	return length(filter(status.reachable ? status.ha : [], relation => relation.local.state == 'in-maintenance')) > 0;
}

// Whether a server and its partner reach each other.
function in_contact(status) {
	for (let relation in (status.ha ?? []))
		if (relation.mode != 'passive-backup' &&
		    (!relation.remote.in_touch || relation.remote.interrupted || relation.local.state == 'partner-down'))
			return false;

	return true;
}

// Whether another node runs a version, so that this one may take it. A
// socket that did not open before either does not keep it from the other
// node, which looks after its own; one that is lost by the version does.
function runs_elsewhere(state, me, name, version) {
	for (let node, word in state.nodes) {
		let said = word.items[name];

		if (node != me && said?.version == version &&
		    (said.state in pair.IN_FORCE || (said.code == 'sockets' && said.old)))
			return true;
	}

	return false;
}

// Another daemon of this node with a change that was saved and not applied,
// or null. /etc/init.d/kea has every daemon read its file, so a reload
// would apply that change along, which its user did not ask for.
function held_back(env, memory, name, own, words) {
	for (let other in config.CONFIG_ORDER) {
		if (other == name || !env.daemon(other).running)
			continue;

		let here = local(env, other, own);
		let status = here.exists ? env.status(other) : {};

		if (!status.reachable || has_read(env, memory, other, here, status))
			continue;

		if (here.code || here.text != memory.known[other]?.text ||
		    (words[other] ?? memory.words[other])?.state == 'written')
			return other;
	}

	return null;
}

// Wait for a daemon to come up with its file. Returns what activity() says
// in the end. The sockets it could not open before are not waited for.
function come_up(env, memory, name, here, before) {
	let found = null;
	let dead = 0;

	for (let waited = 0; waited < COME_UP; waited++) {
		env.sleep(1000);
		found = activity(env, memory, name, here);

		if (found.state in [ 'runs', 'off', 'stopped' ] || found.code == 'not-loaded' ||
		    (found.code == 'sockets' && !length(added(found.errors, before))))
			return found;

		// procd reports a daemon as gone for a moment while it restarts it.
		dead = found.state == 'failed' ? dead + 1 : 0;

		if (dead >= 5)
			return found;
	}

	return found;
}

// Whether a server finds its partner with the file it runs with. When it
// does not, the partner's node is asked: one that is away is no fault of the
// file.
function meets_partner(env, name) {
	for (let waited = 0; waited < COME_UP; waited++) {
		let status = env.status(name);

		if (!status.reachable || in_contact(status))
			return true;

		env.sleep(1000);
	}

	return !env.push(SESSION);
}

// ---- taking a version ------------------------------------------------------------

function refuse(memory, name, item, code, detail) {
	let word = { version: item.version, state: 'refused', code, detail: detail ?? '' };

	memory.refused[name] = word;

	return word;
}

// The note on an edit of this node that does not count, or null. "edit" is
// the version the node had, or its edit.
function replaced(env, me, name, item, edit, backup) {
	return edit && edit.author == me && !pair.follows(item, edit.version) ?
		{ item: name, time: edit.time, by: item.author, backup, at: max(env.now(), item.time) } : null;
}

function take_services(env, memory, me, name, item, own, edit, words) {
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

	let kea_runs = length(filter(config.CONFIG_ORDER, daemon => env.daemon(daemon).running)) > 0;
	let other = kea_runs ? held_back(env, memory, null, own, words) : null;

	if (other)
		return { version: item.version, state: 'waits', code: 'unapplied', detail: config.CONFIGS[other].binary };

	for (let daemon in differ)
		if (!env.set_service(daemon, wanted[daemon]))
			return refuse(memory, name, item, 'not-written');

	if (kea_runs)
		env.reload();

	let note = replaced(env, me, name, item, edit, '');

	if (note)
		unshift(memory.lost, note);

	memory.known[name] = remember(item, item.content, false);

	return { version: item.version, state: 'runs' };
}

// See whether Kea runs with the version of memory.trial, whose file is in
// place, and go back to the former file when it does not. Returns the word
// of the node on it.
//
// memory.trial is { name, version, author, backup, written, former, errors,
// silent, dead, contact, lost }: the backup to go back to, the revision of
// the file, the version known before, how the daemon was with that, whether
// it should reach its partner, and the note on an edit that was replaced.
function try_out(env, memory) {
	let ctx = env.ctx;
	let trial = memory.trial;
	let name = trial.name;
	let file = config.path(ctx, name);
	let here = { sig: trial.written, mtime: fs.stat(file)?.mtime ?? 0, text: memory.known[name]?.text };
	let found = come_up(env, memory, name, here, trial.errors);
	let fresh = added(found.errors, trial.errors);
	let code = 'does-not-run';
	let worse = found.code == 'sockets' ? length(fresh) > 0 :
		(found.code == 'no-answer' ? !trial.silent : found.state in [ 'failed', 'written' ]);

	if (!worse && trial.contact && found.state in [ 'runs', 'starting' ] && !meets_partner(env, name)) {
		worse = true;
		code = 'no-contact';
	}

	memory.trial = null;

	// Back to what this node ran with, unless somebody changed the file
	// meanwhile: that is an edit then, and the next look takes care of it.
	let back = worse && trial.backup != '' && !trial.dead ?
		config.locked(ctx, () => config.revision(file) == trial.written ?
			config.restore(ctx, name, trial.backup) : { result: false }) : null;

	if (!back?.result) {
		if (trial.lost)
			unshift(memory.lost, trial.lost);

		return word_of(memory, name, trial.version, found);
	}

	env.log(`${name}: did not come up with the version of ${trial.author}, back to the former file`);

	if (trial.former)
		memory.known[name] = trial.former;
	else
		delete memory.known[name];

	let word = refuse(memory, name, trial, code, fresh[0] ?? (code == 'no-contact' ? '' : found.detail));

	save_memory(ctx, memory);
	env.reload();

	return word;
}

// A trial this program did not see the end of.
function resume(env, memory) {
	let name = memory.trial.name;
	let file = config.path(env.ctx, name);

	if (config.revision(file) != memory.trial.written) {
		memory.trial = null;
		return;
	}

	let status = env.daemon(name).running ? env.status(name) : {};

	env.log(`${name}: looking after the version of ${memory.trial.author} that was put in place before`);

	if (status.reachable &&
	    !has_read(env, memory, name, { sig: memory.trial.written, mtime: fs.stat(file)?.mtime ?? 0 }, status))
		env.reload();

	try_out(env, memory);
}

// Put a version of the pair in place on this node. "here" is the node's
// file, "edit" the version the node had, or its edit that does not count.
function take(env, memory, me, name, item, here, own, edit, words) {
	let ctx = env.ctx;
	let waits = (code, detail) => ({ version: item.version, state: 'waits', code, detail: detail ?? '' });
	// Not remembered as refused: an interface may just not be up yet.
	let refused = (code, detail) => ({ version: item.version, state: 'refused', code, detail: detail ?? '' });

	if (memory.refused[name]?.version == item.version)
		return memory.refused[name];

	if (name == pair.SERVICES)
		return take_services(env, memory, me, name, item, own, edit, words);

	let made = pair.adopt(name, json(item.content), own, here.parsed ?? null);

	if (made.code)
		return refused(made.code, made.detail);

	let content = jsonc.stringify(made.config);
	let again = pair.share(name, content, own);

	// The file has to be the same version when it is read again, or it would
	// count as an edit of this node and the two would never agree.
	if (again.code || pair.comparable(name, again.config) != item_text(name, item))
		return refused(again.code ?? 'foreign-address', again.detail);

	let daemon = env.daemon(name);
	let reads = daemon.running || daemon.died;
	let status = daemon.running ? env.status(name) : {};
	let contact = status.reachable ? in_contact(status) : false;

	if (daemon.running) {
		if (!runs_elsewhere(memory.state, me, name, item.version))
			return waits('author');

		if (in_maintenance(status))
			return waits('maintenance');

		if (name in DHCP && alone(status)) {
			// The servers may have lost each other because the partner has
			// another port or address for this by now. Then they find each
			// other again when this node has it too.
			if (pair.relations_text(name, made.config) == pair.relations_text(name, here.parsed) || !env.push(SESSION))
				return waits('partner-away');

			contact = true;
		}
	}

	let other = reads ? held_back(env, memory, name, own, words) : null;

	if (other)
		return waits('unapplied', config.CONFIGS[other].binary);

	let file = config.path(ctx, name);
	let saved = config.locked(ctx, () => config.revision(file) == (here.sig ?? '') ?
		config.save(ctx, name, content) : { result: false, busy: true });

	if (!saved.result) {
		if (saved.busy || !(saved.validation || match(text(saved.error), /^refused: /)))
			return waits('busy', text(saved.error));

		return refuse(memory, name, item, 'invalid',
			reason(ctx, saved.validation, content) || reason(ctx, saved.error, content));
	}

	let note = replaced(env, me, name, item, edit, saved.backup);
	let former = memory.known[name];
	let written = config.revision(file);

	memory.known[name] = remember(item, item_text(name, item), length(pair.peer_names(name, made.config)) > 0);

	if (!reads) {
		if (note)
			unshift(memory.lost, note);

		return word_of(memory, name, item.version, activity(env, memory, name, { sig: written, mtime: 0 }));
	}

	memory.trial = {
		name, version: item.version, author: item.author, backup: saved.backup, written, former,
		errors: status.reachable ? socket_errors(status) : [],
		silent: daemon.running && !status.reachable,
		dead: daemon.died,
		contact, lost: note
	};

	if (status.reachable)
		note_sockets(memory, name, former?.version ?? '', memory.trial.errors);

	save_memory(ctx, memory);
	env.log(`${name}: taking the version of ${item.author}`);
	env.reload();

	return try_out(env, memory);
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
	if (last?.raw != here.raw || (!last.valid && env.mono() - last.at >= CHECK_AGAIN)) {
		let check = config.validate_file(env.ctx, name, config.path(env.ctx, name));

		memory.checked[name] = { raw: here.raw, at: env.mono(), valid: check.valid,
			detail: check.valid ? '' : reason(env.ctx, check.output, here.raw) };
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

	if (before?.version != item.version || before.state != 'runs' || name == pair.SERVICES)
		return word_of(memory, name, item.version, activity(env, memory, name, here));

	// Kea has read this version, and reads it again whenever it starts. How
	// high availability is doing is told elsewhere, and need not be written
	// to flash. That it does not run at all is told, once it is no restart.
	if (env.daemon(name).running) {
		let status = env.status(name);

		delete memory.down[name];

		if (status.reachable) {
			note_loaded(env, memory, name, here);
			note_sockets(memory, name, item.version, socket_errors(status));
		}

		return before;
	}

	memory.down[name] ??= env.mono();

	if (env.mono() - memory.down[name] < RESTART)
		return before;

	delete memory.down[name];

	return word_of(memory, name, item.version, activity(env, memory, name, here));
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

// The name of this node in the pair. Its addresses tell best: the name in
// its file may be that of the partner, when the file was copied from there.
// "files" are the parsed files of the DHCP servers, "shared" those of the
// pair.
function own_name(env, files, shared, own) {
	for (let from in [ files, shared ])
		for (let name in DHCP) {
			let found = pair.name_here(name, from[name], own);

			if (found != '')
				return found;
		}

	return own.name != '' ? own.name : env.label();
}

function dhcp_files(ctx) {
	let found = {};

	for (let name in DHCP)
		found[name] = jsonc.parse(fs.readfile(config.path(ctx, name)) ?? '').config;

	return found;
}

function dhcp_items(state) {
	let found = {};

	for (let name in DHCP)
		found[name] = state.items[name] ? jsonc.parse(state.items[name].content).config : null;

	return found;
}

function identity(env, memory) {
	let own = env.own();

	own.name = own_name(env, dhcp_files(env.ctx), dhcp_items(memory.state), own);

	return own;
}

// What keeps the files of this node from being those of a pair: null, or
// { item, code, detail }. Without a file that cannot be shared a pair would
// be started that has none, and take that of the partner.
export function start_objection(env, memory) {
	memory ??= load_memory(env.ctx);

	let own = identity(env, memory);

	for (let name in config.CONFIG_ORDER) {
		let daemon = env.daemon(name);

		if (!daemon.installed || !(daemon.enabled || daemon.running))
			continue;

		let here = local(env, name, own);
		let against = here.exists ? objection(env, { known: {}, checked: memory.checked }, name, here) : null;

		if (against)
			return { item: name, code: against.code, detail: against.detail ?? '' };
	}

	return null;
};

// Make the configuration of this node that of the pair. Of a file this node
// does not have, the pair keeps the one it has or gets that of the partner.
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

		if (!here.exists || objection(env, { known: {}, checked: memory.checked }, name, here))
			continue;

		if (!item || here.text != item_text(name, item))
			publish(env, memory, me, name, here, item, now);
	}
}

// A node that has no memory, as after an upgrade of the system that did not
// keep it, may still find its own word on the pair in the shared file. What
// it said to have in its file is what it had, and a file that differs is an
// edit made since.
function recall(memory, me) {
	let word = memory.state.nodes[me];

	if (memory.since || !memory.state.enabled || !word || word.left || word.since != memory.state.changed)
		return;

	memory.since = word.since;

	for (let name, item in memory.state.items)
		if (word.items[name]?.version == item.version &&
		    !(word.items[name].state in [ 'refused', 'waits', 'blocked', 'absent' ]))
			memory.known[name] = remember(item, item_text(name, item),
				length(pair.peer_names(name, jsonc.parse(item.content).config)) > 0);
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

// The state in the shared file: { state }, { code }, or {} without a file.
function read_shared(env) {
	let sections = env.sections();

	return sections ? pair.decode(sections) : {};
}

// Look once at the pair and at the files of this node, and do what is to be
// done. Returns { enabled, code, settled }: "code" when the shared file is
// of a later release and was left alone, "settled" when nothing is open.
export function step(env, memory) {
	let ctx = env.ctx;
	let actions = requested(ctx);
	let seen = config.revision(shared_file(ctx));
	let read = read_shared(env);

	for (let action in actions)
		fs.unlink(request_file(ctx, action));

	if (read.code == 'newer')
		return { enabled: true, code: 'newer', settled: false };

	memory.state = pair.merge(memory.state, read.state);

	if (memory.trial)
		resume(env, memory);

	let own = identity(env, memory);
	let me = own.name;

	recall(memory, me);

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

	if ('start' in actions) {
		let against = start_objection(env, memory);

		if (against) {
			env.log(`the pair is not started from this node: ${against.item}: ${against.code} ${against.detail}`);
			actions = filter(actions, action => action != 'start');
		}
		else {
			start(env, memory, me, own);
		}
	}

	// Where a pair is started, on which node, says whose configuration it
	// is to have. The other node joins with nothing of its own, also when
	// it was in the pair before and was changed since.
	if (memory.state.enabled && memory.since != memory.state.changed) {
		if (!('start' in actions))
			memory.known = {};

		memory.since = memory.state.changed;
		memory.arrived = {};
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

		let kept = {};

		for (let entry in memory.lost)
			if (text(entry.backup) != '')
				kept[entry.item] = [ ...(kept[entry.item] ?? []), entry.backup ];

		config.keep_backups(ctx, kept);
	}

	// This may have taken a minute, and the partner said something meanwhile.
	if (config.revision(shared_file(ctx)) != seen) {
		read = read_shared(env);

		if (read.code == 'newer')
			return { enabled: true, code: 'newer', settled: false };

		memory.state = pair.merge(memory.state, read.state);
	}

	for (let name, item in memory.state.items)
		if (memory.arrived[name]?.version != item.version)
			memory.arrived[name] = { version: item.version, at: env.now() };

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

	return { enabled: memory.state.enabled, settled: !length(open) && !length(memory.down) };
};

// The application is being removed from this node: tell the partner, which
// would otherwise go on calling the pair identical.
export function leave(env, memory) {
	let read = read_shared(env);

	if (!read.state && !memory.state.changed || read.code == 'newer')
		return;

	memory.state = pair.merge(memory.state, read.state);
	pair.say_goodbye(memory.state, identity(env, memory).name);

	if (write_shared(env, pair.encode(memory.state)))
		env.push(SESSION);
};

// ---- the start of the system ----------------------------------------------------------

// A node that was away has the configuration of the day it left. When the
// system starts, its DHCP servers are told not to answer until the
// partner was asked for a newer one. They are told for a limited time, so
// that they serve by themselves should this program end; and a partner
// that does not answer is not waited for longer than that.
//
// The time limit is Kea's, and Kea forgets it when it reads its files while
// it is held: it would then never answer again. So it is noted who is held,
// and whoever comes next lets go: this program when it is started again,
// or its init script when the service is stopped.
const HOLD = 30;

function held_file(ctx) {
	return fs.dirname(ctx.lock_file) + '/pair-held';
}

function hold(env, seconds) {
	for (let name in DHCP) {
		if (!env.daemon(name).running)
			continue;

		config.mkdir_p(fs.dirname(held_file(env.ctx)), 0o700);
		config.write_private(held_file(env.ctx), '');
		env.command(name, { command: 'dhcp-disable', arguments: { 'max-period': seconds } });
	}
}

// Let the DHCP servers answer again. Returns false when one of them could
// not be told: it has to be tried again then.
export function release(env) {
	if (!fs.access(held_file(env.ctx)))
		return true;

	for (let name in DHCP)
		if (env.daemon(name).running && env.command(name, { command: 'dhcp-enable' })?.result != 0)
			return false;

	fs.unlink(held_file(env.ctx));

	return true;
};

export function return_to_pair(env, memory) {
	let deadline = env.mono() + HOLD;

	if (!memory.state.enabled)
		return step(env, memory);

	memory.refused = {};

	let reached = false;

	// Told again and again: Kea may only just have come up, and may have
	// read its files since.
	while (!reached && env.mono() < deadline) {
		hold(env, deadline - env.mono());
		reached = env.push(SESSION);

		if (!reached)
			env.sleep(1000);
	}

	// The partner may have had to put its newer state over an older file of
	// this node first.
	if (reached) {
		for (let i = 0; i < 3; i++) {
			hold(env, HOLD);
			env.sleep(1000);
		}

		env.push(SESSION);
		hold(env, HOLD);
	}

	env.log(reached ? 'back in the pair, the partner was asked for its configuration' :
		'the partner cannot be reached, serving with the configuration of this node');

	let found = step(env, memory);

	release(env);

	return found;
};

// ---- for the pages ---------------------------------------------------------------------

// What the pages ask every few seconds, from files that seldom change. rpcd
// answers one call after the other and keeps this module loaded, so what
// was read from them is kept until one of them changes.
let last_read = null;

function read_all(env) {
	let ctx = env.ctx;
	let files = [ shared_file(ctx), memory_file(ctx), ...map(DHCP, name => config.path(ctx, name)) ];
	let key = join('|', map(files, file => file + ' ' + config.revision(file)));

	if (last_read?.key == key)
		return last_read;

	let memory = read_memory(ctx);
	let read = read_shared(env);
	let state = pair.merge(memory.state, read.state);
	let here = dhcp_files(ctx);
	let shared = dhcp_items(state);
	let peers = [];

	for (let name in DHCP) {
		here[name] = pair.servers(name, here[name]);
		shared[name] = pair.servers(name, shared[name]);

		if (!length(peers))
			peers = pair.peer_names(name, here[name]);
	}

	let members = pair.members(state);

	// The configurations themselves are large, and not needed any more.
	for (let name, item in state.items)
		item.content = '';

	last_read = { key, file: read.code ?? 'ok', arrived: memory.arrived, state, here, shared, peers, members };

	return last_read;
}

// What the pages show. Nothing of the configuration itself is in it.
export function report(env) {
	let all = read_all(env);
	let state = all.state;
	let me = own_name(env, all.here, all.shared, env.own());
	let found = pair.verdict(state, env.now(), all.arrived, all.members);
	let names = length(all.peers) ? all.peers : all.members;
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
		file: all.file,
		now: env.now(),
		...found
	};
};
