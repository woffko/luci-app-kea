'use strict';

// What waits to be applied, against files and processes of the test. Needs the
// ucode "uci" and "ubus" modules, so it runs on OpenWrt.

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, mode, done } from '../lib.uc';
import * as changes from 'luci.kea.changes';
import * as config from 'luci.kea.config';
import * as node from 'luci.kea.node';
import * as pairing from 'luci.kea.pairing';
import * as service from 'luci.kea.service';

const root = tmpdir();
const NAMES = { dhcp4: 'dhcp4', dhcp6: 'dhcp6', dhcp_ddns: 'dhcp-ddns', ctrl_agent: 'ctrl-agent' };

config.mkdir_p(root + '/uci', 0o755);
config.mkdir_p(root + '/uci-state', 0o755);

// Processes that stand in for the daemons: { NAME: PID }
let daemons = {};
// What a daemon says of itself and runs with: { NAME: arguments }, or a function for it
let says = {};
let runs = {};
// The socket it answers at, when that matters
let sockets = {};

const ctx = config.context({
	root,
	run_dir: root + '/run',
	uci_dir: root + '/uci',
	uci_savedir: root + '/uci-state',
	validator: () => ({ valid: true, output: '' }),
	service_list: () => {
		let instances = {};

		for (let name, pid in daemons)
			instances[NAMES[name]] = pid ? { running: true, pid } : { running: false };

		return { kea: { instances } };
	}
});

// The daemons that were told to read their file
let sent = [];

ctx.control = (name, command, ran) => {
	if (command?.command == 'config-reload') {
		push(sent, name);

		return { error: 'no-reply' };
	}

	let told = (command?.command ?? command) == 'config-get' ? runs[name] : says[name];

	if (type(told) == 'function')
		told = told();

	if (sockets[name] && sockets[name] != config.control_socket(ctx, name, ran ?? fs.readfile(config.path(ctx, name))))
		return { error: 'connect-failed' };

	return told ? { result: 0, arguments: told } : { error: 'connect-failed' };
};

changes.watch(ctx);

// Only what start() started is ended: a test may name another process.
let started = {};

function stop(name) {
	if (started[name])
		system(`kill ${started[name]} 2>/dev/null`);

	delete started[name];
	delete daemons[name];
}

// Start one in the second after the last change of its file: the time of a file is in
// whole seconds, and one of the second of the start may be from after it. With "keep" it
// is started at once.
function start(name, keep, environment) {
	stop(name);

	while (!keep && time() <= fs.stat(config.path(ctx, name))?.ctime)
		sleep(20);

	sleep(keep ? 0 : 30);

	let out = fs.popen(`${environment ?? ''} sleep 600 >/dev/null 2>&1 & echo $!`);

	daemons[name] = started[name] = +trim(out.read('all'));
	out.close();

	if (environment) {
		config.mkdir_p(root + '/pid', 0o755);
		fs.writefile(`${root}/pid/kea-${NAMES[name]}.kea-${NAMES[name]}.pid`, `${daemons[name]}\n`);
	}

	says[name] = { uptime: 0, reload: 0 };
	delete runs[name];
	delete sockets[name];

	// The kernel counts the start in hundredths of a second.
	sleep(30);
}

function write_switches(states) {
	fs.writefile(root + '/uci/kea', join('', map(keys(states), name =>
		`config service '${name}'\n\toption disabled '${states[name] ? 0 : 1}'\n\n`)));
}

const text = n => sprintf('{ "Dhcp4": { "valid-lifetime": %d } }\n', n);
// One that names a control socket
const at_socket = (n, socket) => sprintf('{ "Dhcp4": { "valid-lifetime": %d, "control-socket": { "socket-type": "unix", "socket-name": "%s" } } }\n', n, socket);
const save = (n, name) => equal(config.save(ctx, name ?? 'dhcp4', text(n)).result, true);
const waits = () => map(changes.waiting(ctx), item => `${item.name}:${item.kind}`);
// What a page sends back of the list it showed
const seen = () => map(changes.waiting(ctx, true), item => ({ name: item.name, kind: item.kind, revision: item.revision }));
const unsure = () => changes.waiting(ctx, true)[0].unsure;
const file = config.path(ctx, 'dhcp4');
const notes = root + '/var/run/luci-app-kea/waiting';

// The note of the init script and of the application on what Kea was told to read
const asked = root + '/var/run/luci-app-kea/kea-asked';
const ask = at => fs.writefile(asked, sprintf('%J', { at, files: { dhcp4: config.revision(file) } }));

write_switches({ dhcp4: true, dhcp6: false });

test('while a daemon is stopped nothing waits', () => {
	save(100);
	save(200);
	equal(waits(), []);
	equal(fs.lsdir(notes) ?? [], []);
});

