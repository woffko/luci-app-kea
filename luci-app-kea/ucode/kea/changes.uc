// SPDX-License-Identifier: Apache-2.0

'use strict';

// What was changed on the pages and is not in force yet: a file that was saved
// while its daemon runs with the one before, and a daemon that was switched on or
// off. LuCI shows its own changes of that kind at the top of every page, and this
// is where the same comes from for Kea.
//
// Before a file is replaced, the text the daemon runs with is kept, together with
// the time of the change since the start of the system. That is as long good as
// the process is older, also when the file has that text again: then nothing waits,
// but the next change needs to know it. The notes are in /var/run: after a start of
// the system Kea runs with the files as they are.
//
// A note may be missing, as for a file somebody wrote by hand. So this tells what
// waits for the user of the pages, and nothing that the service of a pair relies
// on: that proves by itself what Kea runs with, see pairing.uc.

import * as fs from 'fs';
import * as config from 'luci.kea.config';
import * as jsonc from 'luci.kea.jsonc';
import * as node from 'luci.kea.node';
import * as pair from 'luci.kea.pair';
import * as pairing from 'luci.kea.pairing';
import * as runtime from 'luci.kea.runtime';
import * as service from 'luci.kea.service';

const SWITCHES = 'switches';

function notes_dir(ctx) {
	return fs.dirname(ctx.lock_file) + '/waiting';
}

function note_file(ctx, name) {
	return notes_dir(ctx) + '/' + name;
}

function read_note(ctx, name) {
	let note = null;

	try {
		note = json(fs.readfile(note_file(ctx, name)) ?? '');
	}
	catch (e) {
	}

	return type(note) == 'object' ? note : null;
}

function write_note(ctx, name, note) {
	let file = note_file(ctx, name);

	config.mkdir_p(notes_dir(ctx), 0o700);

	if (!config.write_private(file + '.new', sprintf('%J\n', note)) || !fs.rename(file + '.new', file))
		fs.unlink(file + '.new');
}

function drop_note(ctx, name) {
	fs.unlink(note_file(ctx, name));
	fs.unlink(note_file(ctx, name) + '.was');
}

// How long a slow router may take from the start of a daemon until it has read its
// file and answers, in seconds
const STARTS = 30;

// What Kea says of its times, or null without an answer: { age, read, first, at, by }. "age" is
// the seconds since its start, and "read" how long after it Kea took its configuration.
// Kea counts by the clock, so "read" stays the same until it takes another one, also when
// the clock is set, and "age" does not. "first" tells that it is the one of its start. A
// large one takes seconds. But Kea opens its socket near the end of that, and leaves it
// as it is with every later one.
//
// "at" is the time of that by the clock. "ran" is the text that names the socket, and
// "by" has it for what is asked next.
function times(ctx, name, ran) {
	let now = time();
	let status = runtime.control(ctx, name, 'status-get', ran)?.arguments;

	if (type(status) != 'object' || type(status.uptime) != 'int' || type(status.reload) != 'int')
		return null;

	let read = status.uptime - status.reload;
	let first = read >= -1 && read <= 1;

	if (!first && read > 1 && read <= STARTS) {
		let socket = config.control_socket(ctx, name, ran ?? fs.readfile(config.path(ctx, name)));
		let opened = socket ? fs.stat(socket)?.ctime : null;

		first = opened != null && now - status.reload - opened >= -1 && now - status.reload - opened <= 1;
	}

	return { age: status.uptime, read, first, at: now - status.reload, by: ran };
}

// Kea takes a configuration with "config-set" as well, and says the same of it as of a
// reload. So that has to be compared: with "was", the text Kea had before, and with the
// one that is in the file. true when Kea has neither, false when it has that of the
// file, and null when nobody can tell. "by" names the socket, see times().
function given_another(ctx, name, was, now, by) {
	let ran = jsonc.parse(was).config;
	let file = jsonc.parse(now).config;
	let runs = runtime.control(ctx, name, { command: 'config-get' }, by ?? was)?.arguments;

	return type(ran) == 'object' && type(file) == 'object' && type(runs) == 'object' ?
		pairing.runs_another(ran, file, runs) : null;
}

// Whether what Kea has is all of this text. "ran" names the socket, see times().
function has_all(ctx, name, text, ran) {
	let file = jsonc.parse(text).config;
	let runs = runtime.control(ctx, name, { command: 'config-get' }, ran ?? text)?.arguments;

	return type(file) == 'object' && type(runs) == 'object' && pairing.runs_file(file, runs);
}

// Its times, asked at the socket of the text Kea had by the note of a change, or without
// an answer there at that of the file ("now"), which Kea opened when it took that since.
function asked_of(ctx, name, now) {
	let was = read_note(ctx, name) ? fs.readfile(note_file(ctx, name) + '.was') : null;
	let told = times(ctx, name, was ?? now);

	if (told || was == null || !now || config.control_socket(ctx, name, was) == config.control_socket(ctx, name, now))
		return told;

	told = times(ctx, name, now);

	return told && { ...told, first: false };
}

