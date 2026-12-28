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
import * as node from 'luci.kea.node';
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

// Whether the daemon still runs with what it had at the time "at". A process that
// was started since has read the file there is; the kernel counts its start in
// hundredths of a second, rounded down. One that goes on may have been
// told to read it from elsewhere. Kea says how long ago that was, by the clock of
// the system: that counts only when the clock was not set since its start, which
// shows in the age Kea gives for itself.
function runs_on(ctx, name, at) {
	let daemon = node.daemon(ctx, name);

	if (!daemon.running || daemon.started == null || daemon.started + 0.01 > at)
		return false;

	let status = runtime.control(ctx, name, 'status-get')?.arguments;

	if (type(status) != 'object' || type(status.uptime) != 'int' || type(status.reload) != 'int')
		return true;

	let now = service.uptime();
	let age = now - daemon.started - status.uptime;

	return age < -3 || age > 3 || now - status.reload <= at + 1;
}

// The text the daemon runs with when the file has another one that waits, or null.
// "now" is the text of the file.
function former(ctx, name, now) {
	let note = read_note(ctx, name);

	if (!note)
		return null;

	let was = fs.readfile(note_file(ctx, name) + '.was');

	if (was != null && was != now && runs_on(ctx, name, +note.at))
		return was;

	drop_note(ctx, name);

	return null;
}

function note_file_change(ctx, name, before) {
	if (before == null)
		return drop_note(ctx, name);

	// With one more change in the same file, Kea still runs with the first text.
	let was = former(ctx, name, before) ?? before;

	if (!node.daemon(ctx, name).running)
		return drop_note(ctx, name);

	config.mkdir_p(notes_dir(ctx), 0o700);

	if (config.write_private(note_file(ctx, name) + '.was', was))
		write_note(ctx, name, { at: service.uptime() });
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

// Switch a daemon on or off, see service.set_service(), and note it.
export function set_service(ctx, name, enabled) {
	let was = service.services(ctx)[name]?.enabled;
	let reply = service.set_service(ctx, name, enabled);

	if (reply.result && was != null && was != enabled) {
		let note = read_note(ctx, SWITCHES) ?? {};

		note[name] ??= was;
		write_note(ctx, SWITCHES, note);
	}

	return reply;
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

// What waits: [ { name, kind } ], "kind" being "file", or "on" or "off" for a daemon
// that was switched. With "texts" a file has { path, was, now, revision, warnings }
// as well, for users who may change it.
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
			warnings: config.warnings(ctx, name, now ?? '') } : { name, kind: 'file' });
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
	fs.rmdir(notes_dir(ctx));
};

// Take back what waits: every file gets the text its daemon runs with, with a
// backup of the other one, and every switch goes back. "revisions" are those of the
// files the user has seen ({ NAME: REVISION }): one that was changed since stays.
export function revert(ctx, revisions) {
	for (let change in waiting(ctx, true)) {
		if (change.kind != 'file') {
			let reply = service.set_service(ctx, change.name, change.kind == 'off');

			if (!reply.result)
				return reply;

			continue;
		}

		let seen = revisions?.[change.name];

		if (type(seen) != 'string' || seen != change.revision)
			return { result: false, error: 'the file was changed meanwhile', changed: true };

		let saved = config.save(ctx, change.name, change.was, seen, null, true);

		if (!saved.result)
			return saved;
	}

	applied(ctx);

	return { result: true };
};