test('a file that is saved while its daemon runs waits until the daemon is another process', () => {
	start('dhcp4');
	save(300);
	equal(waits(), [ 'dhcp4:file' ]);
	equal(mode(notes), '700');
	equal(mode(notes + '/dhcp4.was'), '600');

	let item = changes.waiting(ctx, true)[0];

	equal([ item.was, item.now, item.path, item.revision, item.warnings, item.unsure ],
		[ text(200), text(300), file, config.revision(file), [], false ]);
	equal(changes.waiting(ctx)[0], { name: 'dhcp4', kind: 'file' }, 'nothing of the texts for a reader');

	start('dhcp4');
	equal(waits(), []);
	equal(fs.lsdir(notes) ?? [], [], 'the note is gone');
});

test('texts that are too long for one answer are left out, and it can be applied and taken back', () => {
	let long = (n, size) => sprintf('{ "Dhcp4": { "valid-lifetime": %d, "user-context": { "a": "%s" } } }\n', n, replace(sprintf(`%${size}s`, ''), / /g, 'x'));

	stop('dhcp4');
	fs.writefile(file, long(1, 500 * 1024));
	start('dhcp4');
	equal(config.save(ctx, 'dhcp4', long(2, 500 * 1024)).result, true);

	let item = changes.waiting(ctx, true)[0];

	equal([ item.name, item.too_large, item.was, item.now, item.revision, item.warnings ], [ 'dhcp4', true, null, null, config.revision(file), [] ]);
	equal(changes.revert(ctx, seen()).result, true);
	equal(fs.readfile(file) == long(1, 500 * 1024), true);

	// Of two the one that fits is shown, and both are taken back.
	start('dhcp6');
	save(1, 'dhcp6');
	start('dhcp6');
	equal(config.save(ctx, 'dhcp4', long(2, 500 * 1024)).result, true);
	save(2, 'dhcp6');
	equal(map(changes.waiting(ctx, true), item => [ item.name, item.too_large, item.was ]), [ [ 'dhcp4', true, null ], [ 'dhcp6', null, text(1) ] ]);
	equal(changes.revert(ctx, seen()).result, true);
	equal([ fs.readfile(file) == long(1, 500 * 1024), fs.readfile(config.path(ctx, 'dhcp6')), waits() ], [ true, text(1), [] ]);

	stop('dhcp6');
	fs.unlink(config.path(ctx, 'dhcp6'));
	stop('dhcp4');
	fs.writefile(file, text(300));
	start('dhcp4');
	equal([ waits(), changes.waiting(ctx, true) ], [ [], [] ]);
});

test('of several changes the daemon still has the text before the first one', () => {
	save(400);
	save(500);
	equal(changes.waiting(ctx, true)[0].was, text(300));

	// Applied from elsewhere, and changed again
	start('dhcp4');
	save(600);
	equal(changes.waiting(ctx, true)[0].was, text(500));

	// Changed back by hand
	save(500);
	equal(waits(), []);
});

test('Kea says itself that it has read its files since', () => {
	start('dhcp4');
	says.dhcp4 = { uptime: 60, reload: 20 };
	save(700);
	says.dhcp4 = { uptime: 75, reload: 35 };
	equal(waits(), [ 'dhcp4:file' ], 'that was before the change');
	says.dhcp4 = { uptime: 76, reload: 35 };
	equal(waits(), [ 'dhcp4:file' ], 'the seconds are cut off, each on its own');

	// The clock was set, by hours: both numbers go by it
	says.dhcp4 = { uptime: -7120, reload: -7160 };
	equal(waits(), [ 'dhcp4:file' ]);

	// Somebody sent config-reload.
	says.dhcp4 = { uptime: 90, reload: 2 };
	runs.dhcp4 = json(text(700));
	equal(waits(), []);

	// Or gave Kea a configuration that is not the file, nor need it be the one of before.
	start('dhcp4');
	save(710);
	equal(unsure(), false);
	says.dhcp4 = { uptime: 100, reload: 0 };
	runs.dhcp4 = json(text(9999));
	equal(waits(), [ 'dhcp4:file' ]);
	equal(unsure(), true);
	equal([ changes.revert(ctx, seen()).result, fs.readfile(file) ], [ false, text(710) ]);
	save(715);
	equal(unsure(), true, 'and it stays so');
	says.dhcp4 = { uptime: 130, reload: 0 };
	runs.dhcp4 = json(text(715));
	equal(waits(), []);

	start('dhcp4');
	save(800);
	says = {};
	equal(waits(), [ 'dhcp4:file' ], 'no answer');
});

test('after a reload by the application nothing waits', () => {
	equal(waits(), [ 'dhcp4:file' ]);
	changes.applied(ctx);
	equal(waits(), []);
});

const other = { result: false, error: 'the changes that wait are others by now', changed: true };