// What the daemon runs with by the note of a change before: { text, unsure, other, read },
// or null without one. "now" is the text of the file, and "known" what watch() asked.
// A process that was started since the change has read the file there is; the kernel
// counts its start in hundredths of a second, rounded down. One that goes on may have
// been told to read it from elsewhere, or been given another one. Then it is "other",
// and nobody knows what the daemon runs with. Without an answer that holds only for now.
function noted(ctx, name, now, known) {
	let note = read_note(ctx, name);

	if (!note)
		return null;

	let was = fs.readfile(note_file(ctx, name) + '.was');
	let daemon = known?.now ?? node.daemon(ctx, name);

	if (was == null || !daemon.running || daemon.started == null || daemon.started + 0.01 > +note.at) {
		drop_note(ctx, name);

		return null;
	}

	let told = known ? known.times : asked_of(ctx, name, now);
	let ran = { text: was, unsure: note.unsure == true, other: note.unsure == true,
		read: note.read ?? (told?.first ? told.read : null) };

	if (!told) {
		ran.unsure ||= note.read != null || config.control_socket(ctx, name, was) != null;

		return ran;
	}

	if (note.read != null ? told.read <= note.read + 1 && told.read >= note.read - 1 : told.first)
		return ran;

	if (was == now) {
		// Read again, it may be
		let same = has_all(ctx, name, was, told.by);

		if (!same && !ran.other) {
			drop_note(ctx, name);

			return null;
		}

		ran.unsure = ran.other = !same;
	}
	else {
		let another = given_another(ctx, name, was, now, told.by);

		if (another === false) {
			drop_note(ctx, name);

			return null;
		}

		ran.unsure = true;

		if (another == null)
			return ran;

		ran.other = true;
	}

	ran.read = told.read;
	write_note(ctx, name, { at: note.at, read: ran.read, unsure: ran.other });

	return ran;
}

// That, when it is not what the file has: { text, unsure }, or null
function former(ctx, name, now) {
	let ran = noted(ctx, name, now);

	return ran && (ran.text != now || ran.other) ? ran : null;
}

// The time of the start of a daemon by the clock of then, in seconds. The kernel counts
// from the start of the system, so that gives the time by the clock of now. When that
// was set forward since, it is too late by as much. Kea writes a file with the number of
// its process before it reads its configuration. Without that, the age it tells is by
// the clock as well, in whole seconds.
function started_at(ctx, name, daemon, told) {
	let now = ctx.clock ? [ ctx.clock(), 0 ] : clock();
	let at = now[0] + now[1] / 1000000000.0 - (service.uptime() - daemon.started);
	let setting = filter(split(fs.readfile(`/proc/${daemon.pid}/environ`) ?? '', '\0'), one => index(one, 'KEA_PIDFILE_DIR=') == 0)[0];
	let binary = config.CONFIGS[name].binary;
	let file = `${setting ? substr(setting, 16) : ctx.run_dir}/${binary}.${binary}.pid`;

	if (daemon.pid && trim(fs.readfile(file) ?? '') == `${daemon.pid}`) {
		let wrote = fs.stat(file)?.ctime ?? at;

		return { at: int(min(at, wrote)), latest: int(max(at, wrote)) };
	}

	let by_kea = told ? now[0] - told.age - 1 : at;

	by_kea = int(by_kea < at - 2 ? by_kea : at);

	return { at: by_kea, latest: by_kea };
}

// Whether the daemon runs with the file that a save replaces ("before"), and not
// with an older one: somebody may have changed that by hand and not applied it. The
// time of a file is in whole seconds, and what cannot be told is no yes: with that,
// the user would be told a lie, and get back a file Kea never ran with.
function in_force(ctx, name, before) {
	let daemon = before.daemon?.now, told = before.daemon?.times;

	if (before.text == null || !daemon?.running || daemon.started == null)
		return false;

	// Kea got a configuration since its start. It may be this file, or any other.
	if (told && !told.first)
		return before.changed != null && before.changed <= told.at && has_all(ctx, name, before.text);

	// It may read the new file still.
	if (!told && service.uptime() - daemon.started < (ctx.starts ?? STARTS))
		return false;

	let start = started_at(ctx, name, daemon, told);
	let asked = service.asked(ctx);

	// One of the second of the start may be from after it, unless Kea was started for it.
	return before.changed != null && (before.changed < start.at || (before.changed <= start.latest && before.revision != null &&
		asked?.files?.[name] == before.revision && daemon.started + 0.01 >= +(asked.since?.[name] ?? asked.at)));
}

