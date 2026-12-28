// SPDX-License-Identifier: Apache-2.0

'use strict';

// What was changed on the pages and is not in force yet: a file that was saved
// while its daemon runs with the one before, and a daemon that was switched on or
// off. LuCI shows its own changes of that kind at the top of every page, and this
// is where the same comes from for Kea.
//
// Before a file is replaced, the text the daemon runs with is kept, together with
// the time of the change since the start of the system. That is as long good as
// the process is older. The notes are in /var/run: after a start of the system
// Kea runs with the files as they are.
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

// How long after its start Kea read its configuration, in seconds: 0 when it did
// not since, null without an answer. Kea counts both by the same clock, so this
// stays the same until it reads one again, also when the clock is set.
function reading(ctx, name) {
	let status = runtime.control(ctx, name, 'status-get')?.arguments;

	return type(status) == 'object' && type(status.uptime) == 'int' && type(status.reload) == 'int' ?
		status.uptime - status.reload : null;
}

// Whether a configuration that Kea got from elsewhere since is another one than the
// file. Kea takes one with "config-set" as well, and says the same of it as of a
// reload. "was" is the text it ran with before.
function given_another(ctx, name, was, now) {
	let ran = jsonc.parse(was).config;
	let file = jsonc.parse(now ?? '').config;
	let runs = runtime.control(ctx, name, { command: 'config-get' })?.arguments;

	return type(ran) == 'object' && type(file) == 'object' && type(runs) == 'object' &&
		pairing.runs_another(ran, file, runs);
}

// The text the daemon runs with when the file has another one that waits, or null.
// "now" is the text of the file. A process that was started since the change has
// read the file there is; the kernel counts its start in hundredths of a second,
// rounded down. One that goes on may have been told to read it from elsewhere.
function former(ctx, name, now) {
	let note = read_note(ctx, name);

	if (!note)
		return null;

	let was = fs.readfile(note_file(ctx, name) + '.was');
	let daemon = node.daemon(ctx, name);

	if (was != null && was != now && daemon.running && daemon.started != null && daemon.started + 0.01 <= +note.at) {
		let read = note.read != null ? reading(ctx, name) : null;
		let since = read != null && (read > note.read + 1 || read < note.read - 1);

		if (!since || given_another(ctx, name, was, now))
			return was;
	}

	drop_note(ctx, name);

	return null;
}

// Whether the daemon runs with the file that a save replaces ("before"), and not
// with an older one: somebody may have changed that by hand and not applied it.
// Either the application had Kea read that very file, or the file is older than
// the last reading.
function in_force(ctx, name, daemon, read, before) {
	if (before.revision != null && service.asked(ctx)?.files?.[name] == before.revision)
		return true;

	return daemon.started != null && before.changed != null &&
		before.changed <= time() - (service.uptime() - daemon.started) + (read ?? 0) + 1;
}

// "before" is the file that was replaced: { text, revision, changed }.
function note_file_change(ctx, name, before) {
	if (before.text == null)
		return drop_note(ctx, name);

	// With one more change in the same file, Kea still runs with the first text.
	let was = former(ctx, name, before.text);
	let unsure = was != null && read_note(ctx, name)?.unsure == true;
	let daemon = node.daemon(ctx, name);

	if (!daemon.running)
		return drop_note(ctx, name);

	let read = reading(ctx, name);

	if (was == null) {
		was = before.text;
		unsure = !in_force(ctx, name, daemon, read, before);
	}

	config.mkdir_p(notes_dir(ctx), 0o700);

	if (config.write_private(note_file(ctx, name) + '.was', was))
		write_note(ctx, name, { at: service.uptime(), read, unsure });
	else
		drop_note(ctx, name);
}

// Have every file that is saved with this context from now on noted.
export function watch(ctx) {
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
// of before, and that Kea may run with a still older one.
export function waiting(ctx, texts) {
	let found = [];

	for (let name in config.CONFIG_ORDER) {
		if (!read_note(ctx, name))
			continue;

		// Taken before the text, see config.read()
		let file = config.path(ctx, name);
		let revision = config.revision(file);
		let now = fs.readfile(file);
		let was = former(ctx, name, now);

		if (was == null)
			continue;

		push(found, texts ? { name, kind: 'file', path: file, was, now: now ?? '', revision,
			warnings: config.warnings(ctx, name, now ?? ''), unsure: read_note(ctx, name)?.unsure == true } :
			{ name, kind: 'file' });
	}

	for (let name, was in switched(ctx))
		push(found, { name, kind: was ? 'off' : 'on' });

	return found;
};

// Kea was started or told to read its files.
export function applied(ctx) {
	for (let name in [ ...config.CONFIG_ORDER, SWITCHES ])
		drop_note(ctx, name);
};

// The same when the package is removed: the notes hold the secrets of the files.
export function forget(ctx) {
	applied(ctx);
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
			return { result: false, error: 'nobody can tell what Kea runs with: the file was changed before without being applied' };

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

			if (!reply.result)
				return { ...reply, taken };
		}

		applied(ctx);

		return { result: true };
	});
};