// procd leaves a daemon alone whose file is the one it was started with, whatever Kea has.
test('a change is told that is not applied by a reload, because procd left the daemon alone', () => {
	let init = root + '/etc/init.d/kea';
	let again = false, ends = 0;
	let services = ctx.service_list;
	let given = n => {
		says.dhcp4 = { uptime: 100, reload: 5 };
		runs.dhcp4 = json(text(n));
	};

	let before = fs.readfile(file);

	config.mkdir_p(root + '/etc/init.d', 0o755);
	fs.writefile(init, '#!/bin/sh\n: > "$0.ran"\nexit 0\n');
	fs.chmod(init, 0o755);
	changes.forget(ctx);
	fs.writefile(file, text(1000));
	start('dhcp4');

	// As procd does, with "again" after some looks
	ctx.service_list = () => {
		if (again && fs.access(init + '.ran') && ends-- <= 0) {
			fs.unlink(init + '.ran');
			start('dhcp4');
		}

		return services();
	};

	// Without a change nobody waits for a process to end, nor with one that was put back.
	ctx.ends = 100;
	equal(changes.init_action(ctx, 'reload'), { result: true });
	save(1001);
	save(1000);
	equal([ waits(), changes.init_action(ctx, 'reload') ], [ [], { result: true } ]);
	changes.forget(ctx);
	given(3000);
	equal(changes.init_action(ctx, 'reload'), { result: true });
	ctx.ends = 0.2;

	// Somebody gave it another one, and the page saves that of the start.
	fs.writefile(file, text(2000));
	given(2000);
	save(1000);
	equal(waits(), [ 'dhcp4:file' ]);
	equal([ changes.init_action(ctx, 'reload'), waits() ], [ { result: true, left: [ 'dhcp4' ] }, [ 'dhcp4:file' ] ]);
	equal([ changes.init_action(ctx, 'start'), waits() ], [ { result: true, left: [ 'dhcp4' ] }, [ 'dhcp4:file' ] ]);

	// The service of a pair leaves that to the page.
	equal(map([ 'dhcp4', 'dhcp6' ], name => node.env(ctx).asked(name).watched), [ true, false ]);

	// Nobody can tell what it has.
	given(3000);
	save(1001);
	save(1000);
	equal([ waits(), unsure() ], [ [ 'dhcp4:file' ], true ]);
	equal([ changes.init_action(ctx, 'reload'), waits(), unsure() ], [ { result: true, left: [ 'dhcp4' ] }, [ 'dhcp4:file' ], true ]);

	// Nor when it does not answer.
	let told = says;

	says = {};
	equal([ changes.init_action(ctx, 'reload').left, waits(), unsure() ], [ [ 'dhcp4' ], [ 'dhcp4:file' ], true ]);
	says = told;

	// A restart is for all of them.
	equal([ changes.init_action(ctx, 'restart'), waits() ], [ { result: true }, [] ]);
	equal(node.env(ctx).asked('dhcp4').watched, false);

	// One that procd starts again has its file, also when the former one takes its time to end.
	ctx.ends = 100;

	for (let looks in [ 0, 7 ]) {
		again = false;
		given(3000);
		save(1001);
		save(1000);
		equal(waits(), [ 'dhcp4:file' ]);
		fs.unlink(init + '.ran');
		again = true;
		ends = looks;
		equal([ changes.init_action(ctx, 'reload'), waits() ], [ { result: true }, [] ], `${looks}`);
	}

	// It has some seconds for that, by the clock and not by the number of looks.
	delete ctx.ends;
	again = false;
	given(3000);
	save(1001);
	save(1000);
	fs.unlink(init + '.ran');
	again = true;
	ends = 0;

	let as_procd = ctx.service_list, until = service.uptime() + 2.5;

	ctx.service_list = () => service.uptime() < until ? services() : as_procd();
	equal([ changes.init_action(ctx, 'reload'), waits() ], [ { result: true }, [] ]);
	ctx.service_list = as_procd;
	ctx.ends = 100;

	// So has one that was switched off and has ended.
	again = false;
	given(3000);
	save(1001);
	save(1000);
	fs.writefile(init, `#!/bin/sh\nkill ${daemons.dhcp4}\nexit 0\n`);
	ctx.service_list = () => daemons.dhcp4 && system(`kill -0 ${daemons.dhcp4} 2>/dev/null`) == 0 ? services() : { kea: { instances: {} } };
	equal([ changes.init_action(ctx, 'reload'), waits() ], [ { result: true }, [] ]);

	// Nobody sends anything to one of them.
	equal(sent, []);
	ctx.service_list = services;
	delete ctx.ends;
	stop('dhcp4');
	fs.unlink(init);
	fs.unlink(init + '.ran');
	says = {};
	runs = {};
	fs.writefile(file, before);
	changes.forget(ctx);
});