// "before" is the file that was replaced: { text, revision, changed, daemon }, "text"
// being null when there was none, and "daemon" what was known of its daemon then, see
// watch().
function note_file_change(ctx, name, before) {
	// With one more change in the same file, Kea still runs with the first text.
	let ran = noted(ctx, name, before.text ?? '', before.daemon) ??
		{ text: before.text ?? '', unsure: !in_force(ctx, name, before), read: before.daemon?.times?.read };

	if (!node.daemon(ctx, name).running)
		return drop_note(ctx, name);

	config.mkdir_p(notes_dir(ctx), 0o700);

	// What only holds for now is told by the next look again.
	if (config.write_private(note_file(ctx, name) + '.was', ran.text))
		write_note(ctx, name, { at: service.uptime(), read: ran.read, unsure: ran.other ?? ran.unsure });
	else
		drop_note(ctx, name);
}

// Have every file that is saved with this context from now on noted. What the daemon
// says just before that is about the file of before.
export function watch(ctx) {
	ctx.changing = name => {
		try {
			return { now: node.daemon(ctx, name), times: asked_of(ctx, name, fs.readfile(config.path(ctx, name))) };
		}
		catch (e) {
			return null;
		}
	};
	ctx.changed = (name, before) => {
		// The file is in place, whatever becomes of the note.
		try {
			note_file_change(ctx, name, before);
		}
		catch (e) {
			drop_note(ctx, name);
		}
	};
};

// The daemons that were switched on or off since Kea was started, stopped or
// reloaded: { NAME: whether it was on }. While Kea is stopped nothing waits: the
// next start goes by the switches.
function switched(ctx) {
	let note = read_note(ctx, SWITCHES);

	if (!note)
		return {};

	let services = service.services(ctx);
	let waiting = {};
	let runs = false;

	for (let name in config.CONFIG_ORDER) {
		let daemon = node.daemon(ctx, name);
		let there = daemon.running || daemon.died;

		runs = runs || daemon.running;

		if (type(note[name]) == 'bool' && services[name] && services[name].enabled != note[name] &&
		    services[name].enabled != there)
			waiting[name] = note[name];
	}

	if (runs && length(waiting))
		return waiting;

	drop_note(ctx, SWITCHES);

	return {};
}

// Switch a daemon on or off, see service.set_service(), and note it.
export function set_service(ctx, name, enabled) {
	let was = service.services(ctx)[name]?.enabled;
	// Without what was applied from elsewhere since
	let note = switched(ctx);
	let reply = service.set_service(ctx, name, enabled);

	service.forget_taken_back(ctx, pair.SERVICES);

	if (reply.result && was != null && was != enabled) {
		note[name] ??= was;
		write_note(ctx, SWITCHES, note);
	}

	return reply;
};

// What waits: [ { name, kind } ], "kind" being "file", or "on" or "off" for a daemon
// that was switched. With "texts" a file has { path, was, now, revision, warnings,
// unsure } as well, for users who may change it. "unsure" says that "was" is the file
// of before, and that Kea may run with another one. Then the two may be the same.
export function waiting(ctx, texts) {
	let found = [];

	for (let name in config.CONFIG_ORDER) {
		if (!read_note(ctx, name))
			continue;

		// Taken before the text, see config.read()
		let file = config.path(ctx, name);
		let revision = config.revision(file);
		let now = fs.readfile(file);
		let was = former(ctx, name, now ?? '');

		if (was == null)
			continue;

		push(found, texts ? { name, kind: 'file', path: file, was: was.text, now: now ?? '', revision,
			warnings: config.warnings(ctx, name, now ?? ''), unsure: was.unsure } :
			{ name, kind: 'file' });
	}

	for (let name, was in switched(ctx))
		push(found, { name, kind: was ? 'off' : 'on' });

	return found;
};

// Whether a file has the text again that its daemon had before
function same_again(ctx, name) {
	return fs.readfile(note_file(ctx, name) + '.was') == fs.readfile(config.path(ctx, name));
}

// Kea was started or told to read its files. A daemon whose file is the one it had is
// left alone by that, and its note stays good, as do those in "kept": { NAME: ... }.
export function applied(ctx, kept) {
	for (let name in config.CONFIG_ORDER)
		if (!(name in kept) && (read_note(ctx, name)?.unsure || !same_again(ctx, name)))
			drop_note(ctx, name);

	drop_note(ctx, SWITCHES);
};

// The daemons that may have got a configuration since their start, over the socket or by a
// signal, which is not known to be the one of the file: { NAME: { started, ran } }. "ran"
// is the text that names the socket, and null when nobody answers there.
function strayed(ctx) {
	let found = {};

	for (let name in config.CONFIG_ORDER) {
		let daemon = node.daemon(ctx, name);

		if (!daemon.running)
			continue;

		let file = fs.readfile(config.path(ctx, name)) ?? '';
		let told = asked_of(ctx, name, file);

		if (told ? !told.first && !has_all(ctx, name, file, told.by) : noted(ctx, name, file)?.other)
			found[name] = { started: daemon.started, ran: told ? told.by ?? file : null };
	}

	return found;
}

