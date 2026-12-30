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
import { match_line } from 'luci.kea.expr';
import * as jsonc from 'luci.kea.jsonc';
import * as net from 'luci.kea.net';
import * as pair from 'luci.kea.pair';

// Seconds a daemon gets to come up with a new file, and seconds it may stay
// silent before that counts as a failure.
const COME_UP = 60;
const SILENT = 30;

// Seconds Kea gets to follow the signal of a reload, and seconds a daemon
// may be gone, as in a restart, before that is told.
const FOLLOW = 5;
const RESTART = 30;

// Seconds until Kea is told once more to read its file, when it gave no answer.
const AGAIN = 30;

// Milliseconds one session with the partner may take where something waits
// for it.
const SESSION = 5000;

// The same while the DHCP servers are held at the start of the system. A
// reload of Kea from elsewhere ends the hold, which is renewed after each
// session.
const SESSION_HELD = 2000;

// Seconds in which a node that is taken out of the pair tries to say so
const FAREWELL = 10;

// Seconds a slow router may need to get Kea started. Its own age lacks them,
// which looks like a clock that was set back.
const SLOW_START = 5;

// Seconds by which the clock has to be set to be told from a rounding, and how
// many times are remembered.
const CLOCK_NOISE = 0.25;
const CLOCK_STEPS = 20;

// Seconds after which nobody can say how often the clock was set meanwhile, and
// to what: the service looks every two seconds.
const UNWATCHED = 30;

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

// Why a daemon can never be asked, unlike one that does not answer now
const NO_SOCKET = [ 'no-control-socket', 'no-socket-module' ];

// What a node says of a server that nobody can reach there
const GONE = [ 'stopped', 'off', 'absent' ];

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
//   ran: { ITEM: ... },       the last text that was in force here, and whether it
//                             was a change made here: { text, made, instead, time }
//   loaded: { ITEM: ... },    the last file Kea was seen to have read, with
//                             the hash of what it had then, and what is known
//                             of its process: see save_seen()
//   heard: { ITEM: ... },     the sockets Kea could not open, with this
//                             version and with the one before, and whether
//                             this one ran with all of them
//   refused: { ITEM: word },  versions this node could not take
//   words, lost               what this node says: see pair.uc
//   since                     the start of the pair this node takes part in
//   retried                   the last request to try again it followed
//   arrived: { ITEM: ... },   when each version was first seen here
//   me, spoke                 the name of this node by its addresses, and the
//                             one it last spoke by in the pair
//   unnamed                   since when it does not know its name
//   trial                     the version Kea is being tried with, and what
//                             to go back to: see try_out()
//
// and for as long as the program runs
//   checked: { ITEM: ... },   the last file Kea was asked about
//   pressed: { ITEM: ... },   the last file Kea was told to read
//   silent, down: { ITEM: }   since when it does not answer or is gone
//   self                      the name this node goes by at the moment
//   clock                     when the clock was set, see watch_clock()
//   reads: { ITEM: ... }      when Kea read a file last, see note_read()
//   files: { ITEM: ... }      between which looks a file was changed last, see
//                             note_file()
// }

const PASSING = { returning: false, pending: false, checked: {}, pressed: {}, silent: {}, down: {}, self: '',
	clock: null, reads: {}, files: {} };

// What a version of the pair says, as a text to compare, and what it says
// about high availability. Every look needs both, and they change only with
// the version.
let last_items = {};

function parsed_item(name, item) {
	if (last_items[name]?.content != item.content) {
		let parsed = jsonc.parse(item.content).config;

		last_items[name] = { content: item.content, text: pair.comparable(name, parsed),
			servers: pair.servers(name, parsed) };
	}

	return last_items[name];
}

function item_text(name, item) {
	return name == pair.SERVICES ? item.content : parsed_item(name, item).text;
}

// The notes of replaced() that a trial keeps. Up to 0.17.4 it was one note, or null.
function notes_of(kept) {
	return type(kept) == 'array' ? kept : (kept ? [ { ran: false, note: kept } ] : []);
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
		ran: object(read.ran),
		uncertain: object(read.uncertain),
		refused: object(read.refused),
		words: object(read.words),
		lost: type(read.lost) == 'array' ? read.lost : [],
		since: +read.since || 0,
		retried: +read.retried || 0,
		arrived: object(read.arrived),
		heard: object(read.heard),
		loaded: object(read.loaded),
		me: text(read.me),
		spoke: text(read.spoke),
		unnamed: +read.unnamed || 0,
		trial: type(read.trial) == 'object' ? { ...read.trial, lost: notes_of(read.trial.lost) } : null
	};
}

// What this program knows of the processes, for as long as the system runs: an
// update starts it again, and leaves Kea alone. It is in a file of its own that
// a restart of the system deletes. Numbers of processes and times since the
// start mean nothing after that, and could be those of others by chance.
//   { clock, reads, files, loaded: { ITEM: { sig, pid, started, bytes, kept } } }
//   bytes   what procd compares the file with, see procd_bytes()
//   kept    whether there is a copy of the file, see running_file()
export function seen_file(ctx) {
	return fs.dirname(ctx.lock_file) + '/kea-seen';
};

// Where a copy is kept of the file a daemon was last seen to run with. When a
// change is saved and not applied, the one in /etc/kea is another one. It holds
// the secrets, so nobody else can read it.
function running_file(ctx, name) {
	return fs.dirname(ctx.lock_file) + '/running-' + name;
}

function load_seen(ctx, memory) {
	let seen = null;

	try {
		seen = json(fs.readfile(seen_file(ctx)) ?? '');
	}
	catch (e) {
	}

	seen = object(seen);
	memory.clock = type(seen.clock?.steps) == 'array' ? seen.clock : null;
	memory.reads = object(seen.reads);
	memory.files = object(seen.files);

	for (let name, last in object(seen.loaded))
		if (last.sig && last.sig == memory.loaded[name]?.sig)
			memory.loaded[name] = { ...memory.loaded[name], ...last };
}

function save_seen(ctx, memory) {
	let file = seen_file(ctx);
	let seen = { clock: memory.clock, reads: memory.reads, files: memory.files, loaded: {} };

	for (let name, last in memory.loaded)
		seen.loaded[name] = { sig: last.sig, pid: last.pid, started: last.started, bytes: last.bytes, kept: last.kept };

	config.mkdir_p(fs.dirname(file), 0o700);

	if (!config.write_private(file + '.new', sprintf('%J\n', seen)) || !fs.rename(file + '.new', file))
		fs.unlink(file + '.new');
}

export function load_memory(ctx) {
	let memory = read_memory(ctx);

	for (let name, known in memory.known)
		known.text ??= item_text(name, memory.state.items[name]);

	for (let name, ran in memory.ran) {
		if (type(ran) != 'object')
			memory.ran[name] = ran = { text: ran };

		if (ran.text === true)
			ran.text = memory.known[name]?.text;
	}

	memory = { ...memory, ...json(sprintf('%J', PASSING)) };
	load_seen(ctx, memory);

	return memory;
};