test('what only the service of a pair knows not to be applied is looked after as well', () => {
	let init = root + '/etc/init.d/kea', services = ctx.service_list, runs_there = true, before = fs.readfile(file);
	let me = node.env(ctx).label();
	let said = 0;
	// The service looked at the process that runs, or at another one.
	let say = (state, enabled, partner, other) => {
		let word = state => ({ seq: 1, label: me, since: 1, items: { dhcp4: { version: '1-a', state } }, lost: [] });
		let state_of = { enabled, changed: 1, seen: 1, ack: {}, retry: 0,
			items: { dhcp4: { version: '1-a', time: 1, author: me, history: [], content: '{}' } },
			nodes: { [me]: word(state), ...(partner ? { partner: word(partner) } : {}) } };
		let started = node.daemon(ctx, 'dhcp4').started;

		config.mkdir_p(fs.dirname(pairing.seen_file(ctx)), 0o755);
		fs.writefile(pairing.seen_file(ctx), sprintf('%J', { reads: other == null ? { dhcp4: { started } } : other }));

		config.mkdir_p(fs.dirname(pairing.memory_file(ctx)), 0o755);
		config.mkdir_p(fs.dirname(pairing.shared_file(ctx)), 0o755);
		fs.writefile(pairing.shared_file(ctx), '');
		fs.writefile(pairing.memory_file(ctx), sprintf('%J', { state: state_of, note: ++said }));
	};

	config.mkdir_p(root + '/etc/init.d', 0o755);
	fs.writefile(init, '#!/bin/sh\nexit 0\n');
	fs.chmod(init, 0o755);
	changes.forget(ctx);
	start('dhcp4');
	ctx.ends = 0.2;
	ctx.service_list = name => ({ ...services(), 'kea-pair': { instances: { a: { running: runs_there } } } });
	equal(changes.init_action(ctx, 'reload'), { result: true });
	say('written', true);
	equal([ node.not_applied(ctx), waits(), changes.init_action(ctx, 'reload') ], [ [ 'dhcp4' ], [], { result: true, left: [ 'dhcp4' ] } ]);

	// Not when it runs with it, or is on the way there, and what the partner has saved is
	// no matter here
	for (let state in [ 'runs', 'starting' ])
		for (let partner in [ null, 'written' ]) {
			say(state, true, partner);
			equal([ state, partner, changes.init_action(ctx, 'reload') ], [ state, partner, { result: true } ]);
		}

	// Nor by what was true of a process before, or before the start of the system
	for (let other in [ { dhcp4: { started: 1 } }, {} ]) {
		say('written', true, null, other);
		equal([ other, changes.init_action(ctx, 'reload') ], [ other, { result: true } ]);
	}

	// Nor by what was true before the pair or the service ended
	say('written', false);
	equal(changes.init_action(ctx, 'reload'), { result: true });
	say('written', true);
	runs_there = false;
	equal(changes.init_action(ctx, 'reload'), { result: true });

	ctx.service_list = services;
	delete ctx.ends;
	stop('dhcp4');
	fs.unlink(init);
	fs.unlink(pairing.shared_file(ctx));
	fs.unlink(pairing.memory_file(ctx));
	fs.unlink(pairing.seen_file(ctx));
	says = {};
	fs.writefile(file, before);
});

test('a change is taken back, with a backup of what was saved', () => {
	start('dhcp4');
	save(900);

	let shown = seen();

	save(910);
	equal(changes.revert(ctx, shown), other, 'somebody changed the file since the user looked');
	equal(changes.revert(ctx, []), other);
	equal(changes.revert(ctx, null), other);
	equal(fs.readfile(file), text(910));

	equal(changes.revert(ctx, seen()), { result: true });
	equal(fs.readfile(file), text(800));
	equal(waits(), []);
	equal(fs.readfile(`${ctx.backup_dir}/kea-dhcp4.${config.list_backups(ctx, 'dhcp4').items[0].id}.conf`), text(910));
});

test('all that waits is taken back, or nothing', () => {
	start('dhcp4');
	start('dhcp6');
	equal(config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 1 } }').result, true);
	start('dhcp6');
	changes.applied(ctx);
	save(920);

	// One that was not shown
	let shown = seen();

	equal(config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 2 } }').result, true);
	equal(changes.revert(ctx, shown), other);
	changes.set_service(ctx, 'dhcp6', true);
	equal(waits(), [ 'dhcp4:file', 'dhcp6:file' ]);

	// One that Kea does not take any more
	shown = seen();
	ctx.validator = name => ({ valid: name != 'dhcp6', output: 'no' });
	equal(changes.revert(ctx, shown), { result: false, error: 'validation failed', validation: 'no' });
	ctx.validator = () => ({ valid: true, output: '' });
	equal(fs.readfile(file), text(920));

	// One that somebody applied meanwhile
	start('dhcp6');
	equal(changes.revert(ctx, shown), other);
	equal(waits(), [ 'dhcp4:file' ]);
	stop('dhcp4');
	equal(changes.revert(ctx, shown), other, 'the next start reads the file');
	equal(fs.readfile(file), text(920));
	stop('dhcp6');
	changes.set_service(ctx, 'dhcp6', false);
	changes.applied(ctx);
});

test('a file that was changed by hand before is no text that Kea runs with', () => {
	start('dhcp4');
	sleep(2100);
	fs.writefile(file, text(930));
	save(940);

	let item = changes.waiting(ctx, true)[0];

	equal([ item.was, item.now, item.unsure ], [ text(930), text(940), true ]);
	equal(changes.revert(ctx, seen()).changed, null);
	equal(fs.readfile(file), text(940), 'nobody has what Kea runs with');
	save(950);
	equal(unsure(), true);

	// The application had Kea started with that very file, whatever its time says.
	fs.writefile(file, text(960));
	changes.applied(ctx);
	ask(service.uptime());
	start('dhcp4', true);
	save(970);
	equal(unsure(), false);

	// Not when that process was there before, and did not read it since.
	changes.applied(ctx);
	fs.writefile(file, text(980));
	ask(service.uptime());
	save(990);
	equal(unsure(), true);
	fs.unlink(asked);
	changes.applied(ctx);
	start('dhcp4');
});