// Whether a daemon is another process than before, or none, within "seconds"
function replaced(ctx, name, started, seconds) {
	for (let i = 0; i <= seconds * 10; i++) {
		let daemon = node.daemon(ctx, name);

		if (!daemon.running || daemon.started != started)
			return true;

		sleep(100);
	}

	return false;
}

// Have a daemon read its file that goes on after a reload. null, or why it did not.
function told_to_read(ctx, name, other) {
	// Without an answer there is the signal. It ends a process that has not read its
	// first file yet.
	if (other.ran == null)
		return service.uptime() - other.started < (ctx.starts ?? STARTS) ? 'it was started a moment ago' :
			system(`kill -HUP ${+node.daemon(ctx, name).pid} 2>/dev/null`) ? 'the process is gone' : null;

	let at = time();
	let told = runtime.control(ctx, name, { command: 'config-reload' }, other.ran);

	if (told?.result != null)
		return told.result === 0 ? null : told.text ?? 'it was refused';

	// It takes long, or it was about to end just then.
	for (let i = 0; i < 4; i++) {
		if (replaced(ctx, name, other.started, 1))
			return null;

		let now = asked_of(ctx, name, fs.readfile(config.path(ctx, name)));

		if (now && !now.first && now.at >= at)
			return null;
	}

	return told?.error ?? 'no answer';
}

// Start, stop, restart or reload Kea, see service.init_action(). At a reload procd starts
// those daemons again whose file is not the one it started them with, and leaves the others
// alone (measured). One of these may have got another configuration since, and is told to
// read its file. When it does not, "not_read" in the reply says why: { NAME: reason }.
export function init_action(ctx, action) {
	let others = action == 'reload' ? strayed(ctx) : {};
	let reply = service.init_action(ctx, action);

	if (!reply.result || !(action in [ 'start', 'reload', 'restart' ]))
		return reply;

	for (let name, other in others) {
		let why = replaced(ctx, name, other.started, 1) ? null : told_to_read(ctx, name, other);

		if (why != null)
			(reply.not_read ??= {})[name] = why;
	}

	// The change of one that did not goes on waiting.
	applied(ctx, reply.not_read);

	return reply;
};

// The package is removed: the notes hold the secrets of the files.
export function forget(ctx) {
	for (let name in [ ...config.CONFIG_ORDER, SWITCHES ])
		drop_note(ctx, name);

	service.forget_taken_back(ctx);
	fs.rmdir(notes_dir(ctx));
};

// Take back what waits: every file gets the text its daemon runs with, with a
// backup of the other one, and every switch goes back. "seen" is the list the user
// was shown, [ { name, kind, revision } ]: when something else waits by now, or one
// of the files is another one, nothing is done. In "taken" are the names of those
// that went back when a later one did not.
export function revert(ctx, seen) {
	let changed = { result: false, error: 'the changes that wait are others by now', changed: true };
	let told = list => sprintf('%J', sort(map(list, item => sprintf('%J', [ item?.name, item?.kind, item?.revision ]))));

	if (type(seen) != 'array')
		return changed;

	return config.locked(ctx, () => {
		let found = waiting(ctx, true);
		let files = filter(found, item => item.kind == 'file');
		let taken = [];

		if (!length(found) || told(found) != told(seen))
			return changed;

		if (length(filter(files, item => item.unsure)))
			return { result: false, error: 'nobody can tell what Kea runs with, so there is nothing to go back to' };

		// All of them or none
		for (let item in length(found) > 1 ? files : []) {
			let checked = config.check(ctx, item.name, item.was);

			if (!checked.valid)
				return { result: false, error: 'validation failed', validation: checked.output };
		}

		for (let item in files) {
			let reply = config.save(ctx, item.name, item.was, item.revision,
				(backup, written) => service.note_taken_back(ctx, item.name, item.revision, written), true);

			if (!reply.result)
				return { ...reply, taken };

			push(taken, item.name);
		}

		let switches = {};

		for (let item in found)
			if (item.kind != 'file')
				switches[item.name] = item.kind == 'off';

		if (length(switches)) {
			let from = node.switches(ctx);
			let to = {};

			for (let name, enabled in from)
				to[name] = switches[name] ?? enabled;

			service.note_taken_back(ctx, pair.SERVICES, from, to);

			let reply = service.set_services(ctx, switches);

			if (!reply.result) {
				service.forget_taken_back(ctx, pair.SERVICES);
				return { ...reply, taken };
			}
		}

		// The files are as their notes say.
		drop_note(ctx, SWITCHES);

		return { result: true };
	});
};