function save_memory(ctx, memory) {
	let file = memory_file(ctx);
	let saved = { ...memory, known: {}, ran: {} };

	save_seen(ctx, memory);

	for (let name in keys(PASSING))
		delete saved[name];

	// No text is written twice: that of the version that is in the state, and that of the
	// version the node knows.
	saved.loaded = {};

	for (let name, last in memory.loaded)
		saved.loaded[name] = { sig: last.sig, hash: last.hash };

	for (let name, known in memory.known)
		saved.known[name] = known.version == memory.state.items[name]?.version ? { ...known, text: null } : known;

	for (let name, ran in memory.ran)
		saved.ran[name] = ran.text == memory.known[name]?.text ? { ...ran, text: true } : ran;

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
export function request(ctx, action, displayed) {
	if (!(action in ACTIONS))
		return { result: false, error: 'invalid action' };

	config.mkdir_p(fs.dirname(ctx.lock_file), 0o700);

	let content = '';

	if (action == 'seen') {
		let marks = {};

		for (let entry in (displayed ?? pair.verdict(read_memory(ctx).state, 0).lost))
			marks[entry.node] = max(marks[entry.node] ?? 0, +entry.at || 0);

		content = sprintf('%J', marks);
	}

	return config.write_private(request_file(ctx, action), content) ?
		{ result: true } : { result: false, error: 'cannot leave the request' };
};

export function requested(ctx) {
	return filter(ACTIONS, action => fs.access(request_file(ctx, action)));
};

// ---- the files of this node ------------------------------------------------------

// When something of this node was changed, for the order of the edits in the pair.
// A file can come with the time it had elsewhere, so that one does not count, and
// the clock may have been set back since. No edit is of the future: all that come
// after it would be of the same second then, and nobody could tell the later one.
function edited(env, at) {
	return min(at, env.now());
}

// An item as this node has it: { exists, changed, sig, raw } with { text,
// content, parsed } when it can be shared, or { code, detail } when it cannot.
function local(env, name, own) {
	if (name == pair.SERVICES) {
		let content = sprintf('%J', env.services());

		return { exists: true, changed: edited(env, env.services_time()), sig: '', text: content, content, parsed: {} };
	}

	let file = config.path(env.ctx, name);
	let stamp = config.stat_revision(file);

	if (!stamp)
		return { exists: false };

	let content = fs.readfile(file);
	let last = env.files?.[name];
	let sig = last && last.stamp == stamp && last.raw == content ? last.sig : config.revision(file);

	if (!sig || content == null || (last?.sig != sig && content != fs.readfile(file)))
		return { exists: true, code: 'busy' };

	// The rest is up to the file and to the name and addresses of the node.
	let of = sprintf('%J', own);

	if (last?.sig == sig && last.of == of)
		return last.found;

	let found = { exists: true, changed: edited(env, env.changed(name)), sig, raw: content };
	let part = pair.share(name, content, own);

	// A copy of the partner's file: both servers would go by one name.
	let expected = part.code ? null : pair.misnamed(name, part.parsed, own);

	if (part.code)
		found = { ...found, code: part.code, detail: part.detail };
	else if (expected)
		found = { ...found, code: 'wrong-name', detail: expected };
	else
		found = {
			...found,
			text: pair.comparable(name, part.config),
			content: jsonc.stringify(part.config),
			parsed: part.parsed
		};

	env.files ??= {};
	env.files[name] = { stamp, raw: content, sig, of, found };

	return found;
}

// What the files of the DHCP servers say about high availability, parsed,
// and the name of this server in them. The service asks every two seconds
// and rpcd for every page, so they are parsed again only when one changed,
// which the text tells and its time and size may not.
let last_files = null;

function dhcp_files(ctx) {
	let texts = map(DHCP, name => fs.readfile(config.path(ctx, name)) ?? '');

	if (!last_files || length(filter(texts, (content, i) => content != last_files.texts[i]))) {
		last_files = { texts, name: '', servers: {} };

		for (let i, name in DHCP) {
			let parsed = jsonc.parse(texts[i]).config;

			last_files.servers[name] = pair.servers(name, parsed);

			if (last_files.name == '')
				last_files.name = pair.own_name(name, parsed);
		}
	}

	return last_files;
}

// The name of this server in its own files, or ''.
export function server_name(ctx) {
	return dhcp_files(ctx).name;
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
// it quotes. Only administrators receive the text in a report.
// "content" is the configuration it is about, when no file has it.
function reason(ctx, output, content) {
	for (let line in split(text(output), '\n'))
		if (trim(line) != '')
			return substr(config.mask_known(ctx, trim(line), content), 0, 400);

	return '';
}

// The name of this node in the pair. Its addresses tell best: the name in
// its file may be that of the partner, when the file was copied from there.
// "files" are those of the DHCP servers, "shared" those of the pair.
function name_by_address(files, shared, own) {
	for (let from in [ files, shared ])
		for (let name in DHCP) {
			let found = pair.name_here(name, from[name], own);

			if (found != '')
				return found;
		}

	return '';
}

// Whether what a node of this name said was said by this one. It remembers
// that. Only without such a memory, or with that of a former release, its
// host name has to do: not the one every router comes with, unless it is
// known that this node took part.
function is_own_word(env, memory, name) {
	let label = env.label();

	if (memory.spoke != '')
		return memory.spoke == name;

	return memory.state.nodes[name].label == label && (memory.since > 0 ||
		(label != 'OpenWrt' && length(filter(values(memory.state.nodes), node => node.label == label)) == 1));
}

// While the interfaces come up a node has no addresses yet. Then it goes by
// the name they told before, if a server still has it. '' when only the name
// in the file is left and another node goes by that one.
function own_name(env, memory, files, shared, own) {
	let found = name_by_address(files, shared, own);

	if (found != '')
		return found;

	if (memory.me != '')
		for (let from in [ files, shared ])
			for (let name in DHCP)
				if (memory.me in pair.peer_names(name, from[name]))
					return memory.me;

	let other = memory.state.nodes[own.name];

	if (other && !other.left && !is_own_word(env, memory, own.name))
		return '';

	return own.name != '' ? own.name : env.label();
}

function dhcp_items(state) {
	let found = {};

	for (let name in DHCP)
		found[name] = state.items[name] ? parsed_item(name, state.items[name]).servers : null;

	return found;
}

function identity(env, memory) {
	let own = env.own();
	let files = dhcp_files(env.ctx).servers;
	let shared = dhcp_items(memory.state);

	memory.me = name_by_address(files, shared, own) || (memory.me ?? '');
	own.name = own_name(env, memory, files, shared, own);
	memory.self = own.name || memory.spoke;

	return own;
}

// ---- the daemons -----------------------------------------------------------------

// Whether a process was started after a daemon was asked for, by the kernel's
// time, which has hundredths of a second and no more.
function started_since(started, asked) {
	return started != null && asked != null && started + 0.01 >= asked.at;
}

// Whether a file still is what a look found, see note_file(). Its time and size do not
// tell alone: a file may be given the time it had, or be written twice in a second.
// Nobody can set the time of its last change of any kind. When that is another one, or
// may be that of two changes, the contents are looked at: once or twice for a change of
// a file, and once more when the clock was set back, as that second may have come again
// since the last look. In between it is what it was found to be.
function is_still(env, name, last) {
	let file = config.path(env.ctx, name);

	if (index(text(last.sig), config.stat_revision(file) + ':') != 0)
		return false;

	// Before the contents, or a change in between would count as one that was seen.
	let changed = env.changed(name), now = env.now();
	let since = last.looked != null && now >= last.looked && (last.looked > changed + 1 || now < changed - 1);

	if (since && last.changed == changed) {
		last.looked = now;
		return last.same;
	}

	let sig = config.revision(file);

	// It could not be read, as when the memory is used up. The next look tells.
	if (!sig)
		return false;

	last.same = sig == last.sig;
	last.changed = changed;
	last.looked = now;

	return last.same;
}

// What was not changed until this look: see note_file().
function watch_files(env, memory) {
	for (let name, last in memory.files) {
		let at = env.mono();

		if (is_still(env, name, last))
			last.at = at;
	}
}

// Take down when the clock is set, and by how much. What has a time by the clock
// can then be put in order: see moments(). The service calls this every two
// seconds, and knows the moment so well. Returns whether it was set.
//   { offset, at, since, steps: [ { from, to, was } ] }
//   offset   what the clock was ahead of the time since the start of the system
//   at       at the last look, by the latter
//   since    at the first one
//   steps    the clock was set between "from" and "to", and "was" ahead by that
//   blind    the end of the last time in which nobody looked for a while
// The files are looked at with it. Without a change the rest is done once a minute only.
export function watch_clock(env, memory) {
	watch_files(env, memory);

	let offset = env.offset();
	let at = env.mono();
	let clock = memory.clock;

	if (offset == null)
		return false;

	if (!clock || clock.at > at) {
		memory.clock = { offset, at, since: at, steps: [] };
		return false;
	}

	let by = offset - clock.offset;
	let set = by > CLOCK_NOISE || by < -CLOCK_NOISE;

	if (set) {
		push(clock.steps, { from: clock.at, to: at + 1, was: clock.offset });
		clock.offset = offset;

		while (length(clock.steps) > CLOCK_STEPS)
			clock.since = shift(clock.steps).to;
	}

	if (at - clock.at > UNWATCHED)
		clock.blind = at;

	clock.at = at;

	return set;
};

// The stretches of time in which nobody set the clock, the oldest first:
// { from, to, low, high }, with how far the clock was ahead in it at least and
// at most. They overlap by the time in which it may have been set.
//
// What was before this program first looked, the daemon has to tell. Kea counts
// by the clock how long it runs, and the kernel does not. What it lacks may also
// be the time it took to start.
function stretches(env, memory, started, uptime) {
	// It may have been set since the service looked last, and while it does so.
	watch_clock(env, memory);

	let now = env.mono() + 1;
	let clock = memory.clock ?? { offset: env.offset() ?? env.now() - env.mono(), since: env.mono(), steps: [] };
	let found = [];
	let from = -Infinity;

	for (let step in clock.steps) {
		push(found, { from, to: step.to, low: step.was, high: step.was });
		from = step.from;
	}

	push(found, { from, to: now, low: clock.offset, high: clock.offset });

	if (started == null || uptime == null || started >= clock.since)
		return found;

	let first = found[0];
	let set = uptime - (env.mono() - started) - (clock.offset - first.low);

	// Both are cut to whole seconds, which is less than one in all.
	if (set > -1 && set < 1)
		return found;

	first.from = started;

	return [ { from: -Infinity, to: clock.since + 1, low: first.low - set - 1 - SLOW_START, high: first.low - set + 1 }, ...found ];
}

// When that was which has a time by the clock between "low" and "high", by the
// time since the start of the system: { from, to, in } for each stretch it may
// have been in. One that was set back shows the same time twice.
function moments(all, low, high, after) {
	let found = [];

	for (let i, part in all) {
		let from = max(low - part.high, part.from, after ?? -Infinity);
		let to = min(high - part.low, part.to);

		if (from <= to)
			push(found, { from, to, in: i });
	}

	return found;
}

// Take down between which two looks a file got to be what it is, by the time since
// the start of the system. No clock is needed for that. "at" is the last look, and
// "from" the last one that saw another file. It is null when there was none.
//   { sig, from, to, at, changed, looked, same }, the last three of is_still():
//   changed  the time of its last change of any kind, by the clock
//   looked   the clock at the last look
//   same     whether they were the same
function note_file(env, memory, name, sig, at) {
	let last = memory.files[name];

	if (last?.sig == sig)
		last.at = at;
	else
		memory.files[name] = { sig, from: last?.at, to: env.mono() + 1, at };
}

// What the looks tell of the last change of a file: { from, to }, or null.
function changed_between(env, memory, name) {
	let last = memory.files?.[name];

	if (last == null)
		return null;

	// Another one since, which nobody has looked at yet
	if (!is_still(env, name, last))
		return { from: last.at, to: env.mono() + 1 };

	return last.from != null ? { from: last.from, to: last.to } : null;
}

// The same as moments() for the last change of a file, and { changed, all, changes }
// with the time the file has of it and the stretches. A file can be put in place with
// the time it had elsewhere, so that one tells nothing. The other time of a file, that
// of its last change of any kind, is always by the clock of this system: env.changed().
//
// The service sees the clock every two seconds, and between two of its looks one may
// have been set and put back. The time of a file is one that the clock never showed
// then, or a wrong one. So the looks at the file count more: what is in it came between
// the last one that saw another file and the first that saw this one, and what the time
// of the file says besides, such as that of other rights given to it later, does not
// matter. Without the looks, a time that the clock never showed, not even at the edge of
// a step, tells that the file is older than the first look, or came while nobody looked.
function changes_of(env, memory, name, started, uptime) {
	// Before the look at the clock, which may be set in between
	let changed = env.changed(name);
	let between = changed_between(env, memory, name);
	let all = stretches(env, memory, started, uptime);

	for (let edge in [ 0, 2 ]) {
		let found = moments(all, changed - edge, changed + 1 + edge, between?.from);

		if (between)
			found = map(filter(found, time => time.from <= between.to), time => ({ ...time, to: min(time.to, between.to) }));

		if (length(found))
			return { changed, all, changes: found };
	}

	return { changed, all, changes: [ between ? { ...between, in: length(all) } :
		{ from: -Infinity, to: max(memory.clock?.since ?? env.mono(), memory.clock?.blind ?? 0) + 1, in: length(all), unseen: true } ] };
}

// The hash of the contents in what config.revision() says of a file, or ''. A
// note of 0.17.0 has none.
function contents(sig) {
	return split(text(sig), ':')[3] ?? '';
}

// Whether a process was started after its file was last changed.
export function started_after_change(env, memory, name, started) {
	if (started == null)
		return false;

	let changes = changes_of(env, memory, name, started, env.status(name).uptime).changes;

	return !length(filter(changes, change => change.to + CLOCK_NOISE > started));
};

// Whether a daemon is still the process that the service has seen. What it says of one
// before is no matter: a new one was started with the file of then.
export function has_seen(env, memory, name) {
	let started = env.daemon(name).started;
	let seen = memory.reads[name]?.started;

	return started != null && seen != null && started - seen < 0.01 && seen - started < 0.01;
};

// Whether a process was started in the second its file was last changed in, as by
// a script that writes the file and has Kea read it. Nobody can tell which was
// first then, however long Kea took to get to its file. Only for one that was not
// started after the change, see above.
function started_with_change(env, memory, name, started) {
	let changes = changes_of(env, memory, name, started, env.status(name).uptime).changes;

	return started != null && !length(filter(changes, change =>
		change.from > started + CLOCK_NOISE || change.to - change.from > 1 + CLOCK_NOISE));
}

// Take down when Kea was last seen without the last reading of its file, by the
// time since the start of the system. How long after its start that was does not
// change when the clock is set later on, but for the rounding. When it was set
// back before, another reading can be the same by that. Then the hash of what
// Kea runs with tells, as far as it is known. When Kea does not say it for once,
// this look tells nothing, and the one before stays the last. Returns the time from
// which on it was, or null.
function note_read(env, memory, name, status, started, hash) {
	let read = status.uptime - status.reload;
	let last = memory.reads[name];
	let same = last != null && last.started == started;
	let other = text(hash) != '' && text(last?.hash) != '' && hash != last.hash;

	if (!same || other || read > last.read + 2 || read < last.read - 2)
		memory.reads[name] = last = { started, read, after: same ? last.at : started };

	if (text(hash) != '' || text(last.hash) == '') {
		last.at = env.mono() - 1;
		last.hash = text(hash);
	}

	return last.after;
}

// Whether the clock was set since then, as far as anybody looked.
function set_since(memory, at) {
	let steps = memory.clock?.steps ?? [];

	return length(steps) > 0 && (at == null || steps[length(steps) - 1].to > at);
}

// When Kea read its file, and whether that was after it was last changed:
// { times, after }. "times" is what moments() gives, by the time Kea has of it.
// "after" is true, false, or null when both were in about the same second, and
// nobody can tell. A clock that was set back makes a change look older than it
// is. When it may have come after Kea read the file and only looks older, it
// does not count as read.
export function when_read(env, memory, name, status, hash) {
	let started = env.daemon(name).started;
	let from = note_read(env, memory, name, status, started, hash);
	let file = changes_of(env, memory, name, started, status.uptime);
	let changed = file.changed, all = file.all, changes = file.changes;
	// By the clock as it was when Kea said so
	let at = (status.now ?? env.now()) - status.reload;

	// Set back since, the clock gives a time in the future, which is rounded up.
	// That of less than a second is zero, too.
	let times = moments(all, at - 1, at + (status.reload <= 0 ? 2 : 1), from != null ? from - 0.01 : null);
	let after = false;
	let doubt = false;

	// Of the same time could be what Kea says, for all one knows.
	if (changes[0].unseen && (from == null || changes[0].to > from))
		return { times, after: false };

	for (let read in times)
		for (let change in changes) {
			if (change.in > read.in ? change.to + CLOCK_NOISE > read.from : change.in == read.in && at < changed)
				return { times, after: false };

			after = after || change.from <= read.to;
			doubt = doubt || (change.in == read.in && at <= changed + 1 && change.to > read.from);
		}

	return { times, after: after && doubt ? null : after };
};

// Whether a daemon was started with its file as it is now. When this
// application asked for that with just these contents, a process that was
// started since has them. It may have asked twice, and procd left the daemon
// alone the second time. Otherwise the time has to tell.
function started_with(env, memory, name, here) {
	let started = env.daemon(name).started;
	let asked = env.asked(name);

	return (contents(asked?.sig) != '' && contents(asked.sig) == contents(here.sig) &&
			started_since(started, { at: asked.since ?? asked.at })) ||
		started_after_change(env, memory, name, started);
}

// What procd compares the file of a running daemon with, as the hash of the
// contents: the file as it was when /etc/init.d/kea was last called with it
// (read in its source, and measured). '' when it cannot be told, and null when
// it may be told later.
//
// It is the same as long as the process is: with other bytes procd starts
// another one. So what is known of a process stays true. The first one that was
// started on a request of this application has the bytes of that, and so has one
// that was left alone by it for ten seconds: procd waits five for one to end.
//
// Any other one was started by somebody else, who had procd look at the file, or
// by procd after a crash, which does not. Only when the bytes of before are those
// of now, and the file was not changed since, both come to the same.
function procd_bytes(env, memory, name, here) {
	let started = env.daemon(name).started;
	let asked = env.asked(name);
	let noted = contents(asked?.sig);
	let last = memory.loaded[name];
	let known = last?.started != null && last.started == started;
	// Whether another process was seen since the request
	let later = !known && started_since(last?.started, asked);

	if (started == null)
		return null;

	if (noted != '') {
		if (!started_since(started, asked))
			return asked.ago >= 2 * FOLLOW ? noted : (known ? last.bytes : null);

		if (!later && !known && started < asked.at + 2 * FOLLOW)
			return noted;
	}

	if (known && last.bytes != null)
		return last.bytes;

	let before = noted != '' && !later ? noted : last?.bytes;

	if (before != null && before != contents(here.sig))
		return '';

	if (started_after_change(env, memory, name, started))
		return contents(here.sig);

	return before != null ? '' : null;
}

// Whether /etc/init.d/kea leaves a running daemon alone when it is told to
// reload: procd starts those again whose file is another one, be it by a
// remark, and no others (measured). What the file says to Kea, and what Kea was
// told over its socket since, is no matter here.
function spared(env, memory, name) {
	let file = config.path(env.ctx, name);
	let here = { sig: config.revision(file) };

	return contents(here.sig) != '' && procd_bytes(env, memory, name, here) == contents(here.sig);
}

// Whether another node runs a version, so that this one may take it. A
// socket that did not open before either does not keep it from the other
// node, which looks after its own; one that is lost by the version does.
function runs_elsewhere(state, me, name, version) {
	for (let node, word in state.nodes) {
		let said = word.items[name];

		if (node != me && said?.version == version &&
		    (said.state == 'runs' || (!(name in DHCP) && said.state in pair.IN_FORCE) ||
		     (said.code == 'sockets' && said.old)))
			return true;
	}

	return false;
}

// Whether somebody made the change of a version on another node as well, and had
// Kea read it there. That node says so itself, see settle(). That it runs the
// version is no sign: it does as well when it never had another configuration, and
// one without the daemon says that nothing is in the way. When its daemon died of it,
// it had better get the one of before. A socket that was missing before is no such
// death, see runs_elsewhere().
//
// A node with 0.17.4 says neither yes nor no. It made the version when that is its own,
// and otherwise nobody can tell.
function made_elsewhere(state, me, name, version) {
	let item = state.items[name];

	return length(filter(keys(state.nodes), node => {
		let said = state.nodes[node].items[name];

		if (node == me || said?.version != version || !(said.made ?? (item?.version == version && item.author == node)))
			return false;

		return !(said.state in [ 'written', 'waits', 'refused', 'blocked', 'absent', 'failed' ]) ||
			(said.code == 'sockets' && said.old == true);
	})) > 0;
}

// Whether a version is a change that another node has saved and not applied.
function saved_only(state, me, name, version) {
	return length(filter(keys(state.nodes), node => {
		let said = state.nodes[node].items[name];

		return node != me && said?.version == version && said.state == 'written';
	})) > 0;
}

// Whether this application had Kea read a file that looks like this one, by a
// note of 0.17.0, which has no hash of the contents. An edit made in place in
// the same second could look the same, and may not be applied yet. The version
// of another node, or one that runs on another node, is no such edit.
function noted_without_hash(memory, name, here, asked) {
	let known = memory.known[name];

	return length(split(text(asked?.sig), ':')) == 3 && index(here.sig, asked.sig + ':') == 0 &&
		known != null && here.text != null && memory.self != '' &&
		(known.author != memory.self || runs_elsewhere(memory.state, memory.self, name, known.version));
}

// Whether a daemon is the one that this application had started with another
// file than the present one, which was changed since: applied, and the next
// change saved before anybody looked. Kea is stopped and started for that,
// which takes some seconds on a slow router, and it may have found the later
// file when it got to read it. Nobody applied that one. When the process was
// seen before, a later one is of somebody else, and so is what it read later
// than at its start.
//
// One that is older than the last request was not started for the present file
// either, when that request was for another one: Apply was pressed twice, and
// the first one took place.
function started_for_another(env, memory, name, here, asked, status) {
	let started = env.daemon(name).started;

	if (!asked || started == null || status.uptime - status.reload >= 2 * FOLLOW)
		return false;

	if (!started_since(started, asked))
		return contents(asked.sig) != '' && contents(asked.sig) != contents(here.sig);

	return started < asked.at + 2 * FOLLOW && !started_since(memory.loaded[name]?.started, asked);
}

// What Kea calls a member that it also takes by a former name, and the members
// that may be in hex: those that tell a client, and the data of an option.
const NAMED_NOW = { 'client-class': 'client-classes', 'require-client-classes': 'evaluate-additional-classes',
	'only-if-required': 'only-in-additional-list' };
const IN_HEX = [ 'hw-address', 'duid', 'client-id', 'circuit-id', 'flex-id', 'data' ];

// The members that tell an object of a list from the others. An option goes by its
// name and by its code: Kea knows both of each.
const TOLD_BY = [ 'subnet', 'pool', 'prefix', 'hw-address', 'duid', 'client-id', 'circuit-id', 'flex-id', 'library', 'name', 'code' ];

// A plain value in the way Kea 3.0.4 writes it (measured). To it a pool that is a
// whole block is a prefix. IPv6 addresses have their short form, and what is in hex
// has two digits for each byte, also what was text in quotes.
function plain_value(name, value) {
	if (type(value) != 'string')
		return `${value}`;

	let plain = replace(lc(value), /[ \t\r\n]+/g, '');

	if (name == 'pool')
		return net.range_text(plain) ?? plain;

	if (name in IN_HEX) {
		let bare = trim(value, ' \t');
		let bytes = split(replace(plain, /^0x/, ''), /[:-]/);

		if (length(bare) > 1 && substr(bare, 0, 1) == "'" && substr(bare, -1) == "'")
			return hexenc(substr(bare, 1, length(bare) - 2));

		if (!length(filter(bytes, byte => !match_line(byte, /^[0-9a-f]+$/) || (length(byte) > 2 && length(bytes) > 1))))
			return join('', map(bytes, byte => length(byte) == 1 ? '0' + byte : byte));
	}

	if (index(plain, ':') < 0)
		return plain;

	return join(',', map(split(plain, ','), one => join('/', map(split(one, '/'), part => net.ipv6_canonical(part) ?? part))));
}

// The members of a configuration with a plain value, as { "PLACE\nname=value": how
// often }. The place is the objects of lists it is in, each by what tells it from
// the others, with a tab behind it: the timer of one subnet is not that of another.
// What has nothing to tell it by belongs to the object around it. Of an object that
// "passed(its places, name of the list, object)" is true for, nothing is told.
export function plain_members(value, name, found, places, passed) {
	places ??= [ '' ];

	if (type(value) == 'object') {
		for (let key, item in value)
			plain_members(item, key, found, places, passed);
	}
	else if (type(value) == 'array') {
		let option = name in [ 'option-data', 'option-def' ];
		let plain = filter(value, one => one != null && !(type(one) in [ 'object', 'array' ]));

		// A list of plain values is one value. Its order is up to Kea, which adds
		// the option of RFC 6440 to those that a relay may supply.
		if (length(plain) && name == 'relay-supplied-options')
			push(plain, 65);

		if (length(plain))
			plain_members(join(',', uniq(sort(map(plain, one => plain_value(name, one))))), name, found, places);

		for (let one in value) {
			if (!(type(one) in [ 'object', 'array' ]))
				continue;

			let own = type(one) == 'object' ? filter(TOLD_BY, key => type(one[key]) in [ 'string', 'int' ]) : [];
			let inner = [];

			for (let key in own)
				push(inner, ...map(places, place => `${place}${option ? '\toption\t' : ''}${key}=${plain_value(key, one[key])}\t`));

			if (!length(inner))
				plain_members(one, name, found, places, passed);
			else if (!passed || !passed(inner, name, one))
				plain_members(one, name, found, inner, passed);
		}
	}
	else if (value != null) {
		for (let place in places) {
			let member = `${place}\n${NAMED_NOW[name] ?? name}=${plain_value(name, value)}`;

			found[member] = (found[member] ?? 0) + 1;
		}
	}

	return found;
};

// Kea shows these only where the configuration has them (measured)
const TIMERS = [ 'renew-timer', 'rebind-timer' ];

// A member as plain_members() tells it, in its parts, and what it is without its value
function parts(member) {
	let at = index(member, '\n');
	let size = index(substr(member, at), '=');

	return { place: substr(member, 0, at), name: substr(member, at + 1, size - 1), of: substr(member, 0, at + size),
		value: substr(member, at + size + 1) };
}

// The values of members, as { "PLACE\nname": { value: true } }
function values_of(members) {
	let found = {};

	for (let member in members) {
		let part = parts(member);

		(found[part.of] ??= {})[part.value] = true;
	}

	return found;
}

// The values that a member has in the nearest object around its own that has it, for
// all that is inside, or null
function further_outside(values, part) {
	for (let place = part.place; place != ''; ) {
		place = replace(place, /[^\t]*\t$/, '');

		if (values[`${place}\n${part.name}`])
			return values[`${place}\n${part.name}`];
	}

	return null;
}

// Whether a member is what its object is told by
function tells(part) {
	return part.name in TOLD_BY && index(part.place, `${part.name}=${part.value}\t`) >= 0;
}

// Whether what Kea runs with ("runs", its own answer) is neither the file nor made
// from it. "ran" is the file it had before. All that the change of the file brought
// or took away tells, but for a value that Kea says of the server, too, or of the
// network: it says that of each subnet inside then, with the change and without it.
//
// A value that was taken away is still there when nobody read the file, but also
// when it is the one Kea has without it. It proves something where Kea has another
// one further outside, which is the one it would have then.
//
// Kea writes some values in a way that is not known here, and turns "enable-queue"
// off itself, so one that is missing proves nothing, unless
//  - the value before the change is still in its place, or
//  - it is a number, or yes or no, and Kea has another one, or
//  - it is what an object is told by, a subnet or a client, or
//  - it is half of them or more.
export function runs_another(ran, file, runs) {
	// There may be thousands of reservations. Those that did not change are of no
	// interest, neither in the files nor in the answer.
	let objects = config => {
		let found = {};

		plain_members(config, '', {}, null, (places, name, object) => {
			if (name != 'option-data' && name != 'option-def')
				found[`${places[0]}${name}${object}`] = true;

			return name == 'reservations';
		});

		return found;
	};
	let of_ran = objects(ran), of_file = objects(file);
	let had = plain_members(ran, '', {}, null, (places, name, object) => `${places[0]}${name}${object}` in of_file);
	let has = plain_members(file, '', {}, null, (places, name, object) => `${places[0]}${name}${object}` in of_ran);
	let brought = filter(keys(has), member => has[member] > (had[member] ?? 0));
	let taken = filter(keys(had), member => had[member] > (has[member] ?? 0));
	let near = {};

	for (let member in [ ...brought, ...taken ]) {
		let place = '';

		for (let step in split(parts(member).place, '\t'))
			near[place += step + '\t'] = true;
	}

	runs = plain_members(runs, '', {}, null, places => !length(filter(places, place => place in near)));

	let values = values_of(runs), values_has = values_of(has), still = {};
	let of_its_own = member => {
		let part = parts(member);

		return !(member in runs) || part.name in TOLD_BY || !further_outside(values, part)?.[part.value];
	};

	brought = filter(brought, of_its_own);
	taken = filter(taken, of_its_own);

	let missing = filter(brought, member => (runs[member] ?? 0) < has[member]);
	let left = map(filter(taken, member => (runs[member] ?? 0) >= had[member]), parts);

	for (let part in left) {
		still[part.of] = true;

		// A subnet, a client or a class. An option may only go by its other name now.
		if (tells(part)) {
			let around = match(part.place, /^(.*\t)?\toption\t[^\t]*\t$/);
			let named = key => length(filter(keys(values[`${part.place}\n${key}`] ?? {}), value =>
				`${around[1] ?? ''}\toption\t${key}=${value}\t\n${key}` in values_has));

			if (!around || (!named('name') && !named('code')))
				return true;
		}
		else if (further_outside(values, part) || part.name in TIMERS)
			return true;
	}

	for (let part in map(missing, parts))
		if (still[part.of] || tells(part) || part.name in TIMERS ||
		    (values[part.of] && match_line(part.value, /^(-?[0-9]+|true|false)$/) && part.name != 'enable-queue'))
			return true;

	return length(brought) ? length(missing) * 2 >= length(brought) : length(taken) > 0 && length(left) == length(taken);
};

// What Kea leaves out of its answer when it is this, or an empty text (measured with
// 3.0.4). It tells of any other value.
const LEFT_OUT = { 'dhcp-socket-type': 'raw', 'outbound-interface': 'same-as-inbound', 'service-sockets-require-all': 'false',
	'only-in-additional-list': 'false', 'only-if-required': 'false', 'service-sockets-max-retries': '0' };

// Whether what Kea runs with ("runs", its own answer) is all of a file: no value of it
// is missing, and no subnet, client, timer or the like is there beyond it. A file with a value that
// Kea writes in a way not known here is none, so a no proves nothing.
export function runs_file(file, runs) {
	let has = plain_members(file, '', {}), had = plain_members(runs, '', {});
	let places = {}, told = values_of(had);

	for (let member, times in has) {
		let part = parts(member);

		places[part.place] = true;

		if ((had[member] ?? 0) >= times || part.name == 'enable-queue')
			continue;

		if (!told[part.of] && (part.value == '' || LEFT_OUT[part.name] == part.value))
			continue;

		// It says nothing of the time between tries that it does not make.
		if (part.name == 'service-sockets-retry-wait-time' && !told[part.of] && !told[`${part.place}\nservice-sockets-max-retries`])
			continue;

		// The log file is told with its directory, also where the file has only its name.
		if (part.name != 'output' || index(part.value, '/') >= 0 ||
		    !length(filter(keys(told[part.of] ?? {}), value => substr(value, -length(part.value) - 1) == `/${part.value}`)))
			return false;
	}

	let of_file = null;

	for (let member in had) {
		if (member in has)
			continue;

		let part = parts(member);

		// Kea tells of one in each subnet when the file has it further outside.
		if (part.name in TIMERS && !further_outside(of_file ??= values_of(has), part)?.[part.value])
			return false;

		if (!tells(part) || places[part.place])
			continue;

		// Kea tells of an option by its name and by its code, and the file by one of them.
		let own = `\toption\t${part.name}=${part.value}\t`;
		let around = substr(part.place, 0, length(part.place) - length(own));
		let other = part.name == 'name' ? 'code' : 'name';

		if (substr(part.place, -length(own)) != own ||
		    !length(filter(keys(told[`${part.place}\n${other}`] ?? {}), value => places[`${around}\toption\t${other}=${value}\t`])))
			return false;
	}

	return true;
};

// Whether a daemon that goes on since before the last change of its file got
// another configuration than that file. Kea takes one with "config-set" as well,
// says the same of it as of a reload, and nobody applied the change then. Without
// a copy of what Kea had before, and without an answer, nobody can tell, and the
// change waits.
function given_another(env, memory, name, here) {
	let last = memory.reads[name];
	let file = jsonc.parse(fs.readfile(config.path(env.ctx, name)) ?? '').config;

	// No version of a pair, and nothing to compare
	if (!last || type(file) != 'object')
		return false;

	if (last.given != null && last.given.sig == here.sig)
		return last.given.another;

	let ran = jsonc.parse(fs.readfile(running_file(env.ctx, name)) ?? '').config;
	let runs = ran ? env.command(name, { command: 'config-get' })?.arguments : null;

	if (type(runs) != 'object')
		return true;

	last.given = { sig: here.sig, another: runs_another(ran, file, runs) };

	return last.given.another;
}

// Whether a daemon has read its file as it is now, or null when nobody can
// tell. "here" is the file, with its revision, time and comparable text.
//
// What Kea runs with has a hash. It is the same after every start with a
// file, and the same for two files that mean the same to Kea: another order
// of the reservations, a default that is written out (measured with 3.0.4).
// So the hash Kea had with this file proves it, and the one it had with
// another file proves the contrary only while the process is the same.
//
// Otherwise the time has to tell. When this application had Kea read this
// very file, a process that was started since has read it. Kea also says how
// long ago it last read a file. A reload from elsewhere in the second of the
// edit or the next one may have come before it or after it: that is what nobody
// can tell. A reload by this application is no such case, it is known what the
// file was then.
function has_read(env, memory, name, here, status) {
	let asked = env.asked(name);
	let started = env.daemon(name).started;
	let last = memory.loaded[name];
	let hash = text(last?.hash);

	// After the clock was set, another reading can look like the last one, also
	// that of a configuration which somebody gave to Kea without a file.
	if (hash != '' && (last.sig != here.sig || set_since(memory, memory.reads[name]?.at)))
		hash = env.hash(name);

	let read = when_read(env, memory, name, status, hash);
	let same = last != null && ((contents(last.sig) != '' && contents(last.sig) == contents(here.sig)) ||
		(here.text != null && last.text == here.text));

	if (last?.sig == here.sig)
		return true;

	let kept = hash != '' && hash == last.hash;

	if (same && kept)
		return true;

	if (last && !same && kept && last.pid == status.pid)
		return false;

	if (asked?.sig == here.sig && started_since(started, asked))
		return true;

	if (asked?.sig == here.sig && length(read.times) && !length(filter(read.times, time => time.from < asked.at)))
		return true;

	let told = memory.pressed[name];

	// Told to read this very file, Kea did not answer in time, and read a file since.
	if (told?.sig == here.sig && told.unanswered != null && length(read.times) &&
	    !length(filter(read.times, time => time.from < told.unanswered)))
		return true;

	let for_another = started_for_another(env, memory, name, here, asked, status);

	// The file is again as it was when Kea was started with it, after another change
	// that was taken back. The process may have got to read that one, and nobody
	// knows by now what was in it: Kea has all that is in this file, and maybe more.
	// One that procd left alone at the last request had these contents before it.
	if (last?.started != null && contents(asked?.sig) != '' && contents(asked.sig) == contents(here.sig) &&
	    (for_another || (started != null && !started_since(started, asked) && spared(env, memory, name))) &&
	    !given_another(env, memory, name, here))
		return null;

	if (read.after && !for_another) {
		if (started_after_change(env, memory, name, started) || !given_another(env, memory, name, here))
			return true;

		return last?.pid != null && last.pid != status.pid && started_with_change(env, memory, name, started) ? null : false;
	}

	// Before the next one: other rights given to the file since make it look
	// changed after Kea read it.
	if (noted_without_hash(memory, name, here, asked))
		return null;

	if (read.after === false)
		return false;

	// Only when it is known to have read a file since the last one seen
	return ((last?.pid != null && last.pid != status.pid) || (hash != '' && !kept)) && !for_another ? null : false;
}

// The same for a daemon without a control socket in its file, which nobody
// can ask. A change of the file has procd start it again.
function has_started_with(env, memory, name, here) {
	let last = memory.loaded[name];

	if (last?.sig == here.sig)
		return true;

	// The process that was seen with another file has it still, unless this is the one
	// that procd started it with.
	if (last?.pid != null && last.pid == env.daemon(name).pid)
		return (here.text != null && last.text == here.text) || contents(last.sig) == contents(here.sig) ||
			(last.started == env.daemon(name).started && last.bytes != null && last.bytes == contents(here.sig));

	if (started_with(env, memory, name, here))
		return true;

	// One that procd left alone at the last request had these contents before it.
	let asked = env.asked(name);

	return last?.pid != null && contents(asked?.sig) != '' &&
		!started_since(env.daemon(name).started, asked) && spared(env, memory, name);
}

// Keep a copy of the file a daemon was seen to run with. Returns whether there
// is one.
function keep_running(ctx, name, sig) {
	let file = running_file(ctx, name);
	let content = fs.readfile(config.path(ctx, name));

	config.mkdir_p(fs.dirname(file), 0o700);

	if (content != null && config.write_private(file, content) && contents(config.revision(file)) == contents(sig))
		return true;

	fs.unlink(file);
	return false;
}

// Delete the copies, when the package is removed.
export function forget_running(ctx) {
	for (let name in config.CONFIG_ORDER)
		fs.unlink(running_file(ctx, name));
};

function note_loaded(env, memory, name, here, pid, hash) {
	let last = memory.loaded[name];
	let bytes = procd_bytes(env, memory, name, here);

	if (last?.sig != here.sig || last.pid == null)
		memory.loaded[name] = last = { sig: here.sig, hash: hash() };

	last.text = here.text;
	last.pid = pid;
	last.started = env.daemon(name).started;
	last.bytes = bytes;
	last.kept = last.kept || keep_running(env.ctx, name, here.sig);
}

function in_maintenance(status) {
	return length(filter(status.reachable ? (status.ha ?? []) : [], relation => relation.local.state == 'in-maintenance')) > 0;
}

// Why a DHCP server should not be reloaded now, or null: it has to go on
// serving because the partner cannot stand in for it, or cannot be asked. A
// server that is not ready yet serves nobody. A passive backup never stands
// in, so there is nothing to wait for.
function hindrance(status) {
	if (!status.reachable)
		return status.reason in NO_SOCKET ? null : 'no-status';

	if (in_maintenance(status))
		return 'maintenance';

	for (let relation in (status.ha ?? []))
		if (relation.mode != 'passive-backup' && relation.local.state in SETTLED &&
		    (!relation.remote.in_touch || relation.remote.interrupted || !(relation.remote.state in STANDS_IN)))
			return 'partner-away';

	return null;
}

// The state of a daemon that is not known to have read its file, or null
// when it has by now.
//
// A reload does not always reach it: procd starts it again only when the
// file differs from the one it saw last. And it is not always seen: Kea may
// have the same hash as before, and a time that does not tell. So when
// somebody asked for a reload of this very file and nothing shows that it
// came to pass, Kea itself is told to read it, once for each time it was
// asked for. Its answer proves it, and says why it does not load a file.
// One that a page looks after is not told, also later: the user is asked there, and may
// have said no.
//
// The same when "read" is null and nobody can tell, after a reload from elsewhere about
// the second of the edit, as from a script that writes the file and reloads Kea. Most
// likely Kea has the file already, and then nothing changes by it.
//
// When its answer is lost and nothing shows later that it read the file, it is
// told again, three times in all. A server whose partner cannot stand in is not told, as
// it would not serve for a minute. While a version of the partner is put in place that
// was asked before, see take(): the two may have lost each other by just that version.
function unread(env, memory, name, here, read, status) {
	let asked = env.asked(name);
	let wish = asked?.sig == here.sig ? asked.at : null;

	if (wish != null ? asked.watched || asked.ago < FOLLOW : read === false)
		return { state: 'written' };

	let told = memory.pressed[name];
	let known = told?.sig == here.sig && told.wish == wish;

	if (!known || (told.unanswered != null && told.times < 3 && env.mono() - told.unanswered >= AGAIN)) {
		if (!memory.trial && hindrance(status))
			return { state: 'written' };

		let at = env.mono();
		let reply = env.command(name, { command: 'config-reload' });

		// A Kea that needs longer than anybody waits for its answer loads the file
		// all the same. "unanswered" is when it was told to.
		memory.pressed[name] = { wish, sig: here.sig, times: known ? told.times + 1 : 1,
			unanswered: reply?.result == null ? at : null,
			error: reply?.result > 0 ? (reason(env.ctx, reply.text) || 'config-reload') : '' };

		if (reply?.result === 0 && config.revision(config.path(env.ctx, name)) == here.sig)
			return null;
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

// Note which daemons have read their file, where the last reload that somebody asked
// for tells. The next one takes its place, be it for another file, and then nobody
// can tell any more. So this comes before anything is changed, and also for a file
// that is not looked at now, because a version of the partner waits.
function note_asked(env, memory, own) {
	for (let name in config.CONFIG_ORDER) {
		let asked = env.asked(name);
		let daemon = env.daemon(name);

		if (text(asked?.sig) == '' || asked.sig == memory.loaded[name]?.sig || !daemon.running)
			continue;

		let here = local(env, name, own);

		if (!here.exists || here.sig != asked.sig)
			continue;

		let status = env.status(name);

		if (status.reachable ? has_read(env, memory, name, here, status) :
		    (status.reason in NO_SOCKET && has_started_with(env, memory, name, here)))
			note_loaded(env, memory, name, here, status.pid ?? daemon.pid, () => status.reachable ? env.hash(name) : '');
	}
}

// Whether this node runs the daemons that are switched on, and no others:
// true, false, or null when none runs. /etc/init.d/kea has procd keep an
// instance of every one that is switched on, also of one that ended by itself.
// So a difference is a switch that was saved, and Kea was not told since.
function switched(env) {
	let kept = 0;
	let same = true;

	for (let name in config.CONFIG_ORDER) {
		let daemon = env.daemon(name);
		let there = daemon.running || daemon.died;

		kept += there ? 1 : 0;

		if (name in pair.SERVICE_NAMES && there != daemon.enabled)
			same = false;
	}

	return kept ? same : null;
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
	let daemon = env.daemon(name);

	if (!daemon.running) {
		if (daemon.died)
			return { state: 'failed', code: 'not-running' };

		return { state: daemon.enabled ? 'stopped' : 'off' };
	}

	let status = env.status(name);

	if (!status.reachable) {
		// The file it was started with may have had a control socket.
		if (status.reason in NO_SOCKET) {
			if (!has_started_with(env, memory, name, here))
				return { state: 'written' };

			note_loaded(env, memory, name, here, daemon.pid, () => '');

			return { state: 'runs' };
		}

		memory.silent[name] ??= env.mono();

		return env.mono() - memory.silent[name] > SILENT ? { state: 'failed', code: 'no-answer' } : { state: 'starting' };
	}

	delete memory.silent[name];

	let read = has_read(env, memory, name, here, status);

	if (!read) {
		let pending = unread(env, memory, name, here, read, status);

		if (pending)
			return pending;
	}

	note_loaded(env, memory, name, here, status.pid, () => env.hash(name));

	let errors = socket_errors(status);
	let deaf = { code: 'sockets', detail: errors[0], errors };

	if (status.sockets?.status == 'failed')
		return { state: 'failed', ...deaf };

	for (let relation in (status.ha ?? []))
		if (!(relation.local.state in SETTLED))
			return { state: 'starting', errors };

	// A server in maintenance is meant not to serve. The partner has it held
	// for a moment while it fetches the leases, so this is a fault only when
	// it lasts.
	if (name in DHCP && status.serving === false && !in_maintenance(status) &&
	    !(memory.returning && status.pair_hold))
		return { state: 'starting', code: 'disabled', errors };

	// Kea tries again to open a socket, as often as its file says.
	if (length(errors))
		return { state: 'starting', ...deaf };

	return { state: 'runs', errors };
}

// Kea may name the number of the socket in an error, which is another one at
// each try. It is no part of what is compared, nor of what is kept.
function plain(error) {
	return replace(error, /socket [0-9]+/g, 'socket');
}

// The errors of "now" that were not there before.
function added(now, before) {
	let remaining = map(before ?? [], plain);

	return filter(now ?? [], error => {
		let at = index(remaining, plain(error));

		if (at < 0)
			return true;

		splice(remaining, at, 1);
		return false;
	});
}

function note_sockets(memory, name, version, errors, runs) {
	let last = memory.heard[name];

	errors = map(errors, plain);
	memory.heard[name] = last?.version == version ? { ...last, errors } : { version, errors, before: last?.errors };

	// Which it does only with all of its sockets
	if (runs)
		memory.heard[name].whole = true;
}

// What a node says of an item, from what activity() found. "old" tells
// that the sockets it cannot open were lost before this version, or after
// this version ran with all of them: that is a fault of the node, such as an
// interface without an address or another DHCP server on it, and not one of
// the version.
function word_of(env, memory, name, version, found) {
	let word = { version, state: found.state };
	let said = memory.words[name];

	if (found.code) {
		word.code = found.code;
		word.detail = text(found.detail);
	}

	// How long it lasts is no matter of the age of the version.
	if (found.code == 'disabled')
		word.at = said?.code == 'disabled' && said.at ? said.at : env.now();

	if (found.errors)
		note_sockets(memory, name, version, found.errors, found.state == 'runs');

	if (found.code == 'sockets') {
		let heard = memory.heard[name];

		word.old = heard.whole == true || (heard.before != null && !length(added(found.errors, heard.before)));
	}

	return word;
}

// Changing an endpoint can itself break HA communication. Only attempt
// repair when the old connection is actually down, never in maintenance.
function reconnecting(status) {
	if (!status.reachable || length(status.ha ?? []) != 1)
		return false;

	let relation = status.ha[0];

	return relation.mode in [ 'hot-standby', 'load-balancing' ] &&
		relation.local.state in STANDS_IN && relation.local.state != 'partner-in-maintenance' &&
		(!relation.remote.in_touch || relation.remote.interrupted) &&
		(relation.remote.state in [ '', 'unavailable', 'unknown' ] || relation.remote.state in STANDS_IN);
}

// Whether a server and its partner reach each other.
function in_contact(status) {
	for (let relation in (status.ha ?? []))
		if (relation.mode != 'passive-backup' &&
		    (!relation.remote.in_touch || relation.remote.interrupted || relation.local.state == 'partner-down'))
			return false;

	return true;
}

function in_touch(status) {
	return status.reachable && !length(filter(status.ha ?? [], relation =>
		relation.mode != 'passive-backup' && (!relation.remote.in_touch || relation.remote.interrupted)));
}

// Another daemon of this node with a change that was saved and not applied,
// or a switch, or null: { name, invalid }. /etc/init.d/kea has every daemon
// read its file, starts those that are switched on and stops the others, so a
// reload would apply that change along, which its user did not ask for, or
// have the daemon end over a file Kea does not accept.
function held_back(env, memory, name, own, words) {
	if (name != pair.SERVICES && switched(env) === false)
		return { name: pair.SERVICES };

	for (let other in config.CONFIG_ORDER) {
		if (other == name || !env.daemon(other).running)
			continue;

		let here = local(env, other, own);

		if (!here.exists)
			continue;

		// Not by what the node says about this item: that may be about a newer
		// version of the partner by now, and the file is still the one it was.
		let status = env.status(other);
		let read = status.reachable ? has_read(env, memory, other, here, status) : has_started_with(env, memory, other, here);

		// Nobody else asks Kea for it as long as the item of this one is a version of
		// the partner that waits, maybe for the present one.
		if (!read && status.reachable && !unread(env, memory, other, here, read, status)) {
			note_loaded(env, memory, other, here, status.pid, () => env.hash(other));
			read = true;
		}

		if (!read)
			return { name: other, invalid: here.code in [ 'unreadable', 'invalid-here' ] ||
				(words[other] ?? memory.words[other])?.code == 'invalid-here' };
	}

	return null;
}

function held_word(version, held) {
	return { version, state: 'waits', code: held.invalid ? 'unapplied-invalid' : 'unapplied',
		detail: config.CONFIGS[held.name]?.binary ?? '/etc/config/kea' };
}

// Why a reload would leave clients without an answer, or null: it reaches a
// DHCP server for which the partner cannot stand in. Those in "except" are
// looked after elsewhere. With "all" every server is started again.
function reload_objection(env, memory, except, all) {
	for (let name in DHCP) {
		if (name in except || !env.daemon(name).running)
			continue;

		let found = hindrance(env.status(name));

		if (found && (all || !spared(env, memory, name)))
			return found;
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
		watch_clock(env, memory);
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

// The state in the shared file: { state }, { code }, or {} without a file.
function read_shared(env) {
	let sections = env.sections();

	return sections ? pair.decode(sections) : {};
}

// Whether another node says that its server for an item does not run.
function partner_gone(state, me, name) {
	for (let node, word in state.nodes) {
		let said = word.items[name];

		if (node != me && (said?.state in GONE || said?.code == 'not-running'))
			return true;
	}

	return false;
}

// Whether a server finds its partner with the file it runs with. When it
// does not, the partner's node is asked: one that is away, or whose server
// does not run, is no fault of the file.
function meets_partner(env, memory, name) {
	for (let waited = 0; waited < COME_UP; waited++) {
		let status = env.status(name);

		if (status.reachable ? in_contact(status) : status.reason in NO_SOCKET)
			return true;

		env.sleep(1000);
		watch_clock(env, memory);
	}

	if (!env.push(SESSION))
		return true;

	return partner_gone(pair.merge(memory.state, read_shared(env).state), memory.self, name);
}

// ---- taking a version ------------------------------------------------------------

function refuse(memory, name, item, code, detail) {
	let word = { version: item.version, state: 'refused', code, detail: detail ?? '' };

	memory.refused[name] = word;

	return word;
}

// The notes on the edits of this node that do not count: [ { ran, note } ], the last one
// first. "edit" is the version the node had, or its edit. When both nodes had made the
// same change, the other one may bring back what was before it: it does not know of the
// change of this node, nor whether it is in force here. That is told, too, also when
// something else was saved here since, and "ran" is true then: it is about the change
// that was in force, and not about what is in the file. One more change on top is not
// told, nor what a node did that had another text in force itself (`anew`): somebody put
// that back there on purpose. "backup" has the file that is replaced.
function replaced(env, memory, me, name, item, edit, backup) {
	if (!edit)
		return [];

	let said = memory.state.nodes[item.author]?.items?.[name];
	let knew = said?.version == item.version && said.anew == true;
	let undone = change => change?.made == true && change.instead != null && !knew && change.instead == item_text(name, item);
	let mine = (edit.author == me || edit.made == true) && (!pair.follows(item, edit.version) || undone(edit));
	let ran = memory.ran[name];
	let at = max(env.now(), item.time, pair.seen(memory.state, me) + 1, (memory.lost[0]?.at ?? 0) + 1);
	let found = [];

	if (undone(ran) && !(mine && ran.text == (edit.text ?? item_text(name, edit))))
		push(found, { ran: true, note: { item: name, time: ran.time ?? pair.edited_at(edit), by: item.author, backup, at } });

	if (mine)
		unshift(found, { ran: false, note: { item: name, time: pair.edited_at(edit), by: item.author, backup, at: at + length(found) } });

	return found;
}

function tell(memory, found) {
	memory.lost = [ ...map(found, entry => entry.note), ...memory.lost ];
}

// The file with the change that was in force here last, when another one is in its place
// by now: { file }, or null. "file" is null when there is no copy of it any more.
function in_force(env, memory, name, here, own) {
	let ran = memory.ran[name];

	if (ran?.text == here.text)
		return null;

	let file = fs.readfile(running_file(env.ctx, name));
	let part = file != null ? pair.share(name, file, own) : null;

	return { file: part && !part.code && pair.comparable(name, part.config) == ran?.text ? file : null };
}

function take_services(env, memory, me, name, item, own, edit, words) {
	if (!runs_elsewhere(memory.state, me, name, item.version))
		return { version: item.version, state: 'waits', code: 'author' };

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
	let other = kea_runs ? held_back(env, memory, name, own, words) : null;

	if (other)
		return held_word(item.version, other);

	// One that is to be switched off has no partner left when the other node
	// was first.
	let objection = kea_runs ? reload_objection(env, memory, filter(differ, daemon => !wanted[daemon])) : null;

	if (objection)
		return { version: item.version, state: 'waits', code: objection };

	for (let daemon in differ)
		if (!env.set_service(daemon, wanted[daemon]))
			return refuse(memory, name, item, 'not-written');

	if (kea_runs)
		env.reload();

	let found = replaced(env, memory, me, name, item, edit, '');

	for (let entry in found)
		entry.note.services = entry.ran ? json(memory.ran[name].text) : now;

	tell(memory, found);

	memory.known[name] = remember(item, item.content, false);

	return { version: item.version, state: 'runs' };
}

// A rollback is also a replacement. Remember its target inode before
// rename so a restart between restoring the file and reloading Kea can
// complete the same operation. "ran" is the backup of the file Kea ran with,
// when there was another one in its place, and "backup" that of the latter.
function roll_back(env, memory) {
	let trial = memory.trial;
	let name = trial.name;
	let file = config.path(env.ctx, name);
	let current = config.revision(file);

	if (current != null && current != trial.written && current != trial.restoring) {
		// A separate edit superseded the trial. Never restore over it.
		memory.trial = null;
		return { version: trial.version, state: 'waits', code: 'busy' };
	}

	if (current == null || current == trial.written) {
		let restored = current != null && config.restore(env.ctx, name, trial.ran ?? trial.backup, trial.written, (id, sig) => {
			trial.restoring = sig;
			return save_memory(env.ctx, memory);
		}, true);

		if (!restored?.result)
			return { version: trial.version, state: 'failed', code: 'rollback-failed' };
	}

	if (trial.former)
		memory.known[name] = { ...trial.former, sig: trial.restoring };
	else
		delete memory.known[name];

	// Then a change that was not applied is out of its place for good, and the one that
	// was in force is back.
	if (trial.ran) {
		tell(memory, filter(trial.lost, entry => !entry.ran));
		trial.lost = [];
	}

	let word = refuse(memory, name, trial, trial.failure.code, trial.failure.detail);

	if (env.reload()?.result === false)
		return { version: trial.version, state: 'failed', code: 'rollback-failed' };

	env.log(`${name}: did not come up with the version of ${trial.author}, back to the former file`);
	memory.trial = null;
	save_memory(env.ctx, memory);

	return word;
}

function try_out(env, memory) {
	let trial = memory.trial;
	let name = trial.name;
	let file = config.path(env.ctx, name);
	let here = { sig: trial.written, text: memory.known[name]?.text };
	let found = come_up(env, memory, name, here, trial.errors);
	let fresh = added(found.errors, trial.errors);
	let code = 'does-not-run';
	// A server that is still not ready does not get on, or it waits for the
	// partner: because that one went away meanwhile, or because it does not
	// find it with this file.
	let waits = found.state == 'starting' && !found.code;
	let stuck = found.state == 'starting' && found.code != 'disabled' && in_touch(env.status(name));
	let worse = found.code == 'sockets' ? length(fresh) > 0 :
		(found.code == 'no-answer' ? !trial.silent : stuck || found.state in [ 'failed', 'written' ]);

	if (!worse && trial.contact && (found.state == 'runs' || waits) && !meets_partner(env, memory, name)) {
		worse = true;
		code = 'no-contact';
	}

	if (worse && (trial.ran ?? trial.backup) != '' && !trial.dead) {
		trial.failure = { code, detail: fresh[0] ?? (code == 'no-contact' ? '' : found.detail) };
		return roll_back(env, memory);
	}

	memory.trial = null;
	tell(memory, trial.lost);

	return word_of(env, memory, name, trial.version, found);
}

// A trial this program did not see the end of.
function resume(env, memory) {
	let trial = memory.trial;
	let name = trial.name;
	let file = config.path(env.ctx, name);
	let own = identity(env, memory);

	if (trial.failure)
		return roll_back(env, memory);

	let current = config.revision(file);

	if (current == null)
		return { version: trial.version, state: 'failed', code: 'busy' };

	// Left by 0.17.0 in an upgrade: without the hash of the contents, and with
	// the version in "known" already. So the file has to say the same.
	if (length(split(text(trial.written), ':')) == 3 && index(current, trial.written + ':') == 0 &&
	    memory.known[name]?.version == trial.version &&
	    local(env, name, own).text == memory.known[name].text)
		trial.written = current;

	if (current != trial.written) {
		// The journal can also precede the initial rename.
		if (current != trial.base && trial.next)
			memory.known[name] = trial.next;

		memory.trial = null;
		return null;
	}

	if (trial.next)
		memory.known[name] = { ...trial.next, sig: trial.written };

	let status = env.daemon(name).running ? env.status(name) : {};

	env.log(`${name}: looking after the version of ${trial.author} that was put in place before`);

	if (status.reachable &&
	    !has_read(env, memory, name, { sig: trial.written }, status))
		env.reload();

	return try_out(env, memory);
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

	// One version has two at most.
	if (length(memory.lost) + 2 > pair.LOST_MAX &&
	    length(memory.lost) + length(replaced(env, memory, me, name, item, edit, '')) > pair.LOST_MAX)
		return waits('conflicts-full');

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

	// Here it would be applied as soon as the daemon is started.
	if (!daemon.running && saved_only(memory.state, me, name, item.version))
		return waits('author');

	if (daemon.running) {
		if (!runs_elsewhere(memory.state, me, name, item.version))
			return waits('author');

		let found = name in DHCP ? hindrance(status) : null;

		if (found) {
			// The servers may have lost each other because the partner has
			// another port, address or certificate for this by now. Then they
			// find each other again when this node has it too.
			if (found != 'partner-away' || !reconnecting(status) ||
			    pair.relations_text(name, made.config) == pair.relations_text(name, here.parsed) ||
			    !env.push(SESSION))
				return waits(found);

			contact = true;
		}
	}

	let other = reads ? held_back(env, memory, name, own, words) : null;

	if (other)
		return held_word(item.version, other);

	let objection = reads ? reload_objection(env, memory, [ name ]) : null;

	if (objection)
		return waits(objection);

	// A change that was saved here and not applied gives way to this version.
	// Should Kea not come up with it, that is no reason to apply the change,
	// nor one of which nobody can tell. Only with the note of 0.17.0 it is known
	// to be none.
	let applied = !daemon.running || (here.exists &&
		(status.reachable ? has_read(env, memory, name, here, status) : has_started_with(env, memory, name, here)));
	// Kea was started with this very file, and may have read a later one that is gone
	// by now: this one was applied, and the copy is of the time before.
	let started = applied == null && (started_with(env, memory, name, here) || spared(env, memory, name));
	let ran = applied !== true && !started ? fs.readfile(running_file(ctx, name)) : null;

	if (applied !== true && !started && here.exists && ran == null &&
	    !(applied == null && noted_without_hash(memory, name, here, env.asked(name))))
		return held_word(item.version, { name, invalid: here.code in [ 'unreadable', 'invalid-here' ] });

	// What the file is compared to when the node goes back to it. Without that
	// it would pass for an edit made then, later than this version.
	let former = memory.known[name];

	if (former && ran != null) {
		let part = pair.share(name, ran, own);

		if (!part.code)
			former = { ...remember(edit ?? former, pair.comparable(name, part.config),
				length(pair.peer_names(name, part.parsed)) > 0), author: '' };
	}
	else if (former && edit && edit != former && here.text != null) {
		former = remember(edit, here.text, length(pair.peer_names(name, here.parsed)) > 0);
	}

	let next = remember(item, item_text(name, item), length(pair.peer_names(name, made.config)) > 0);
	let base = here.sig ?? '';
	let lost = [];
	let keep = content => {
		let id = content != null ? config.keep_text(ctx, name, content) : null;

		return id && config.pin_backup(ctx, name, id) ? id : null;
	};
	let saved = config.save(ctx, name, content, base, (backup, written) => {
		if (env.installed && !env.installed())
			return false;

		lost = replaced(env, memory, me, name, item, edit, backup);

		if ((reads || length(lost)) && backup && !config.pin_backup(ctx, name, backup))
			return false;

		let ran_in = keep(ran);

		if (ran != null && !ran_in)
			return false;

		for (let entry in filter(lost, entry => entry.ran)) {
			let other = ran_in ? null : in_force(env, memory, name, here, own);

			entry.note.backup = ran_in ?? (other ? keep(other.file) ?? '' : backup);
		}

		if (!reads)
			return true;

		memory.trial = {
			name, version: item.version, author: item.author, base, backup, ran: ran_in, written, former, next,
			errors: status.reachable ? socket_errors(status) : [],
			silent: daemon.running && !status.reachable && !(status.reason in NO_SOCKET),
			dead: daemon.died,
			contact, lost
		};

		return save_memory(ctx, memory);
	}, config.SHARED);

	if (!saved.result) {
		memory.trial = null;

		if (saved.busy || !(saved.validation || index(text(saved.error), 'refused: ') == 0))
			return waits('busy', text(saved.error));

		return refuse(memory, name, item, 'invalid',
			reason(ctx, saved.validation, content) || reason(ctx, saved.error, content));
	}

	memory.known[name] = next;
	memory.known[name].sig = saved.revision;
	delete memory.uncertain[name];

	if (!reads) {
		tell(memory, lost);

		return word_of(env, memory, name, item.version, activity(env, memory, name, { sig: saved.revision }));
	}

	if (status.reachable)
		note_sockets(memory, name, former?.version ?? '', memory.trial.errors);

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
	memory.known[name].sig = here.sig;
	delete memory.refused[name];

	return made;
}

// Whether the version the node knows is a change that was made here, and what was in
// force before it. "anew" tells the partner that another text was in force here until this
// node made the version. "made" does not: a text that is put back can be an earlier
// change of this node, and what came between was only saved.
function note_made(memory, name, made, instead, anew) {
	let known = memory.known[name];

	known.made = made;
	known.anew = anew;

	if (made)
		known.instead = instead;
}

// Keep the last text that was in force here. It goes on being a change of this node when
// the version is another one by now, as long as no other node had it in force as well.
function note_ran(memory, me, name, known) {
	let last = memory.ran[name];

	if (known.made == true)
		memory.ran[name] = { text: known.text, made: true, instead: known.instead, time: pair.edited_at(known) };
	else if (last?.text != known.text || last.made != true || runs_elsewhere(memory.state, me, name, known.version))
		memory.ran[name] = { text: known.text, made: false };
}

// Whether an edit only takes back a change that was saved on this node and never
// in force on it. The version it belongs to may be one of the partner, where
// somebody made the same change.
function takes_back(env, memory, name, known, here) {
	// The note is good for ten minutes, and the node may have to wait for longer.
	if (known?.taken != null && known.taken == (here.sig || here.text))
		return true;

	let back = known ? env.taken_back(name) : null;
	let said = memory.words[name];

	if (!back || (said?.version == known.version && said.state == 'runs'))
		return false;

	return name == pair.SERVICES ?
		sprintf('%J', back.from) == known.text && sprintf('%J', back.to) == here.text :
		back.from == known.sig && contents(back.to) != '' && contents(back.to) == contents(here.sig);
}

// The word of a node on an item that is in its file.
function in_file(env, memory, name, item, here) {
	let before = memory.words[name];

	// With Kea stopped altogether nobody can see whether a switch was
	// applied. What was said of this version before holds.
	if (name == pair.SERVICES)
		return { version: item.version, state: (switched(env) ?? (before?.version == item.version && before.state == 'runs')) ?
			'runs' : 'written' };

	if (before?.version != item.version || before.state != 'runs')
		return word_of(env, memory, name, item.version, activity(env, memory, name, here));

	// A confirmed file does not establish current service readiness.
	if (env.daemon(name).running) {
		delete memory.down[name];
		return word_of(env, memory, name, item.version, activity(env, memory, name, here));
	}

	memory.down[name] ??= env.mono();

	if (env.mono() - memory.down[name] < RESTART)
		return before;

	delete memory.down[name];

	return word_of(env, memory, name, item.version, activity(env, memory, name, here));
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

	let looked = env.mono();
	let here = local(env, name, own);

	if (here.code == 'busy')
		return { version: item?.version, state: 'blocked', code: 'busy' };

	if (name != pair.SERVICES)
		note_file(env, memory, name, here.sig ?? '', looked);

	if (item && here.exists && !here.code && here.text == item_text(name, item)) {
		let before = memory.known[name];
		// Whether the change was made here, be it that another node made it as well and
		// was first. It is that of both as soon as the other one runs with it. Who changed
		// it after that, and put it back, had it too. Another change that was saved here
		// and never in force does not count: with the text of before it the node only has
		// what it had all along, and that is a change of its own when it was one before.
		// A node with 0.17.4 did not note it: its own version was its change.
		let ran = memory.ran[name];
		let last = before?.text == here.text ? before : (ran?.text == here.text ? ran : null);
		let made = before != null && !runs_elsewhere(memory.state, me, name, item.version) &&
			(before.version == item.version ? (before.made ?? before.author == me) == true :
				here.text != (ran?.text ?? before.text) ||
				(last?.made == true && !pair.follows(item, before.version)));
		let instead = last?.made == true ? last.instead : ran?.text;

		memory.known[name] = remember(item, here.text, length(pair.peer_names(name, here.parsed)) > 0);
		memory.known[name].sig = here.sig;
		note_made(memory, name, made, instead, before?.version == item.version && before.anew == true);
		delete memory.uncertain[name];
		delete memory.refused[name];

		return in_file(env, memory, name, item, here);
	}

	let known = memory.known[name];
	let edit = known;

	if (here.exists && name in memory.uncertain && memory.uncertain[name] != (here.sig || here.content))
		return { version: item?.version, state: 'blocked', code: 'base-lost' };

	// An unchanged file can look different when an interface or a
	// delegated prefix disappears. Do not publish a literal in its place.
	if (known?.sig && known.sig == here.sig && known.text != here.text)
		return { version: known.version, state: 'blocked', code: 'address-changed' };

	// A node that has not been in the pair takes what the pair has. It adds
	// only what the pair does not have.
	if (here.exists && (known ? here.code || here.text != known.text : !item)) {
		let against = objection(env, memory, name, here);

		let back = takes_back(env, memory, name, known, here);

		if (back)
			known.taken = here.sig || here.text;

		// What is taken back is of the time of that change: whatever was changed on the
		// partner since goes on counting as the later one. The time of the version is
		// another one when it was made from one of a time to come.
		let at = back ? min(pair.edited_at(known), here.changed) : here.changed;

		edit = pair.successor(known, me, at, env.random(), here.content ?? '');

		// The partner has made the same change and applied it. That is not undone from
		// here, where it was only saved: this node takes it from there.
		if (back && item && !against && made_elsewhere(memory.state, me, name, known.version)) {
			edit = { ...known, author: '', made: false };
		}
		else if (!item || pair.later(item, edit) == edit) {
			if (against) {
				// Of a daemon that is switched off, the pair may well have no
				// configuration. The example of the Control Agent's package
				// is one that Kea does not accept as it is.
				if (!item && !daemon.enabled && !daemon.running)
					return null;

				return { version: known?.version ?? '', state: 'blocked', ...against };
			}

			item = publish(env, memory, me, name, here, known, at);
			// What the node ran with all along is one of its own only when it was one before.
			let ran = memory.ran[name];
			let again = ran != null && ran.text == here.text;

			note_made(memory, name, !again || ran.made == true, again ? ran.instead : ran?.text, ran != null && !again);
			env.log(`${name}: an edit made on this node goes to the pair`);

			return in_file(env, memory, name, item, here);
		}
	}

	return item ? take(env, memory, me, name, item, here, own, edit, words) : null;
}

// ---- one look -----------------------------------------------------------------------

// What keeps the files of this node from being those of a pair: null, or
// { item, code, detail }. Without a file that cannot be shared a pair would
// be started that has none, and take that of the partner.
export function start_objection(env, memory) {
	memory ??= load_memory(env.ctx);

	let own = identity(env, memory);

	if (own.name == '')
		return { item: 'dhcp4', code: 'unknown-name', detail: dhcp_files(env.ctx).name };

	for (let name in config.CONFIG_ORDER) {
		let daemon = env.daemon(name);

		// The file for DHCPv4 is what the pair is about, also while its
		// server is switched off.
		if (!daemon.installed || !(name == 'dhcp4' || daemon.enabled || daemon.running))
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
	memory.lost = word.lost ?? [];

	for (let name, item in memory.state.items) {
		if (word.items[name]?.version == item.version &&
		    !(word.items[name].state in [ 'refused', 'waits', 'blocked', 'absent' ]))
			memory.known[name] = remember(item, item_text(name, item),
				length(pair.peer_names(name, jsonc.parse(item.content).config)) > 0);
		else if (word.items[name])
			memory.uncertain[name] = word.items[name].base ?? '';
	}
}

function write_shared(env, content, seen) {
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

	// The transport can deliver another generation while the file is
	// being encoded, written or dated. Leave it intact for the next merge.
	if (fs.readfile(file) != seen || !fs.rename(next, file)) {
		fs.unlink(next);
		return false;
	}

	return true;
}

// Why clients would be left without an answer for some seconds if this node
// of a pair had Kea read its files now, or null. The pages ask the user
// then: with a partner that is gone for good there is no better moment.
export function apply_objection(env, action) {
	let memory = load_memory(env.ctx);

	memory.state = pair.merge(memory.state, read_shared(env).state);

	return memory.state.enabled ? reload_objection(env, memory, [], action == 'restart') : null;
};

// Look once at the pair and at the files of this node, and do what is to be
// done. Returns { enabled, code, settled }: "code" when the shared file is
// of a later release and was left alone, "settled" when nothing is open.
export function step(env, memory) {
	watch_clock(env, memory);

	let ctx = env.ctx;
	let actions = requested(ctx);
	let marks = {};

	if ('seen' in actions) {
		try {
			marks = object(json(fs.readfile(request_file(ctx, 'seen')) ?? ''));
		}
		catch (e) {
		}
	}

	let seen = fs.readfile(shared_file(ctx));
	let read = read_shared(env);

	for (let action in actions)
		fs.unlink(request_file(ctx, action));

	if (read.code == 'newer')
		return { enabled: true, code: 'newer', settled: false };

	memory.state = pair.merge(memory.state, read.state);

	if (memory.trial) {
		let name = memory.trial.name;
		let result = resume(env, memory);

		if (memory.trial)
			memory.words[name] = result;
	}

	let own = identity(env, memory);
	let me = own.name;

	recall(memory, me);

	if ('stop' in actions) {
		memory.state.enabled = false;
		memory.state.changed = max(env.now(), memory.state.changed + 1);
	}

	for (let node, at in marks)
		memory.state.ack[node] = max(pair.seen(memory.state, node), +at || 0);

	memory.lost = filter(memory.lost, entry => entry.at > pair.seen(memory.state, me));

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

	// Without a name nothing is said or done, see own_name(). What the user
	// asked for is kept all the same.
	let named = me != '';

	memory.unnamed = memory.state.enabled && !named ? (memory.unnamed || env.now()) : 0;

	// Where a pair is started, on which node, says whose configuration it
	// is to have. The other node joins with nothing of its own, also when
	// it was in the pair before and was changed since.
	if (memory.state.enabled && named && memory.since != memory.state.changed) {
		if (!('start' in actions))
			memory.known = {};

		memory.uncertain = {};
		memory.since = memory.state.changed;
		memory.arrived = {};
	}

	if (memory.state.enabled && named) {
		let words = memory.trial ? memory.words : {};

		if (!memory.trial)
			note_asked(env, memory, own);

		for (let name in pair.ITEMS) {
			if (memory.trial || (env.installed && !env.installed())) {
				// What was not looked at is as it was.
				words = { ...memory.words, ...words };
				break;
			}

			let word = settle(env, memory, me, name, own, words);

			if (word) {
				let known = memory.known[name];

				if (known && known.version == word.version && word.state in pair.IN_FORCE)
					word.base = name == pair.SERVICES ? known.text : known.sig;

				// It may be the word of the last look.
				delete word.made;
				delete word.anew;

				if (known && known.version == word.version) {
					word.made = known.made == true;
					word.anew = known.anew == true;

					// The last text in force here, be it with a socket that was missing before
					if (word.state == 'runs' || (word.code == 'sockets' && word.old == true))
						note_ran(memory, me, name, known);
				}

				words[name] = word;
			}
		}

		if (env.installed && !env.installed())
			return { enabled: memory.state.enabled, settled: false };

		memory.words = words;
		memory.spoke = me;
		pair.speak(memory.state, me, env.label(), words, memory.lost);

		let kept = {};

		for (let id in [ memory.trial?.backup, memory.trial?.ran, ...map(memory.trial?.lost ?? [], entry => entry.note.backup) ])
			if (text(id) != '')
				kept[memory.trial.name] = [ ...(kept[memory.trial.name] ?? []), id ];

		for (let entry in memory.lost)
			if (text(entry.backup) != '')
				kept[entry.item] = [ ...(kept[entry.item] ?? []), entry.backup ];

		config.keep_backups(ctx, kept);
	}

	// This may have taken a minute, and the partner said something meanwhile.
	let incoming = fs.readfile(shared_file(ctx));

	if (incoming != seen) {
		seen = incoming;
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
			if (!write_shared(env, content, seen))
				return { enabled: memory.state.enabled, settled: false };

			memory.pending = true;
		}

		// A busy transport must not hold up the next observation of Kea.
		// Retry in another pass, with the newest state of both nodes.
		if (memory.pending)
			memory.pending = !env.push(SESSION);
	}

	let open = filter(keys(memory.words), name => !(memory.words[name].state in pair.IN_FORCE));

	return { enabled: memory.state.enabled, settled: !memory.unnamed && !memory.pending && !length(open) && !length(memory.down) };
};

// The application is being removed from this node: tell the partner, which
// would otherwise go on calling the pair identical.
export function leave(env, memory) {
	let deadline = env.mono() + FAREWELL;

	// There is no later look to make up for it: a session of the partner may
	// be under way, or have just changed the file. That one is dated later then, and
	// takes the place of this one in the session, which ends well all the same.
	while (true) {
		let seen = fs.readfile(shared_file(env.ctx));
		let read = read_shared(env);

		if (!read.state && !memory.state.changed || read.code == 'newer')
			return;

		memory.state = pair.merge(memory.state, read.state);

		let me = identity(env, memory).name;

		pair.say_goodbye(memory.state, me);

		let said = () => !memory.state.nodes[me] || read_shared(env).state?.nodes?.[me]?.left;

		if (write_shared(env, pair.encode(memory.state), seen) && env.push(SESSION) && said()) {
			// A partner whose file was changed after the session had listed it keeps that one,
			// and nothing tells this node. So its file is asked for: with the oldest of dates the
			// one here loses to any other, and is still here only when the partner has the same.
			// At once the partner would refuse the session, being still at work on the last one.
			env.date(shared_file(env.ctx), 1);

			for (let ended = false; !ended && env.mono() < deadline; ended = env.push(SESSION))
				env.sleep(1000);

			if (said())
				return;
		}

		if (env.mono() >= deadline)
			return;

		env.sleep(1000);
	}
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

// Kea 3 reports this ID in disabled-by-local-command. A plain enable
// would instead release an independent administrator's dhcp-disable.
export const HOLD_ORIGIN = 1999;

function held_file(ctx, name) {
	return fs.dirname(ctx.lock_file) + '/pair-held-' + name;
}

function hold(env, seconds) {
	if (seconds < 1)
		return;

	for (let name in DHCP) {
		if (!env.daemon(name).running || env.status(name).reason in NO_SOCKET)
			continue;

		let file = held_file(env.ctx, name);

		config.mkdir_p(fs.dirname(file), 0o700);

		if (!config.is_file(file) && !config.write_private(file, '')) {
			env.log(name + ': cannot record the DHCP hold');
			continue;
		}

		// Keep the marker even on a lost reply. The command can have
		// reached Kea, and release is scoped to this origin.
		let reply = env.command(name, { command: 'dhcp-disable',
			arguments: { 'origin-id': HOLD_ORIGIN, 'max-period': seconds } });

		if (reply?.result !== 0)
			env.log(name + ': DHCP hold not confirmed');
	}
}

export function release(env) {
	let done = true;
	let former = fs.dirname(env.ctx.lock_file) + '/pair-held';

	// Left by 0.17.0, which held both servers without a name for it. Each is
	// let go once: later that would end a dhcp-disable of the user.
	if (config.is_file(former)) {
		let names = filter(split(fs.readfile(former) ?? '', ' '), name => name in DHCP);
		let held = filter(length(names) ? names : DHCP, name => env.daemon(name).running &&
			!(env.status(name).reason in NO_SOCKET) && env.command(name, { command: 'dhcp-enable' })?.result !== 0);

		if (length(held))
			done = false;

		if (!length(held) || !config.write_private(former, join(' ', held)))
			fs.unlink(former);
	}

	for (let name in DHCP) {
		let file = held_file(env.ctx, name);

		if (!config.is_file(file))
			continue;

		if (env.daemon(name).running && env.command(name, { command: 'dhcp-enable',
		    arguments: { 'origin-id': HOLD_ORIGIN } })?.result !== 0) {
			done = false;
			continue;
		}

		fs.unlink(file);
	}

	return done;
};

// Reasons to wait with a version that pass by themselves within seconds
const PASSES = [ 'busy', 'partner-away', 'no-status' ];

// Whether this node is about to take a version for a DHCP server. The other
// one may still be starting with it. And for a short time ("lately") also
// when it said that the version was not applied, since a node that could not
// reach this one says the next thing some seconds late, or when something
// kept this node from taking it that passes.
function about_to_take(memory, lately) {
	for (let name in DHCP) {
		let mine = memory.words[name];

		if (!(mine?.state in [ 'waits', 'blocked' ]))
			continue;

		if (lately && mine.code in PASSES)
			return true;

		if (mine.code != 'author')
			continue;

		for (let node, word in memory.state.nodes) {
			let said = word.items[name];

			if (said?.version == mine.version && (said.state == 'starting' || (lately && said.state in [ 'written', 'runs' ])))
				return true;
		}
	}

	return false;
}

export function return_to_pair(env, memory) {
	let deadline = env.mono() + HOLD;
	let left = () => deadline - env.mono();
	// Short at first, for the reason given at SESSION_HELD
	let ask = () => env.push(min(left() > HOLD / 2 ? SESSION_HELD : SESSION, max(1, left()) * 1000));

	if (!memory.state.enabled) {
		release(env);
		return step(env, memory);
	}

	memory.refused = {};

	let reached = false;

	// Told again and again: Kea may only just have come up, and may have
	// read its files since.
	while (!reached && left() > 0) {
		hold(env, left());
		reached = ask();

		if (!reached)
			env.sleep(1000);
	}

	// The partner may have had to put its newer state over an older file of
	// this node first.
	if (reached) {
		for (let i = 0; i < 3 && left() > 0; i++) {
			hold(env, left());
			env.sleep(1000);
		}

		ask();
		hold(env, left());
	}

	env.log(reached ? 'back in the pair, the partner was asked for its configuration' :
		'the partner cannot be reached, serving with the configuration of this node');

	if (!reached)
		release(env);

	memory.returning = true;

	let found = step(env, memory);

	// The partner may have begun with its version just now, and says so when
	// its server has settled, which takes some seconds. This node would
	// serve with its former file until then. A change that its user has not
	// applied is not waited for long: the partner serves without it as well.
	let since = env.mono();

	while (reached && left() > 0 && about_to_take(memory, env.mono() - since < 2 * FOLLOW)) {
		hold(env, left());
		env.sleep(1000);
		ask();
		found = step(env, memory);
	}

	for (let name in DHCP)
		if (memory.words[name]?.state in [ 'waits', 'blocked' ])
			env.log(`${name}: serving with the file of this node for now: ${memory.words[name].code}`);

	memory.returning = false;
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
	let key = join('|', map(files, file => file + ' ' + config.stat_revision(file)));

	if (last_read?.key == key && env.mono() - last_read.at < 10)
		return last_read;

	let memory = read_memory(ctx);
	let read = read_shared(env);
	let state = pair.merge(memory.state, read.state);
	let here = dhcp_files(ctx).servers;
	let shared = dhcp_items(state);
	let peers = [];

	for (let name in DHCP)
		if (!length(peers))
			peers = pair.peer_names(name, here[name]);

	let members = pair.members(state);

	// The configurations themselves are large, and not needed any more.
	for (let name, item in state.items)
		item.content = '';

	last_read = { key, at: env.mono(), file: read.code ?? 'ok', memory: { ...memory, state },
		state, here, shared, peers, members };

	return last_read;
}

// What the pages show. Nothing of the configuration is in it but the names of the servers.
export function report(env, details) {
	let all = read_all(env);
	let state = all.state;
	let me = own_name(env, all.memory, all.here, all.shared, env.own());
	let found = pair.verdict(state, env.now(), all.memory.arrived, all.members);

	if (state.enabled && me == '') {
		let bad = all.memory.unnamed && env.now() - all.memory.unnamed > pair.GRACE;

		unshift(found.problems, { node: '', item: 'dhcp4', code: 'unknown-name', detail: dhcp_files(env.ctx).name,
			level: bad ? 'bad' : 'wait' });
		found.level = bad || found.level == 'bad' ? 'bad' : 'wait';
	}

	// Diagnostic text may predate a secret rotation or have come from
	// an older peer. No current configuration can safely redact it.
	if (!details)
		for (let problem in found.problems)
			problem.detail = '';

	let names = length(all.peers) ? all.peers : all.members;
	let items = {};

	for (let name, item in state.items)
		items[name] = { version: item.version, time: pair.edited_at(item), author: item.author };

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