test('what Kea runs with is not told when nobody can know it', () => {
	let case_of = (what, wanted, prepare) => {
		stop('dhcp4');
		changes.forget(ctx);
		save(1);
		prepare();
		save(3);
		equal([ what, waits() ], [ what, [ 'dhcp4:file' ] ]);
		equal([ what, unsure() ], [ what, wanted ]);
		equal([ what, changes.revert(ctx, seen()).result, fs.readfile(file) == text(3) ], [ what, !wanted, wanted ]);
	};

	case_of('as it is most of the time', false, () => start('dhcp4'));
	case_of('changed by hand in the second of the start', true, () => {
		start('dhcp4');
		fs.writefile(file, text(2));
	});
	case_of('saved in the second of the start', true, () => start('dhcp4', true));

	// "config-set", with or without a change by hand before it
	case_of('given another one', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 60, reload: 0 };
		runs.dhcp4 = json(text(9999));
	});
	case_of('told to read the file, or given another one', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 60, reload: 10 };
	});
	case_of('a second is none: each number is cut off on its own', false, () => {
		start('dhcp4');
		sleep(1000);
		says.dhcp4 = { uptime: 1, reload: 0 };
	});

	// A clock set forward since the start makes that look later than it was: by the
	// clock of the file it was 5 seconds ago here.
	case_of('changed by hand, and the clock was set forward after that', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 4, reload: 4 };
	});
	case_of('the clock was set forward, and nobody changed the file', false, () => {
		sleep(6100);
		start('dhcp4');
		says.dhcp4 = { uptime: 4, reload: 4 };
	});
	case_of('the clock was set back, and the file is older than the start', false, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: -3600, reload: -3600 };
	});

	// Without an answer one that is just starting may read the new file still.
	case_of('it does not answer after its start', true, () => {
		start('dhcp4');
		says = {};
	});
	case_of('it never answers, and is no more starting', false, () => {
		start('dhcp4');
		says = {};
		ctx.starts = 0;
	});
	delete ctx.starts;

	// Kea may take seconds for a large file. It opens its socket at the end of that.
	let socket = root + '/run/ctrl';

	config.mkdir_p(root + '/run', 0o755);
	case_of('it was slow to read its file', false, () => {
		fs.writefile(file, at_socket(1, socket));
		start('dhcp4');
		sleep(3100);
		fs.writefile(socket, '');

		// As time goes by, also on a machine that is busy
		let read = fs.stat(socket).mtime;

		says.dhcp4 = () => ({ uptime: 3 + time() - read, reload: time() - read });
	});
	case_of('it was given another one seconds after its start', true, () => {
		fs.writefile(file, at_socket(1, socket));
		start('dhcp4');
		fs.writefile(socket, '');
		sleep(3100);
		says.dhcp4 = { uptime: 3, reload: 0 };
		runs.dhcp4 = json(at_socket(9999, socket));
	});
	fs.unlink(socket);
	case_of('it was slow, and what it has is the file', false, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 9, reload: 0 };
		runs.dhcp4 = { Dhcp4: { 'valid-lifetime': 1, 't1-percent': 0.5, subnet4: [] }, hash: 'AB' };
	});
	// Kea tells of a timer only when it was given one.
	case_of('there is a timer that the file does not have', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 9, reload: 0 };
		runs.dhcp4 = { Dhcp4: { 'valid-lifetime': 1, 'renew-timer': 5, subnet4: [] }, hash: 'AB' };
	});
	case_of('there is a subnet that the file does not have', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: 9, reload: 0 };
		runs.dhcp4 = { Dhcp4: { 'valid-lifetime': 1, subnet4: [ { subnet: '192.0.2.0/24' } ] } };
	});
	case_of('the clock was set back, and it was given another one after that', true, () => {
		start('dhcp4');
		says.dhcp4 = { uptime: -3596, reload: 1 };
		runs.dhcp4 = json(text(9999));
	});

	// A line that is gone is none that Kea would miss: only the time of the file tells.
	case_of('a line was deleted by hand after Kea had read the file', true, () => {
		start('dhcp4');
		sleep(3100);
		fs.writefile(file, '{ "Dhcp4": { "renew-timer": 5 } }');
		says.dhcp4 = { uptime: 60, reload: 3 };
		runs.dhcp4 = json('{ "Dhcp4": { "renew-timer": 5, "valid-lifetime": 1 } }');
	});

	// Applied in the second of the save. A test that begins late in one would go over it.
	let at_once = environment => {
		while (clock()[1] > 200000000)
			sleep(20);

		save(1);
		equal(changes.init_action(ctx, 'reload').result, true);
		start('dhcp4', true, environment);
	};

	config.mkdir_p(root + '/etc/init.d', 0o755);
	fs.writefile(root + '/etc/init.d/kea', '#!/bin/sh\nexit 0\n');
	fs.chmod(root + '/etc/init.d/kea', 0o755);
	case_of('applied in the second of its save, and a later reload left it alone', false, () => {
		at_once();
		sleep(1500);
		equal(changes.init_action(ctx, 'reload').result, true);
	});
	case_of('the clock was set back after the change was applied', false, () => {
		at_once(`KEA_PIDFILE_DIR=${root}/pid`);
		ctx.clock = () => time() - 60;
		says.dhcp4 = { uptime: -60, reload: -60 };
	});
	delete ctx.clock;
	fs.unlink(root + '/etc/init.d/kea');
	fs.unlink(asked);
	case_of('the file was put back with its old time', true, () => {
		start('dhcp4');
		ask(service.uptime() - 60);
		sleep(1100);
		fs.chmod(file, 0o600);
	});
	case_of('changed by hand in the second in which Kea was started for another file', true, () => {
		sleep(1000 - int(clock()[1] / 1000000));
		ask(service.uptime());
		start('dhcp4', true);
		fs.writefile(file, text(2));
	});
	fs.unlink(asked);

	// One that has no control socket: the file with the number of its process tells.
	for (let changed in [ true, false ])
		case_of(changed ? 'changed by hand, and the clock was set forward' : 'the clock was set forward', changed, () => {
			start('dhcp4', false, `KEA_PIDFILE_DIR=${root}/pid`);
			says = {};
			ctx.starts = 0;
			sleep(1100);

			if (changed)
				fs.writefile(file, text(2));

			ctx.clock = () => time() + 3600;
		});
	delete ctx.starts;
	delete ctx.clock;
	changes.applied(ctx);
	start('dhcp4');
});

test('what Kea runs with is known as long as its process goes on', () => {
	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	sleep(1100);
	save(2);
	equal(changes.revert(ctx, seen()), { result: true });
	equal([ waits(), mode(notes + '/dhcp4.was') ], [ [], '600' ]);
	save(3);
	equal([ changes.waiting(ctx, true)[0].was, unsure() ], [ text(1), false ], 'after one was taken back');
	save(1);
	equal(waits(), []);
	changes.applied(ctx);
	save(4);
	equal([ changes.waiting(ctx, true)[0].was, unsure() ], [ text(1), false ], 'after a reload that leaves it alone');
	equal(changes.revert(ctx, seen()), { result: true });

	// Kea read the same file again, or was given another one, which nobody sees until
	// the next change.
	says.dhcp4 = { uptime: 90, reload: 0 };
	runs.dhcp4 = json(text(1));
	equal(waits(), []);
	save(5);
	equal(unsure(), false);
	save(1);
	says.dhcp4 = { uptime: 120, reload: 0 };
	runs.dhcp4 = json(text(9999));
	equal(waits(), []);
	save(6);
	equal(unsure(), true);

	// The file is as it was before, which is not what Kea runs with.
	save(1);
	equal([ waits(), unsure() ], [ [ 'dhcp4:file' ], true ]);
	says.dhcp4 = { uptime: 150, reload: 0 };
	runs.dhcp4 = json(text(1));
	equal(waits(), []);
	start('dhcp4');
	equal([ waits(), fs.lsdir(notes) ], [ [], [] ]);
});

test('another configuration is noticed also after the clock was set back, and so is one more', () => {
	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	save(2);
	equal(unsure(), false);

	// An hour back, and then somebody gave Kea another one.
	says.dhcp4 = { uptime: -3540, reload: 0 };
	runs.dhcp4 = json(text(9999));
	equal([ waits(), unsure(), changes.revert(ctx, seen()).result ], [ [ 'dhcp4:file' ], true, false ]);

	// Set back, and given another one at once
	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	save(2);
	says.dhcp4 = { uptime: -3590, reload: 5 };
	runs.dhcp4 = json(text(9999));
	equal(unsure(), true);

	// The file is as it was before, and Kea gets one more.
	save(1);
	equal([ waits(), unsure() ], [ [ 'dhcp4:file' ], true ]);
	says.dhcp4 = { uptime: -3500, reload: 0 };
	runs.dhcp4 = json(text(8888));
	equal([ waits(), unsure() ], [ [ 'dhcp4:file' ], true ]);
});

test('without an answer of Kea nobody can tell what it runs with', () => {
	let socket = root + '/run/a', other = root + '/run/b';
	let write = (n, path) => equal(config.save(ctx, 'dhcp4', at_socket(n, path ?? socket)).result, true);

	changes.forget(ctx);
	fs.writefile(file, at_socket(1, socket));
	start('dhcp4');
	ctx.starts = 0;
	write(2);
	equal(unsure(), false);

	let answer = says.dhcp4;

	says = {};
	equal([ waits(), unsure(), changes.revert(ctx, seen()).result ], [ [ 'dhcp4:file' ], true, false ]);
	says.dhcp4 = answer;
	equal(unsure(), false, 'that held for the moment only');

	// Nor for longer when the file is saved once more just then
	says = {};
	write(3);
	equal(unsure(), true);
	says.dhcp4 = answer;
	equal([ changes.waiting(ctx, true)[0].was, unsure() ], [ at_socket(1, socket), false ]);

	// It was given another one, and does not say so for a while.
	says.dhcp4 = { uptime: 60, reload: 0 };
	equal(unsure(), true, 'nor what it runs with');
	runs.dhcp4 = json(at_socket(9999, socket));
	equal(unsure(), true);
	says = {};
	equal(unsure(), true);
	says.dhcp4 = { uptime: 60, reload: 0 };
	equal(unsure(), true);

	// It did not answer when the file was saved.
	for (let row in [ [ 0, 0, null, true, false ], [ 60, 0, json(at_socket(4, socket)), false, null ], [ 60, 0, json(at_socket(9999, socket)), true, true ],
	                  [ 60, 0, null, true, true ] ]) {
		changes.forget(ctx);
		fs.writefile(file, at_socket(1, socket));
		start('dhcp4');
		says = {};
		write(4);
		equal(unsure(), true);
		says.dhcp4 = { uptime: row[0], reload: row[1] };
		runs.dhcp4 = row[2];
		equal([ row, length(waits()) > 0 ], [ row, row[3] ]);
		equal([ row, row[3] ? unsure() : null ], [ row, row[4] ]);
	}

	// Kea answers at the socket of what it runs with, and not of the file.
	changes.forget(ctx);
	fs.writefile(file, at_socket(1, socket));
	start('dhcp4');
	sockets.dhcp4 = socket;
	write(5);
	write(6, other);
	equal([ changes.waiting(ctx, true)[0].was, unsure() ], [ at_socket(1, socket), false ]);
	write(7);
	says.dhcp4 = { uptime: 90, reload: 0 };
	runs.dhcp4 = json(at_socket(7, socket));
	write(8, other);
	equal([ changes.waiting(ctx, true)[0].was, unsure() ], [ at_socket(7, socket), false ]);

	// It has read the file, and answers at the socket of that from now on.
	says.dhcp4 = { uptime: 120, reload: 0 };
	runs.dhcp4 = json(at_socket(8, other));
	sockets.dhcp4 = other;
	equal(waits(), []);
	delete ctx.starts;
	changes.forget(ctx);
});

test('a daemon that is started while a change is taken back has read that change', () => {
	fs.writefile(file, text(1));
	start('dhcp4');
	save(2);

	let shown = seen();

	ctx.validator = () => {
		start('dhcp4');

		return { valid: true, output: '' };
	};
	equal(changes.revert(ctx, shown), { result: true });
	ctx.validator = () => ({ valid: true, output: '' });

	let item = changes.waiting(ctx, true)[0];

	equal([ item?.was, item?.now, item?.unsure ], [ text(2), text(1), false ]);
	changes.forget(ctx);
});

test('a file that was not there is none that Kea runs with', () => {
	start('dhcp4');
	fs.unlink(file);
	save(1);

	let item = changes.waiting(ctx, true)[0];

	equal([ item?.was, item?.now, item?.unsure ], [ '', text(1), true ]);
	equal(changes.revert(ctx, seen()).result, false);
	changes.applied(ctx);
	stop('dhcp4');
	fs.unlink(file);
	save(1);
	equal(waits(), []);
});

test('what was in the file before goes back also when it could not be saved on a page', () => {
	let masked = '{ "Dhcp4": { "user-context": { "password": "********" } } }\n';

	fs.writefile(file, masked);
	start('dhcp4');
	save(1000);
	equal(config.save(ctx, 'dhcp4', masked).result, false);
	equal(changes.revert(ctx, seen()), { result: true });
	equal(fs.readfile(file), masked);
	save(1000);
	changes.applied(ctx);
});

test('what is taken back is noted for the service of a pair, which must not count it as an edit of now', () => {
	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	stop('dhcp6');
	write_switches({ dhcp4: true, dhcp6: false });
	save(2);

	let from = config.revision(file);

	changes.set_service(ctx, 'dhcp6', true);
	equal(service.taken_back(ctx, 'dhcp4'), null);
	equal(changes.revert(ctx, seen()), { result: true });

	let note = service.taken_back(ctx, 'dhcp4');

	equal(note.from, from);
	equal(split(note.to, ':')[3], split(config.revision(file), ':')[3], 'the same contents');
	note = service.taken_back(ctx, 'services');
	equal([ note.from.dhcp6, note.to.dhcp6 ], [ true, false ]);
	equal(keys(note.from), keys(note.to));
	equal(mode(root + '/var/run/luci-app-kea/taken-back'), '600');

	// The next one is an edit again.
	changes.set_service(ctx, 'dhcp6', true);
	equal([ service.taken_back(ctx, 'services'), service.taken_back(ctx, 'dhcp4')?.from ], [ null, from ]);
	changes.set_service(ctx, 'dhcp6', false);
	start('dhcp4');
	save(7);
	equal(length(fs.lsdir(notes)) > 1, true);
	changes.forget(ctx);
	equal([ fs.stat(root + '/var/run/luci-app-kea/taken-back'), fs.lsdir(notes) ], [ null, null ], 'the notes hold the secrets of the file');
});

test('a switch that could not be taken back leaves no note', () => {
	let note = root + '/var/run/luci-app-kea/taken-back';

	changes.forget(ctx);
	fs.writefile(file, text(1));
	start('dhcp4');
	save(2);
	changes.set_service(ctx, 'dhcp6', true);

	// The switches cannot be written.
	let shown = seen();
	let dir = ctx.uci_dir;

	equal(system(`mount -o bind '${dir}' '${dir}' && mount -o remount,ro,bind '${dir}'`), 0);

	let reply = changes.revert(ctx, shown);

	equal(system(`umount '${dir}'`), 0);
	equal([ reply.result, reply.taken, service.services(ctx).dhcp6.enabled ], [ false, [ 'dhcp4' ], true ]);
	equal([ service.taken_back(ctx, 'services'), service.taken_back(ctx, 'dhcp4') != null ], [ null, true ]);

	// Notes are written whole or not at all, and one goes without the others.
	service.note_taken_back(ctx, 'dhcp4', 'a', 'b');
	service.note_taken_back(ctx, 'dhcp6', 'c', 'd');
	service.forget_taken_back(ctx, 'dhcp4');
	equal([ service.taken_back(ctx, 'dhcp4'), service.taken_back(ctx, 'dhcp6')?.from ], [ null, 'c' ]);
	equal([ mode(note), fs.stat(note + '.new') ], [ '600', null ]);
	changes.set_service(ctx, 'dhcp6', false);
	changes.forget(ctx);
	start('dhcp4');
});

test('a daemon that is switched on or off waits for the next reload', () => {
	equal(changes.set_service(ctx, 'dhcp6', true), { result: true });
	equal(waits(), [ 'dhcp6:on' ]);
	equal(changes.set_service(ctx, 'dhcp6', true), { result: true });
	equal(waits(), [ 'dhcp6:on' ]);
	changes.set_service(ctx, 'dhcp6', false);
	equal(waits(), [], 'and back');

	changes.set_service(ctx, 'dhcp6', true);
	changes.set_service(ctx, 'dhcp4', false);
	equal(waits(), [ 'dhcp4:off', 'dhcp6:on' ]);

	// Applied from elsewhere, one after the other
	start('dhcp6');
	equal(waits(), [ 'dhcp4:off' ]);
	equal(changes.revert(ctx, [ { name: 'dhcp4', kind: 'off' }, { name: 'dhcp6', kind: 'on' } ]), other, 'one is applied');
	equal(changes.revert(ctx, seen()), { result: true });
	equal([ service.services(ctx).dhcp4.enabled, service.services(ctx).dhcp6.enabled ], [ true, true ]);
	equal(waits(), []);

	// Switched by hand, and once more on a page that was opened before: Kea does not have it.
	service.set_service(ctx, 'dhcp4', false);
	equal(waits(), [], 'nobody saved that on a page');
	equal(changes.set_service(ctx, 'dhcp4', false), { result: true });
	equal(waits(), [ 'dhcp4:off' ]);
	equal(changes.revert(ctx, seen()), { result: true });
	equal([ service.services(ctx).dhcp4.enabled, waits() ], [ true, [] ]);

	// And what is so in fact is no change.
	equal(changes.set_service(ctx, 'dhcp4', true), { result: true });
	equal(waits(), []);
});

test('a switch that was applied from elsewhere does not hide the next one', () => {
	changes.set_service(ctx, 'dhcp_ddns', false);
	changes.applied(ctx);
	changes.set_service(ctx, 'dhcp_ddns', true);
	start('dhcp_ddns');
	changes.set_service(ctx, 'dhcp_ddns', false);
	equal(waits(), [ 'dhcp_ddns:off' ]);
	stop('dhcp_ddns');
	equal(waits(), []);
});

test('a switch does not wait when Kea is stopped, nor for a daemon that ended by itself', () => {
	changes.set_service(ctx, 'dhcp6', false);
	equal(waits(), [ 'dhcp6:off' ]);
	stop('dhcp4');
	stop('dhcp6');
	equal(waits(), []);

	start('dhcp4');
	changes.set_service(ctx, 'dhcp6', true);
	daemons.dhcp6 = 0;
	equal(waits(), []);
	delete daemons.dhcp6;
});

test('a note that is damaged is none', () => {
	save(1100);
	fs.writefile(notes + '/dhcp4', '{');
	equal(waits(), []);
	save(1200);
	fs.unlink(notes + '/dhcp4.was');
	equal(waits(), []);
	fs.writefile(notes + '/switches', '[ 1 ]');
	equal(waits(), []);
});

for (let name in keys(started))
	stop(name);

rm_rf(root);
done();
